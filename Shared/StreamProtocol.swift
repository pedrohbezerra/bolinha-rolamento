import Foundation

/// Protocolo de pacotes entre o iPhone e o Mac (TCP sobre USB via usbmuxd).
///
/// Cada pacote = cabeçalho fixo de 32 bytes (little endian) + dados:
///   0  magic   UInt32  "BOLA"
///   4  type    UInt8   (PacketType)
///   5  flags   UInt8   (bit 0 = keyframe)
///   6  reservado UInt16
///   8  seq     UInt64  número de sequência do frame capturado
///  16  pts     Int64   timestamp de captura em nanossegundos
///  24  length  UInt32  tamanho dos dados que vêm depois do cabeçalho
///  28  reservado UInt32
enum StreamProtocol {
    static let port: UInt16 = 2345
    static let magic: UInt32 = 0x424F_4C41 // "BOLA"
    static let headerSize = 32
    static let maxPayload = 32 * 1024 * 1024
}

enum PacketType: UInt8 {
    /// JSON com informações do aparelho/câmera.
    case hello = 0
    /// Parâmetros do codificador: [codec UInt8][quantidade UInt8] + ([tamanho UInt32][bytes])...
    case formatDescription = 1
    /// Um frame comprimido (NAL units com prefixo de 4 bytes de tamanho).
    case frame = 2
    /// Início de transmissão: o Mac reinicia a contagem de sequência a partir de `seq`.
    case streamStart = 3
}

enum VideoCodec: UInt8 {
    case h264 = 1
    case hevc = 2
}

struct PacketHeader {
    static let keyframeFlag: UInt8 = 1

    var type: UInt8
    var flags: UInt8
    var seq: UInt64
    var ptsNanos: Int64
    var length: UInt32

    var isKeyframe: Bool { flags & PacketHeader.keyframeFlag != 0 }

    func encoded() -> Data {
        var d = Data(capacity: StreamProtocol.headerSize)
        d.appendLE(StreamProtocol.magic)
        d.append(type)
        d.append(flags)
        d.appendLE(UInt16(0))
        d.appendLE(seq)
        d.appendLE(ptsNanos)
        d.appendLE(length)
        d.appendLE(UInt32(0))
        return d
    }

    /// Lê um cabeçalho a partir de `bytes` (precisa ter pelo menos 32 bytes).
    static func decode(_ bytes: UnsafeRawBufferPointer) -> PacketHeader? {
        guard bytes.count >= StreamProtocol.headerSize else { return nil }
        let magic = bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian
        guard magic == StreamProtocol.magic else { return nil }
        return PacketHeader(
            type: bytes[4],
            flags: bytes[5],
            seq: bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian,
            ptsNanos: bytes.loadUnaligned(fromByteOffset: 16, as: Int64.self).littleEndian,
            length: bytes.loadUnaligned(fromByteOffset: 24, as: UInt32.self).littleEndian
        )
    }

    static func packet(type: PacketType, flags: UInt8 = 0, seq: UInt64 = 0, ptsNanos: Int64 = 0, payload: Data) -> Data {
        var d = PacketHeader(type: type.rawValue, flags: flags, seq: seq, ptsNanos: ptsNanos,
                             length: UInt32(payload.count)).encoded()
        d.append(payload)
        return d
    }
}

enum FormatPayload {
    static func encode(codec: VideoCodec, parameterSets: [Data]) -> Data {
        var d = Data()
        d.append(codec.rawValue)
        d.append(UInt8(parameterSets.count))
        for set in parameterSets {
            d.appendLE(UInt32(set.count))
            d.append(set)
        }
        return d
    }

    static func decode(_ data: Data) -> (VideoCodec, [Data])? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, let codec = VideoCodec(rawValue: bytes[0]) else { return nil }
        let count = Int(bytes[1])
        var offset = 2
        var sets: [Data] = []
        for _ in 0..<count {
            guard offset + 4 <= bytes.count else { return nil }
            let len = Int(UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
                          UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24)
            offset += 4
            guard offset + len <= bytes.count else { return nil }
            sets.append(Data(bytes[offset..<offset + len]))
            offset += len
        }
        return (codec, sets)
    }
}

struct HelloInfo: Codable {
    var device: String
    var width: Int
    var height: Int
    var fps: Double
    var codec: String
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
