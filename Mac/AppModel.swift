import Foundation
import AppKit
import SwiftUI
import CoreVideo
import UniformTypeIdentifiers

struct ColorSetting: Codable, Equatable {
    var r: Double, g: Double, b: Double
    var tolerance: Double = 40 // 0…100
    var enabled = true

    var hsv: (h: Double, s: Double, v: Double) { AppModel.rgbToHSV(r, g, b) }
    var color: Color { Color(red: r, green: g, blue: b) }

    func gpu() -> GPUColorTarget {
        let c = hsv, t = tolerance
        return GPUColorTarget(h: Float(c.h), s: Float(c.s), v: Float(c.v),
                              hueTol: Float(3 + t * 0.57), satTol: Float(0.05 + t * 0.006),
                              valTol: Float(0.10 + t * 0.008), enabled: enabled ? 1 : 0, pad: 0)
    }
}

struct AppConfig: Codable, Equatable {
    var green = ColorSetting(r: 0, g: 177.0 / 255, b: 64.0 / 255)
    var blue = ColorSetting(r: 0, g: 71.0 / 255, b: 187.0 / 255)
    var yellow = ColorSetting(r: 1, g: 221.0 / 255, b: 0)
    var trackStart: CGPoint?
    var trackEnd: CGPoint?
    var trackLengthCm = 50.0
    var ballRadiusMm = 25.0
    var lowerLimit = 0.9
    var upperLimit = 1.1
    var minSpeed = 0.05
    var window = 9
    var restrictToTrack = true
    /// Pontos (cm a partir do início da pista) onde a velocidade instantânea é medida.
    var pointsCm: [Double] = [5, 25, 45]
    /// Meio intervalo da velocidade instantânea: de t − h até t + h.
    var instantHalfWindowMs = 20.0
    /// Distância mínima que a bolinha precisa rolar para contar como medição (cm).
    var minTravelCm = 10.0

    /// Eixos dos gráficos: false = horizontal/vertical, true = ao longo da pista/perpendicular.
    var chartAlongTrack = false
    var chartShowCenter = true
    /// Ângulo informado à mão (ex.: medido com transferidor). Se ligado, é o ângulo gravado em cada medição.
    var manualAngleEnabled = false
    var manualAngleDeg = 10.0

    static let pointNames = ["Início", "Meio", "Fim"]

    /// Pontos padrão: 10 %, 50 % e 90 % do comprimento da pista.
    static func defaultPoints(lengthCm: Double) -> [Double] {
        [0.1, 0.5, 0.9].map { ($0 * lengthCm * 10).rounded() / 10 }
    }
}

extension AppConfig {
    // Lê configurações antigas sem perder nada: campos que faltam ficam com o valor padrão.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        green = try c.decodeIfPresent(ColorSetting.self, forKey: .green) ?? green
        blue = try c.decodeIfPresent(ColorSetting.self, forKey: .blue) ?? blue
        yellow = try c.decodeIfPresent(ColorSetting.self, forKey: .yellow) ?? yellow
        trackStart = try c.decodeIfPresent(CGPoint.self, forKey: .trackStart)
        trackEnd = try c.decodeIfPresent(CGPoint.self, forKey: .trackEnd)
        trackLengthCm = try c.decodeIfPresent(Double.self, forKey: .trackLengthCm) ?? trackLengthCm
        ballRadiusMm = try c.decodeIfPresent(Double.self, forKey: .ballRadiusMm) ?? ballRadiusMm
        lowerLimit = try c.decodeIfPresent(Double.self, forKey: .lowerLimit) ?? lowerLimit
        upperLimit = try c.decodeIfPresent(Double.self, forKey: .upperLimit) ?? upperLimit
        minSpeed = try c.decodeIfPresent(Double.self, forKey: .minSpeed) ?? minSpeed
        window = try c.decodeIfPresent(Int.self, forKey: .window) ?? window
        restrictToTrack = try c.decodeIfPresent(Bool.self, forKey: .restrictToTrack) ?? restrictToTrack
        pointsCm = try c.decodeIfPresent([Double].self, forKey: .pointsCm) ?? AppConfig.defaultPoints(lengthCm: trackLengthCm)
        if pointsCm.count != 3 { pointsCm = AppConfig.defaultPoints(lengthCm: trackLengthCm) }
        instantHalfWindowMs = try c.decodeIfPresent(Double.self, forKey: .instantHalfWindowMs) ?? instantHalfWindowMs
        minTravelCm = try c.decodeIfPresent(Double.self, forKey: .minTravelCm) ?? minTravelCm
        chartAlongTrack = try c.decodeIfPresent(Bool.self, forKey: .chartAlongTrack) ?? chartAlongTrack
        chartShowCenter = try c.decodeIfPresent(Bool.self, forKey: .chartShowCenter) ?? chartShowCenter
        manualAngleEnabled = try c.decodeIfPresent(Bool.self, forKey: .manualAngleEnabled) ?? manualAngleEnabled
        manualAngleDeg = try c.decodeIfPresent(Double.self, forKey: .manualAngleDeg) ?? manualAngleDeg
    }
}

