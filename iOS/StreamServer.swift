import Foundation
import Darwin

/// Servidor TCP que escuta só no endereço local (127.0.0.1) do iPhone.
/// O Mac chega até ele pelo cabo USB através do usbmuxd; nada passa por Wi‑Fi.
final class StreamServer {
    let port: UInt16
    /// Limite da fila de envio. Se o cabo não der conta, pacotes são descartados
    /// (o Mac vê o buraco na sequência e mostra como frame perdido).
    private let maxQueuedBytes = 48 * 1024 * 1024

    private let cond = NSCondition()
    private var listenFD: Int32 = -1
    private var clientFD: Int32 = -1
    private var queue: [Data] = []
    private var queuedBytes = 0
    private var _droppedPackets = 0
    private var _sentBytes = 0

    /// Chamado (em outra thread) quando o Mac conecta ou desconecta.
    var onConnectionChange: ((Bool) -> Void)?
    /// Chamado quando um pacote teve de ser descartado por falta de banda.
    var onOverflow: (() -> Void)?

    init(port: UInt16) { self.port = port }

    var isConnected: Bool { cond.lock(); defer { cond.unlock() }; return clientFD >= 0 }
    var droppedPackets: Int { cond.lock(); defer { cond.unlock() }; return _droppedPackets }
    var sentBytes: Int { cond.lock(); defer { cond.unlock() }; return _sentBytes }

    func start() {
        let a = Thread { [weak self] in self?.acceptLoop() }
        a.name = "usb.accept"; a.start()
        let s = Thread { [weak self] in self?.sendLoop() }
        s.name = "usb.send"; s.qualityOfService = .userInteractive; s.start()
    }

    /// Enfileira um pacote para envio. Nunca bloqueia quem chama.
    func send(_ data: Data) {
        cond.lock()
        guard clientFD >= 0 else { cond.unlock(); return }
        if queuedBytes + data.count > maxQueuedBytes {
            _droppedPackets += 1
            cond.unlock()
            onOverflow?()
            return
        }
        queue.append(data)
        queuedBytes += data.count
        cond.signal()
        cond.unlock()
    }

    // MARK: - Internals

    private func makeListener() -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian // 127.0.0.1
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard ok, listen(fd, 4) == 0 else { close(fd); return -1 }
        return fd
    }

    private func acceptLoop() {
        while true {
            if listenFD < 0 {
                listenFD = makeListener()
                if listenFD < 0 { sleep(1); continue }
            }
            let fd = accept(listenFD, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                // O iOS pode invalidar o socket quando o app vai para segundo plano.
                close(listenFD); listenFD = -1
                sleep(1)
                continue
            }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
            var buf: Int32 = 4 * 1024 * 1024
            setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &buf, socklen_t(MemoryLayout<Int32>.size))

            cond.lock()
            let old = clientFD
            clientFD = fd
            queue.removeAll(); queuedBytes = 0
            cond.unlock()
            if old >= 0 { close(old) }
            onConnectionChange?(true)
        }
    }

    private func sendLoop() {
        while true {
            cond.lock()
            while queue.isEmpty { cond.wait() }
            let data = queue.removeFirst()
            queuedBytes -= data.count
            let fd = clientFD
            cond.unlock()
            guard fd >= 0 else { continue }
            if writeAll(fd, data) {
                cond.lock(); _sentBytes += data.count; cond.unlock()
            } else {
                disconnect(fd)
            }
        }
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var remaining = raw.count
            while remaining > 0 {
                let n = Darwin.send(fd, p, remaining, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                remaining -= n
                p = p.advanced(by: n)
            }
            return true
        }
    }

    private func disconnect(_ fd: Int32) {
        cond.lock()
        let wasCurrent = clientFD == fd
        if wasCurrent { clientFD = -1; queue.removeAll(); queuedBytes = 0 }
        cond.unlock()
        close(fd)
        if wasCurrent { onConnectionChange?(false) }
    }
}
