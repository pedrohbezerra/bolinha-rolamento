import Foundation
import Darwin

/// Cliente mínimo do usbmuxd (/var/run/usbmuxd), o serviço do macOS que fala com o iPhone pelo cabo.
/// Mesmo princípio da biblioteca PeerTalk: pedimos ao usbmuxd um túnel TCP até uma porta do iPhone.
enum USBMux {
    static let socketPath = "/var/run/usbmuxd"

    static func openSocket() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() where i < raw.count - 1 { raw[i] = b }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        if !ok { close(fd); return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    private static func baseMessage(_ type: String) -> [String: Any] {
        ["MessageType": type, "ClientVersionString": "BolinhaAnalisador", "ProgName": "BolinhaAnalisador"]
    }

    static func sendPlist(_ fd: Int32, _ plist: [String: Any], tag: UInt32) -> Bool {
        guard let body = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return false }
        var msg = Data()
        msg.appendLE(UInt32(16 + body.count))
        msg.appendLE(UInt32(1))  // versão (plist)
        msg.appendLE(UInt32(8))  // tipo: plist
        msg.appendLE(tag)
        msg.append(body)
        return writeAll(fd, msg)
    }

    static func readPlist(_ fd: Int32) -> [String: Any]? {
        guard let header = readExact(fd, 16) else { return nil }
        let len = header.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian) }
        guard len >= 16, len < 1_000_000, let body = readExact(fd, len - 16) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: body, options: [], format: nil)) as? [String: Any]
    }

    /// Abre um túnel TCP até `port` no iPhone. Retorna o socket já pronto para dados brutos.
    static func connect(deviceID: Int, port: UInt16) -> Int32? {
        guard let fd = openSocket() else { return nil }
        var msg = baseMessage("Connect")
        msg["DeviceID"] = deviceID
        msg["PortNumber"] = Int(port.byteSwapped) // porta em ordem de rede
        guard sendPlist(fd, msg, tag: 1), let reply = readPlist(fd),
              (reply["Number"] as? Int) == 0 else { close(fd); return nil }
        return fd
    }

    static func readExact(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var got = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            while got < count {
                let n = read(fd, raw.baseAddress!.advanced(by: got), count - got)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                got += n
            }
            return true
        }
        return ok ? data : nil
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: off), raw.count - off)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }

    /// Fica ouvindo eventos de conexão/desconexão de aparelhos. Só considera aparelhos ligados por USB.
    final class DeviceWatcher {
        var onAttach: ((Int, String) -> Void)?
        var onDetach: ((Int) -> Void)?

        func start() {
            let t = Thread { [weak self] in self?.loop() }
            t.name = "usbmux.listen"
            t.start()
        }

        private func loop() {
            while true {
                guard let fd = USBMux.openSocket() else { sleep(1); continue }
                if USBMux.sendPlist(fd, USBMux.baseMessage("Listen"), tag: 2), USBMux.readPlist(fd) != nil {
                    while let msg = USBMux.readPlist(fd) {
                        let type = msg["MessageType"] as? String
                        let id = msg["DeviceID"] as? Int ?? -1
                        if type == "Attached" {
                            let props = msg["Properties"] as? [String: Any] ?? [:]
                            // Ignora aparelhos vistos pela rede: só cabo USB.
                            guard (props["ConnectionType"] as? String) == "USB" else { continue }
                            onAttach?(id, props["SerialNumber"] as? String ?? "")
                        } else if type == "Detached" {
                            onDetach?(id)
                        }
                    }
                }
                close(fd)
                sleep(1)
            }
        }
    }
}

enum ConnectionState: Equatable {
    case noDevice
    case waitingForApp
    case connected
}

/// Mantém a conexão com o app do iPhone, reconecta sozinho e entrega os pacotes recebidos.
final class StreamClient {
    var onPacket: ((PacketHeader, Data) -> Void)?
    var onState: ((ConnectionState) -> Void)?

    private let watcher = USBMux.DeviceWatcher()
    private let lock = NSLock()
    private var devices: [Int] = []
    private var activeFD: Int32 = -1

    func start() {
        watcher.onAttach = { [weak self] id, _ in
            guard let self else { return }
            self.lock.lock(); if !self.devices.contains(id) { self.devices.append(id) }; self.lock.unlock()
        }
        watcher.onDetach = { [weak self] id in
            guard let self else { return }
            self.lock.lock()
            self.devices.removeAll { $0 == id }
            let fd = self.activeFD
            self.lock.unlock()
            if fd >= 0 { shutdown(fd, SHUT_RDWR) }
        }
        watcher.start()
        let t = Thread { [weak self] in self?.connectLoop() }
        t.name = "usb.receive"
        t.qualityOfService = .userInteractive
        t.start()
    }

    private func connectLoop() {
        var lastState: ConnectionState?
        func set(_ s: ConnectionState) { if s != lastState { lastState = s; onState?(s) } }
        while true {
            lock.lock(); let dev = devices.last; lock.unlock()
            guard let dev else { set(.noDevice); usleep(300_000); continue }
            guard let fd = USBMux.connect(deviceID: dev, port: StreamProtocol.port) else {
                set(.waitingForApp); usleep(700_000); continue
            }
            var buf: Int32 = 8 * 1024 * 1024
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buf, socklen_t(MemoryLayout<Int32>.size))
            lock.lock(); activeFD = fd; lock.unlock()
            set(.connected)
            readLoop(fd)
            lock.lock(); activeFD = -1; lock.unlock()
            close(fd)
            set(.waitingForApp)
            usleep(300_000)
        }
    }

    private func readLoop(_ fd: Int32) {
        let chunk = 1 << 20
        var buffer = [UInt8]()
        buffer.reserveCapacity(4 * chunk)
        var start = 0
        var tmp = [UInt8](repeating: 0, count: chunk)
        while true {
            let n = tmp.withUnsafeMutableBytes { read(fd, $0.baseAddress!, chunk) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return }
            buffer.append(contentsOf: tmp[0..<n])
            // Extrai todos os pacotes completos.
            while buffer.count - start >= StreamProtocol.headerSize {
                let header = buffer.withUnsafeBytes { raw in
                    PacketHeader.decode(UnsafeRawBufferPointer(rebasing: raw[start..<start + StreamProtocol.headerSize]))
                }
                guard let header, Int(header.length) <= StreamProtocol.maxPayload else { return } // fluxo corrompido: reconecta
                let total = StreamProtocol.headerSize + Int(header.length)
                guard buffer.count - start >= total else { break }
                let payload = Data(buffer[(start + StreamProtocol.headerSize)..<(start + total)])
                start += total
                onPacket?(header, payload)
            }
            if start > 0 && (start > 4 * chunk || start == buffer.count) {
                buffer.removeFirst(start)
                start = 0
            }
        }
    }
}