enum ColorSlot: Equatable {
    case green, blue, yellow

    var keyPath: WritableKeyPath<AppConfig, ColorSetting> {
        switch self {
        case .green: return \.green
        case .blue: return \.blue
        case .yellow: return \.yellow
        }
    }
}

enum InteractionMode: Equatable {
    case none, pick(ColorSlot), markStart, markEnd

    var hint: String {
        switch self {
        case .none: return "Escolha uma ação na barra lateral."
        case .pick(.green): return "Clique sobre a parte VERDE da bolinha."
        case .pick(.blue): return "Clique sobre a parte AZUL da bolinha."
        case .pick(.yellow): return "Clique sobre a rampa AMARELA."
        case .markStart: return "Clique no ponto de INÍCIO da pista."
        case .markEnd: return "Clique no ponto de FIM da pista."
        }
    }
}

enum ViewMode: String, CaseIterable, Identifiable {
    case video = "Vídeo"
    case videoMasks = "Vídeo + máscaras"
    case masks = "Só máscaras"
    var id: String { rawValue }
}

final class AppModel: ObservableObject {
    // MARK: Configuração (salva automaticamente)
    @Published var config: AppConfig {
        didSet { if config != oldValue { applyConfig(); save() } }
    }
    @Published var mode: InteractionMode = .none
    @Published var viewMode: ViewMode = .video { didSet { updateMaskInterval() } }
    @Published var showGreenMask = true
    @Published var showBlueMask = true
    @Published var showYellowMask = true

    /// Estado ao vivo (30× por segundo), separado para não redesenhar botões e listas a cada frame.
    let live = LiveState()
    /// Todas as medições (descidas), mais antiga primeiro. Salvas em disco.
    @Published var runs: [Run] = []
    @Published var errorText: String?

    var classification: MotionClass {
        MotionClass.classify(live.output.ratio, lower: config.lowerLimit, upper: config.upperLimit)
    }

    // MARK: Pipeline
    private let client = StreamClient()
    private let decoder = VideoDecoder()
    private let processor: FrameProcessor?
    private let tracker = MotionTracker()
    private let decodeQueue = DispatchQueue(label: "decode", qos: .userInteractive)
    private let analysisQueue = DispatchQueue(label: "analysis", qos: .userInteractive)

    private let stateLock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    // estatísticas (stateLock)
    private var expectedSeq: UInt64?
    private var lost = 0
    private var skipped = 0
    private var waitingKeyframe = true
    private var receivedCount = 0
    private var processedCount = 0
    private var arrivalTimes: [Double] = []
    private var ptsDeltas: [Int64] = []
    private var lastPts: Int64?
    private var pendingOutput = TrackerOutput()
    private var pendingRamp: RampDetector.Result?
    private var pendingMask: CGImage?
    private var pendingMaskDirty = false
    private var rampHistory: [Double] = []
    private var currentConnection: ConnectionState = .noDevice
    private var pendingDeviceInfo = ""
    private var maskToggles = (true, true, true)
    private var viewNeedsMask = false
    private var markerTrail: [CGPoint] = []

