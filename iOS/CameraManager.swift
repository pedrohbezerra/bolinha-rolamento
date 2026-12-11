import AVFoundation
import UIKit
import Combine

/// Captura a 240 fps, numera cada frame, comprime e envia pelo cabo.
final class CameraManager: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let server = StreamServer(port: StreamProtocol.port)

    // Estado mostrado na tela (atualizado 2x por segundo).
    @Published var measuredFPS: Double = 0
    @Published var formatText = "—"
    @Published var isConnected = false
    @Published var isStreaming = false
    @Published var isLocked = false
    @Published var droppedCapture = 0
    @Published var droppedEncoder = 0
    @Published var droppedNetwork = 0
    @Published var sentMbps: Double = 0
    @Published var exposureText = "—"
    @Published var errorMessage: String?
    /// Tempo de exposição usado ao travar: 1/N s.
    @Published var shutterDenominator: Int = 1000

    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let videoQueue = DispatchQueue(label: "camera.video", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var encoder: VideoEncoder?
    private var uiTimer: Timer?

    // Estado do videoQueue / protegido por lock
    private let lock = NSLock()
    private var streaming = false
    private var needsStreamStart = true
    private var seq: UInt64 = 0
    private var frameTimes: [Double] = []
    private var capDrops = 0
    private var encDrops = 0
    private var lastSentBytes = 0
    private var lastStatTime = CACurrentMediaTime()

    func start() {
        server.onConnectionChange = { [weak self] connected in
            guard let self else { return }
            self.lock.lock(); if connected { self.needsStreamStart = true }; self.lock.unlock()
            DispatchQueue.main.async { self.isConnected = connected }
        }
        server.onOverflow = { [weak self] in self?.encoder?.forceKeyframe() }
        server.start()

        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refreshUI() }

        // Ao voltar para a tela: codificador novo e câmera reiniciada, se tiver parado.
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.recoverAfterInterruption()
        }
        nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
            self?.recoverAfterInterruption()
        }
        nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
            self?.recoverAfterInterruption()
        }

        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                DispatchQueue.main.async { self.errorMessage = "Sem permissão de câmera. Ative em Ajustes > Bolinha Câmera." }
                return
            }
            self.sessionQueue.async { self.configure() }
        }
    }

    private func recoverAfterInterruption() {
        videoQueue.async {
            self.encoder = nil // recriado no próximo frame
            self.lock.lock(); self.needsStreamStart = true; self.lock.unlock()
        }
        sessionQueue.async {
            guard self.device != nil, !self.session.isRunning else { return }
            self.session.startRunning()
            if let dev = self.device, (try? dev.lockForConfiguration()) != nil {
                dev.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 240)
                dev.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 240)
                dev.unlockForConfiguration()
            }
        }
    }

    func setStreaming(_ on: Bool) {
        lock.lock(); streaming = on; if on { needsStreamStart = true }; lock.unlock()
        isStreaming = on
    }

    // MARK: - Configuração

    private func configure() {
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            report("Câmera traseira não encontrada"); return
        }
        device = dev
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        do {
            let input = try AVCaptureDeviceInput(device: dev)
            guard session.canAddInput(input) else { report("Não foi possível usar a câmera"); return }
            session.addInput(input)
        } catch { report("Erro na câmera: \(error.localizedDescription)"); return }

        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(output) else { report("Não foi possível criar a saída de vídeo"); return }
        session.addOutput(output)

        if let conn = output.connection(with: .video) {
            if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }
            if conn.isVideoRotationAngleSupported(0) { conn.videoRotationAngle = 0 }
        }
        session.commitConfiguration()

        guard let format = Self.bestFormat(for: dev) else {
            report("Este iPhone não oferece 240 fps"); session.startRunning(); return
        }
        do {
            try dev.lockForConfiguration()
            dev.activeFormat = format
            let d = CMTime(value: 1, timescale: 240)
            dev.activeVideoMinFrameDuration = d
            dev.activeVideoMaxFrameDuration = d
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
            if format.isVideoHDRSupported {
                dev.automaticallyAdjustsVideoHDREnabled = false
                dev.isVideoHDREnabled = false
            }
            if dev.isLowLightBoostSupported { dev.automaticallyEnablesLowLightBoostWhenAvailable = false }
            dev.unlockForConfiguration()
        } catch { report("Não foi possível configurar 240 fps: \(error.localizedDescription)") }

        session.startRunning()

        // Reaplica a taxa depois de iniciar (algumas versões do iOS reconfiguram ao iniciar).
        if (try? dev.lockForConfiguration()) != nil {
            if dev.activeFormat != format { dev.activeFormat = format }
            dev.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 240)
            dev.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 240)
            dev.unlockForConfiguration()
        }

        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        DispatchQueue.main.async { self.formatText = "\(dims.width)×\(dims.height) @ 240 fps" }
    }

    /// Escolhe um formato com 240 fps, preferindo 1280×720.
    static func bestFormat(for dev: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let ok = dev.formats.filter { f in f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 240 } }
        func score(_ f: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            var s = abs(Int(d.width) - 1280) * 10 + abs(Int(d.height) - 720) * 10
            if sub != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange { s += 5 }
            return s
        }
        return ok.min { score($0) < score($1) }
    }

    // MARK: - Exposição / foco / branco

    func lockSettings() {
        let denom = shutterDenominator
        sessionQueue.async {
            guard let dev = self.device, (try? dev.lockForConfiguration()) != nil else { return }
            if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
            if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
            let fmt = dev.activeFormat
            var target = CMTime(value: 1, timescale: Int32(denom))
            if CMTimeCompare(target, fmt.minExposureDuration) < 0 { target = fmt.minExposureDuration }
            if CMTimeCompare(target, fmt.maxExposureDuration) > 0 { target = fmt.maxExposureDuration }
            let maxFrame = CMTime(value: 1, timescale: 240)
            if CMTimeCompare(target, maxFrame) > 0 { target = maxFrame }
            // Compensa o ISO para manter o brilho ao encurtar a exposição.
            let cur = dev.exposureDuration.seconds
            var iso = dev.iso * Float(cur / max(target.seconds, 1e-6))
            iso = min(max(iso, fmt.minISO), fmt.maxISO)
            if dev.isExposureModeSupported(.custom) {
                dev.setExposureModeCustom(duration: target, iso: iso, completionHandler: nil)
            } else if dev.isExposureModeSupported(.locked) {
                dev.exposureMode = .locked
            }
            dev.unlockForConfiguration()
            DispatchQueue.main.async { self.isLocked = true }
        }
    }

    func unlockSettings() {
        sessionQueue.async {
            guard let dev = self.device, (try? dev.lockForConfiguration()) != nil else { return }
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
            dev.unlockForConfiguration()
            DispatchQueue.main.async { self.isLocked = false }
        }
    }

    // MARK: - Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        lock.lock()
        frameTimes.append(now)
        let active = streaming && server.isConnected
        var sendStart = false
        if active {
            seq += 1
            if needsStreamStart { needsStreamStart = false; sendStart = true }
        }
        let mySeq = seq
        lock.unlock()

        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Codificador invalidado (ex.: o app foi para segundo plano): descarta e recria.
        if let e = encoder, e.hasFailed {
            encoder = nil
            lock.lock(); needsStreamStart = true; lock.unlock()
        }
        // Cria o codificador já no primeiro frame da câmera, antes de transmitir,
        // para que a criação não atrase a captura e cause perda.
        if encoder == nil {
            encoder = VideoEncoder(width: Int32(CVPixelBufferGetWidth(pb)), height: Int32(CVPixelBufferGetHeight(pb)))
            encoder?.onPacket = { [weak self] data in self?.server.send(data) }
            encoder?.onDrop = { [weak self] in
                guard let self else { return }
                self.lock.lock(); self.encDrops += 1; self.lock.unlock()
            }
            if encoder == nil { report("Falha ao criar o codificador de vídeo") ; return }
        }
        guard active, let encoder else { return }
        if sendStart {
            let dims = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb))
            let hello = HelloInfo(device: UIDevice.current.name, width: dims.0, height: dims.1, fps: 240,
                                  codec: encoder.codec == .hevc ? "HEVC" : "H.264")
            if let json = try? JSONEncoder().encode(hello) {
                server.send(PacketHeader.packet(type: .hello, payload: json))
            }
            server.send(PacketHeader.packet(type: .streamStart, seq: mySeq, payload: Data()))
            encoder.forceKeyframe()
        }
        encoder.encode(pb, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer), seq: mySeq)
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        capDrops += 1
        // O número de sequência avança mesmo no frame descartado, para o Mac enxergar a perda.
        if streaming && server.isConnected { seq += 1 }
        lock.unlock()
    }

    // MARK: - UI

    private func refreshUI() {
        let now = CACurrentMediaTime()
        lock.lock()
        frameTimes.removeAll { now - $0 > 1.0 }
        let fps = Double(frameTimes.count)
        let cd = capDrops, ed = encDrops
        lock.unlock()
        let sent = server.sentBytes
        let dt = now - lastStatTime
        let mbps = dt > 0 ? Double(sent - lastSentBytes) * 8 / dt / 1e6 : 0
        lastSentBytes = sent; lastStatTime = now
        measuredFPS = fps
        droppedCapture = cd
        droppedEncoder = ed
        droppedNetwork = server.droppedPackets
        sentMbps = max(0, mbps)
        if let dev = device {
            exposureText = String(format: "1/%.0f s · ISO %.0f", 1 / max(dev.exposureDuration.seconds, 1e-6), dev.iso)
        }
    }

    private func report(_ msg: String) {
        DispatchQueue.main.async { self.errorMessage = msg }
    }
}