    private var timer: Timer?
    private static let defaultsKey = "BolinhaConfig.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let c = try? JSONDecoder().decode(AppConfig.self, from: data) {
            config = c
        } else {
            config = AppConfig()
        }
        processor = FrameProcessor()
        if processor == nil { errorText = "Metal indisponível neste Mac." }
        runs = Self.loadRuns()
        tracker.nextRunID = (runs.map(\.id).max() ?? 0) + 1
        applyConfig()
        updateMaskInterval()

        tracker.onRunFinished = { [weak self] run in
            DispatchQueue.main.async {
                guard let self else { return }
                var run = run
                // Ângulo gravado: o informado à mão, se ligado; senão o detectado na rampa amarela.
                run.rampAngleDeg = self.config.manualAngleEnabled
                    ? self.config.manualAngleDeg
                    : (self.live.rampAngle ?? self.live.trackAngle)
                self.runs.append(run)
                self.saveRuns()
            }
        }
        decoder.onFrame = { [weak self] pb, seq, pts in self?.handleDecoded(pb, seq: seq, pts: pts) }
        decoder.onError = { [weak self] in
            guard let self else { return }
            self.stateLock.lock(); self.waitingKeyframe = true; self.stateLock.unlock()
        }
        client.onState = { [weak self] s in
            guard let self else { return }
            self.stateLock.lock()
            self.currentConnection = s
            if s != .connected { self.expectedSeq = nil; self.waitingKeyframe = true }
            self.stateLock.unlock()
        }
        client.onPacket = { [weak self] h, d in self?.handlePacket(h, d) }
        client.start()

        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.refresh() }
    }

    // MARK: - Recepção (thread do USB: nunca bloqueia)

    private func handlePacket(_ h: PacketHeader, _ payload: Data) {
        switch PacketType(rawValue: h.type) {
        case .hello:
            if let info = try? JSONDecoder().decode(HelloInfo.self, from: payload) {
                stateLock.lock()
                pendingDeviceInfo = "\(info.device) · \(info.width)×\(info.height) · \(info.codec)"
                stateLock.unlock()
            }
        case .streamStart:
            stateLock.lock(); expectedSeq = h.seq; waitingKeyframe = true; lastPts = nil; stateLock.unlock()
            analysisQueue.async { self.tracker.reset() }
        case .formatDescription:
            guard let (codec, sets) = FormatPayload.decode(payload) else { return }
            decodeQueue.async { self.decoder.setParameterSets(codec: codec, sets: sets) }
        case .frame:
            let now = CFAbsoluteTimeGetCurrent()
            stateLock.lock()
            if let exp = expectedSeq {
                if h.seq > exp {
                    lost += Int(h.seq - exp)
                    waitingKeyframe = true // referências faltando: espera o próximo keyframe
                } else if h.seq < exp {
                    waitingKeyframe = true // sequência recomeçou
                }
            }
            expectedSeq = h.seq + 1
            if let lp = lastPts, h.ptsNanos > lp { ptsDeltas.append(h.ptsNanos - lp); if ptsDeltas.count > 240 { ptsDeltas.removeFirst() } }
            lastPts = h.ptsNanos
            arrivalTimes.append(now)
            if h.isKeyframe { waitingKeyframe = false }
            let skip = waitingKeyframe
            if skip { skipped += 1 } else { receivedCount += 1 }
            stateLock.unlock()
            if skip { return }
            decodeQueue.async { self.decoder.decode(payload, seq: h.seq, ptsNanos: h.ptsNanos) }
        case .none:
            break
        }
    }

    // MARK: - Processamento

    private func handleDecoded(_ pb: CVPixelBuffer, seq: UInt64, pts: Int64) {
        stateLock.lock(); latestPixelBuffer = pb; stateLock.unlock()
        guard let processor else { return }
        processor.process(pb, seq: seq, ptsNanos: pts) { [weak self] m in
            self?.analysisQueue.async { self?.analyze(m) }
        }
    }

    private func analyze(_ m: FrameMeasurement) {
        let out = tracker.add(m)
        var rampResult: RampDetector.Result?
        var img: CGImage?
        if let mask = m.mask {
            rampResult = RampDetector.detect(mask: mask, width: m.width, height: m.height)
            stateLock.lock(); let needs = viewNeedsMask; let tog = maskToggles; stateLock.unlock()
            if needs { img = Self.makeMaskImage(mask, width: m.width, height: m.height, toggles: tog) }
        }
        stateLock.lock()
        processedCount += 1
        pendingOutput = out
        if let mk = out.marker {
            markerTrail.append(mk)
            if markerTrail.count > 480 { markerTrail.removeFirst(markerTrail.count - 480) }
        }
        if let r = rampResult {
            pendingRamp = r
            rampHistory.append(r.angleDegrees)
            if rampHistory.count > 15 { rampHistory.removeFirst() }
        }
        if let img { pendingMask = img; pendingMaskDirty = true }
        stateLock.unlock()
    }

    static func makeMaskImage(_ mask: Data, width: Int, height: Int, toggles: (Bool, Bool, Bool)) -> CGImage? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let c0: (UInt8, UInt8, UInt8) = (0, 230, 60)
        let c1: (UInt8, UInt8, UInt8) = (30, 100, 255)
        mask.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<(width * height) {
                let o = i * 4
                if toggles.2 && p[o + 2] > 127 { rgba[o] = 255; rgba[o + 1] = 215; rgba[o + 3] = 255 }
                if toggles.0 && p[o] > 127 { rgba[o] = c0.0; rgba[o + 1] = c0.1; rgba[o + 2] = c0.2; rgba[o + 3] = 255 }
                if toggles.1 && p[o + 1] > 127 { rgba[o] = c1.0; rgba[o + 1] = c1.1; rgba[o + 2] = c1.2; rgba[o + 3] = 255 }
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: - Atualização da tela

    private func refresh() {
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        arrivalTimes.removeAll { now - $0 > 1 }
        let fps = Double(arrivalTimes.count)
        let sorted = ptsDeltas.sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let conn = currentConnection
        let info = pendingDeviceInfo
        let l = lost, sk = skipped, bl = max(0, receivedCount - processedCount)
        let out = pendingOutput
        let r = pendingRamp
        let hist = rampHistory.sorted()
        let mask = pendingMaskDirty ? pendingMask : nil
        pendingMaskDirty = false
        let tr = markerTrail
        let size = latestPixelBuffer.map { CGSize(width: CVPixelBufferGetWidth($0), height: CVPixelBufferGetHeight($0)) }
        stateLock.unlock()

        let L = live
        if L.connection != conn { L.connection = conn }
        if L.deviceInfo != info { L.deviceInfo = info }
        let rf = conn == .connected ? fps : 0
        if L.receivedFPS != rf { L.receivedFPS = rf }
        let cf = median > 0 && conn == .connected ? 1e9 / Double(median) : 0
        if abs(L.captureFPS - cf) > 0.05 { L.captureFPS = cf }
        if L.lostFrames != l { L.lostFrames = l }
        if L.skippedFrames != sk { L.skippedFrames = sk }
        if L.backlog != bl { L.backlog = bl }
        L.output = out
        if L.ramp != r { L.ramp = r }
        let ra = hist.isEmpty ? nil : hist[hist.count / 2]
        if L.rampAngle != ra { L.rampAngle = ra }
        var ta: Double?
        if let r, let s = config.trackStart, let e = config.trackEnd {
            let td = Segment(a: s, b: e).direction, bd = r.base.direction
            ta = acos(min(1.0, Double(abs(td.dx * bd.dx + td.dy * bd.dy)))) * 180 / .pi
        }
        if L.trackAngle != ta { L.trackAngle = ta }
        if let mask { L.maskImage = mask }
        if L.trail != tr { L.trail = tr }
        if let size, size != L.imageSize { L.imageSize = size }
    }

    // MARK: - Configuração

    private func trackerConfig() -> TrackerConfig {
        let c = config
        var tc = TrackerConfig()
        tc.start = c.trackStart; tc.end = c.trackEnd
        tc.lengthMeters = max(c.trackLengthCm, 0.1) / 100
        tc.radiusMeters = max(c.ballRadiusMm, 0.1) / 1000
        tc.window = max(3, c.window)
        tc.minSpeed = c.minSpeed
        tc.lower = c.lowerLimit; tc.upper = c.upperLimit
        tc.pointPositions = c.pointsCm.map { $0 / 100 }
        tc.halfWindow = max(c.instantHalfWindowMs, 1) / 1000
        tc.minTravel = max(c.minTravelCm, 0) / 100
        return tc
    }

    /// Se mudaram os pontos, o intervalo ou o raio, recalcula as medições já feitas.
    private func recomputeIfNeeded(_ list: inout [Run], _ tc: TrackerConfig) -> Bool {
        guard list.contains(where: { r in
            r.points.map(\.positionM) != tc.pointPositions || r.halfWindow != tc.halfWindow || r.radiusMeters != tc.radiusMeters
        }) else { return false }
        for i in list.indices {
            list[i].computePoints(positions: tc.pointPositions, radius: tc.radiusMeters, halfWindow: tc.halfWindow)
        }
        return true
    }

    private func applyConfig() {
        let c = config
        let tc = trackerConfig()
        if recomputeIfNeeded(&runs, tc) { saveRunsSoon() }

        let params = GPUParams(c0: c.green.gpu(), c1: c.blue.gpu(), c2: c.yellow.gpu())
        var roi = GPUROI(ax: 0, ay: 0, bx: 0, by: 0, halfWidth: 0, useROI: 0)
        if let s = c.trackStart, let e = c.trackEnd, let scale = tc.scale, c.restrictToTrack {
            let rPx = tc.radiusMeters / scale
            let d = Segment(a: s, b: e).direction
            let ext = 3 * rPx
            roi = GPUROI(ax: Float(s.x - d.dx * ext), ay: Float(s.y - d.dy * ext),
                         bx: Float(e.x + d.dx * ext), by: Float(e.y + d.dy * ext),
                         halfWidth: Float(3 * rPx + 10), useROI: 1)
        }
        processor?.update(params: params, roi: roi)
        analysisQueue.async { self.tracker.config = tc }
    }

    private func updateMaskInterval() {
        let needs = viewMode != .video
        stateLock.lock(); viewNeedsMask = needs; maskToggles = (showGreenMask, showBlueMask, showYellowMask); stateLock.unlock()
        processor?.setMaskInterval(needs ? 12 : 24)
    }

    func maskTogglesChanged() { updateMaskInterval() }

    private func save() {
        if let data = try? JSONEncoder().encode(config) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }

    func resetCounters() {
        stateLock.lock(); lost = 0; skipped = 0; stateLock.unlock()
    }

    // MARK: - Cliques sobre a imagem

    func currentPixelBuffer() -> CVPixelBuffer? {
        stateLock.lock(); defer { stateLock.unlock() }; return latestPixelBuffer
    }

    static func fitRect(image: CGSize, in view: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return .zero }
        let s = min(view.width / image.width, view.height / image.height)
        let w = image.width * s, h = image.height * s
        return CGRect(x: (view.width - w) / 2, y: (view.height - h) / 2, width: w, height: h)
    }

    func handleClick(at p: CGPoint, viewSize: CGSize) {
        let imageSize = live.imageSize
        let r = Self.fitRect(image: imageSize, in: viewSize)
        guard r.width > 0, r.contains(p) else { return }
        let ip = CGPoint(x: (p.x - r.minX) / r.width * imageSize.width, y: (p.y - r.minY) / r.height * imageSize.height)
        switch mode {
        case .none: return
        case .markStart: config.trackStart = ip; mode = .markEnd
        case .markEnd: config.trackEnd = ip; mode = .none
        case .pick(let slot):
            guard let rgb = sampleColor(at: ip) else { return }
            config[keyPath: slot.keyPath].r = rgb.0
            config[keyPath: slot.keyPath].g = rgb.1
            config[keyPath: slot.keyPath].b = rgb.2
            mode = .none
        }
    }

    /// Média de uma área 5×5 em volta do ponto.
    private func sampleColor(at p: CGPoint) -> (Double, Double, Double)? {
        guard let pb = currentPixelBuffer() else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let px = base.assumingMemoryBound(to: UInt8.self)
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for dy in -2...2 {
            for dx in -2...2 {
                let x = Int(p.x) + dx, y = Int(p.y) + dy
                guard x >= 0, y >= 0, x < w, y < h else { continue }
                let o = y * bpr + x * 4 // BGRA
                b += Double(px[o]); g += Double(px[o + 1]); r += Double(px[o + 2]); n += 1
            }
        }
        guard n > 0 else { return nil }
        return (r / n / 255, g / n / 255, b / n / 255)
    }

    static func rgbToHSV(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, v: Double) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 1e-5 {
            if mx == r { h = (g - b) / d; if h < 0 { h += 6 } }
            else if mx == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h *= 60
        }
        return (h, mx > 1e-5 ? d / mx : 0, mx)
    }

    // MARK: - Lista de medições (salva em disco)

    static var runsURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BolinhaAnalisador", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("medicoes.json")
    }

    static func loadRuns() -> [Run] {
        guard let data = try? Data(contentsOf: runsURL) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([Run].self, from: data)) ?? []
    }

    func saveRuns() {
        let snapshot = runs
        DispatchQueue.global(qos: .utility).async {
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            if let data = try? enc.encode(snapshot) { try? data.write(to: Self.runsURL, options: .atomic) }
        }
    }

    private var saveWork: DispatchWorkItem?
    private func saveRunsSoon() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveRuns() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    func deleteRuns(_ ids: Set<Int>) {
        runs.removeAll { ids.contains($0.id) }
        saveRuns()
    }

    func clearRuns() {
        let a = NSAlert()
        a.messageText = "Apagar todas as \(runs.count) medições?"
        a.informativeText = "Isso também esvazia a tabela por ângulo e não pode ser desfeito. Exporte em CSV antes, se quiser guardar."
        a.addButton(withTitle: "Apagar tudo")
        a.addButton(withTitle: "Cancelar")
        a.buttons.first?.hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        runs.removeAll()
        saveRuns()
    }

    /// Pergunta um ângulo e grava nas medições escolhidas (para corrigir o ângulo detectado).
    func askAngle(for ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        let a = NSAlert()
        a.messageText = ids.count == 1 ? "Ângulo da medição" : "Ângulo das \(ids.count) medições selecionadas"
        a.informativeText = "Graus (1 a 90). A medição passa para essa linha da tabela por ângulo."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        let current = runs.first { ids.contains($0.id) }?.rampAngleDeg
        field.stringValue = current.map { String(format: "%.1f", $0) } ?? ""
        a.accessoryView = field
        a.addButton(withTitle: "Gravar")
        a.addButton(withTitle: "Cancelar")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let deg = Double(text), deg > 0, deg <= 90 else {
            let e = NSAlert(); e.messageText = "Ângulo inválido: use um número entre 1 e 90."; e.runModal(); return
        }
        for i in runs.indices where ids.contains(runs[i].id) { runs[i].rampAngleDeg = deg }
        saveRuns()
    }

    func classify(_ ratio: Double?) -> MotionClass {
        MotionClass.classify(ratio, lower: config.lowerLimit, upper: config.upperLimit)
    }

    // MARK: - Tabela por ângulo

    /// Uma linha por grau inteiro, de 1° a 90°, com as medições cujo ângulo arredonda para ele.
    var angleBins: [AngleBin] {
        var groups = [Int: [Run]]()
        for r in runs {
            guard let a = r.rampAngleDeg, a.isFinite else { continue }
            let d = min(90, max(1, Int(a.rounded())))
            groups[d, default: []].append(r)
        }
        return (1...90).map { AngleBin(degree: $0, runs: groups[$0] ?? [], lower: config.lowerLimit, upper: config.upperLimit) }
    }

    var runsWithoutAngle: Int { runs.filter { $0.rampAngleDeg == nil }.count }

    // MARK: - Exportação CSV

    private func askCSVURL(_ prefix: String) -> URL? {
        guard !runs.isEmpty else {
            let a = NSAlert(); a.messageText = "Nenhuma medição registrada ainda."; a.runModal(); return nil
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        panel.nameFieldStringValue = "\(prefix)_\(f.string(from: Date())).csv"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func write(_ csv: String, to url: URL) {
        do { try csv.write(to: url, atomically: true, encoding: .utf8) }
        catch { NSAlert(error: error).runModal() }
    }

    private static func n(_ v: Double?, _ f: String = "%.6f") -> String { v.map { String(format: f, $0) } ?? "" }

    /// Uma linha por medição, com v, ω e ωR/v instantâneos nos três pontos.
    func exportSummaryCSV() {
        guard let url = askCSVURL("medicoes_bolinha") else { return }
        func n(_ v: Double?, _ f: String = "%.6f") -> String { Self.n(v, f) }
        let df = ISO8601DateFormatter()
        var head = "medicao,data_hora,angulo_rampa_graus"
        for name in AppConfig.pointNames {
            let p = name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            head += ",\(p)_posicao_m,\(p)_t_s,\(p)_v_m_s,\(p)_omega_rad_s,\(p)_razao_wR_v"
        }
        head += ",intervalo_ms,raio_m,razao_media_pontos,razao_media_descida,razao_global,classificacao\n"
        var csv = head
        for run in runs {
            let t0 = run.rows.first?.t ?? 0
            var line = "\(run.id),\(df.string(from: run.date)),\(n(run.rampAngleDeg, "%.2f"))"
            for i in 0..<3 {
                let p = run.point(i)
                line += ",\(n(p?.positionM)),\(n(p?.t.map { $0 - t0 })),\(n(p?.v)),\(n(p?.omega)),\(n(p?.ratio))"
            }
            line += ",\(n(2 * run.halfWindow * 1000, "%.1f")),\(n(run.radiusMeters)),\(n(run.summaryRatio)),\(n(run.meanRatio)),\(n(run.globalRatio))"
            line += ",\"\(classify(run.summaryRatio).rawValue)\"\n"
            csv += line
        }
        write(csv, to: url)
    }

    /// Todos os frames de todas as medições, com a junção verde/azul.
    func exportFullCSV() {
        guard let url = askCSVURL("medicoes_bolinha_frames") else { return }
        func n(_ v: Double?, _ f: String = "%.6f") -> String { Self.n(v, f) }
        var csv = "medicao,angulo_rampa_graus,tempo_s,seq,x_px,y_px,posicao_m,angulo_rad,orientacao_visivel,v_m_s,omega_rad_s,razao_wR_v"
        csv += ",juncao_x_px,juncao_y_px,juncao_ao_longo_pista_m,juncao_perpendicular_m\n"
        for run in runs {
            let t0 = run.rows.first?.t ?? 0
            for r in run.rows {
                csv += "\(run.id),\(n(run.rampAngleDeg, "%.2f")),\(n(r.t - t0)),\(r.seq),\(n(r.x)),\(n(r.y)),\(n(r.s)),\(n(r.theta)),\(r.thetaValid ? 1 : 0),\(n(r.v)),\(n(r.omega)),\(n(r.ratio))"
                let at = r.fx.flatMap { fx in r.fy.flatMap { run.toMeters(fx, $0, alongTrack: true) } }
                csv += ",\(n(r.fx)),\(n(r.fy)),\(n(at?.x)),\(n(at?.y))\n"
            }
        }
        write(csv, to: url)
    }

    /// Tabela por ângulo: uma linha por grau (1–90), com as estatísticas de ωR/v.
    func exportAngleCSV(onlyWithData: Bool) {
        guard let url = askCSVURL("tabela_por_angulo") else { return }
        func n(_ v: Double?, _ f: String = "%.6f") -> String { Self.n(v, f) }
        var csv = "angulo_graus,n_medicoes,razao_wR_v_media,desvio_padrao,razao_min,razao_max,v_p1_media_m_s,v_p2_media_m_s,v_p3_media_m_s,n_sem_deslizamento,percentual_sem_deslizamento,classificacao_media,medicoes\n"
        for b in angleBins where !onlyWithData || b.count > 0 {
            csv += "\(b.degree),\(b.count),\(n(b.mean)),\(n(b.sd)),\(n(b.min)),\(n(b.max)),\(n(b.meanV[0])),\(n(b.meanV[1])),\(n(b.meanV[2])),"
            csv += "\(b.rollingCount),\(n(b.rollingPercent, "%.1f")),\"\(b.count > 0 ? classify(b.mean).rawValue : "")\",\"\(b.runIDs.map(String.init).joined(separator: " "))\"\n"
        }
        write(csv, to: url)
    }
}

/// Resumo das medições de um grau da tabela.
struct AngleBin: Identifiable {
    let degree: Int
    let runIDs: [Int]
    let ratios: [Double]
    let mean: Double?
    let sd: Double?
    let min: Double?
    let max: Double?
    let meanV: [Double?]
    let rollingCount: Int
    var id: Int { degree }
    var count: Int { runIDs.count }
    var rollingPercent: Double? { ratios.isEmpty ? nil : 100 * Double(rollingCount) / Double(ratios.count) }

    init(degree: Int, runs: [Run], lower: Double, upper: Double) {
        self.degree = degree
        runIDs = runs.map(\.id)
        let r = runs.compactMap(\.summaryRatio).filter(\.isFinite)
        ratios = r
        if r.isEmpty {
            mean = nil; sd = nil; min = nil; max = nil
        } else {
            let m = r.reduce(0, +) / Double(r.count)
            mean = m
            sd = r.count > 1 ? sqrt(r.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(r.count - 1)) : nil
            min = r.min(); max = r.max()
        }
        meanV = (0..<3).map { i in
            let v = runs.compactMap { $0.point(i)?.v }
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        rollingCount = r.filter { $0 >= lower && $0 <= upper }.count
    }
}

/// Valores que mudam a cada frame. Só as partes da tela que os mostram (vídeo, sobreposições,
/// resultados ao vivo, conexão) observam este objeto; botões, listas e campos não são redesenhados.
final class LiveState: ObservableObject {
    @Published var connection: ConnectionState = .noDevice
    @Published var deviceInfo = ""
    @Published var receivedFPS = 0.0
    @Published var captureFPS = 0.0
    @Published var lostFrames = 0
    @Published var skippedFrames = 0
    @Published var backlog = 0
    @Published var output = TrackerOutput()
    @Published var rampAngle: Double?
    @Published var ramp: RampDetector.Result?
    @Published var trackAngle: Double?
    @Published var maskImage: CGImage?
    @Published var imageSize = CGSize(width: 1280, height: 720)
    /// Rastro recente do ponto de referência (junção verde/azul), em pixels.
    @Published var trail: [CGPoint] = []
}
