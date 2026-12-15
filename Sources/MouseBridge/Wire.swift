import Foundation
import CoreGraphics

enum WireType: UInt8 {
    case hello = 1
    case enter = 2
    case exit = 3
    case move = 4
    case button = 5
    case scroll = 6
    case key = 7
    case flags = 8
    case ping = 9
    case pong = 10
    case helloAck = 11
    case error = 12
}

enum Side: String, CaseIterable {
    case left, right, top, bottom

    var displayName: String {
        switch self {
        case .left: return "左边缘"
        case .right: return "右边缘"
        case .top: return "顶部边缘"
        case .bottom: return "底部边缘"
        }
    }

    var wireByte: UInt8 {
        switch self {
        case .left: return 0
        case .right: return 1
        case .top: return 2
        case .bottom: return 3
        }
    }

    init?(wireByte: UInt8) {
        switch wireByte {
        case 0: self = .left
        case 1: self = .right
        case 2: self = .top
        case 3: self = .bottom
        default: return nil
        }
    }
}

struct WireMessage {
    let type: WireType
    let payload: Data
}

struct FrameParser {
    private var buffer = Data()

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    /// Returns nil if the stream is malformed and must be closed.
    mutating func append(_ chunk: Data) -> [WireMessage]? {
        buffer.append(chunk)
        var out: [WireMessage] = []
        while buffer.count >= 4 {
            let length = (Int(buffer[0]) << 24) | (Int(buffer[1]) << 16) | (Int(buffer[2]) << 8) | Int(buffer[3])
            guard length >= 1, length <= 2_000_000 else {
                buffer.removeAll()
                return nil
            }
            let total = 4 + length
            if buffer.count < total { break }
            guard let type = WireType(rawValue: buffer[4]) else {
                buffer.removeAll()
                return nil
            }
            let start = buffer.startIndex + 5
            let end = buffer.startIndex + total
            let payload = Data(buffer[start..<end])
            buffer.removeSubrange(buffer.startIndex..<end)
            out.append(WireMessage(type: type, payload: payload))
        }
        return out
    }
}

// MARK: - Little-endian helpers

private func le16(_ v: UInt16) -> Data {
    var x = v.littleEndian
    return withUnsafeBytes(of: &x) { Data($0) }
}

private func le32(_ v: Int32) -> Data {
    var x = v.littleEndian
    return withUnsafeBytes(of: &x) { Data($0) }
}

private func le32(_ v: UInt32) -> Data {
    var x = v.littleEndian
    return withUnsafeBytes(of: &x) { Data($0) }
}

private func le64(_ v: UInt64) -> Data {
    var x = v.littleEndian
    return withUnsafeBytes(of: &x) { Data($0) }
}

private func leDouble(_ v: Double) -> Data {
    return le64(v.bitPattern)
}

private extension Data {
    func rdU16(_ i: Int) -> UInt16 {
        return UInt16(self[i]) | (UInt16(self[i + 1]) << 8)
    }
    func rdU32(_ i: Int) -> UInt32 {
        return UInt32(self[i]) | (UInt32(self[i + 1]) << 8) | (UInt32(self[i + 2]) << 16) | (UInt32(self[i + 3]) << 24)
    }
    func rdI32(_ i: Int) -> Int32 { return Int32(bitPattern: rdU32(i)) }
    func rdU64(_ i: Int) -> UInt64 {
        var v: UInt64 = 0
        for n in 0..<8 { v |= UInt64(self[i + n]) << UInt64(8 * n) }
        return v
    }
    func rdDouble(_ i: Int) -> Double { return Double(bitPattern: rdU64(i)) }
}

// MARK: - Message encoding / decoding

enum Wire {
    static func frame(_ type: WireType, _ payload: Data = Data()) -> Data {
        var d = Data(capacity: payload.count + 5)
        var length = UInt32(payload.count + 1).bigEndian
        d.append(withUnsafeBytes(of: &length) { Data($0) })
        d.append(type.rawValue)
        d.append(payload)
        return d
    }

    static func hello(token: String) -> Data {
        return frame(.hello, Data(token.utf8))
    }

    static func helloAck() -> Data {
        return frame(.helloAck)
    }

    static func error(_ text: String) -> Data {
        return frame(.error, Data(text.utf8))
    }

    static func ping(_ timestamp: UInt64) -> Data {
        return frame(.ping, le64(timestamp))
    }

    static func pong(_ timestamp: UInt64) -> Data {
        return frame(.pong, le64(timestamp))
    }

    static func enter(side: Side, fraction: Double) -> Data {
        var p = Data([side.wireByte])
        p.append(leDouble(fraction))
        return frame(.enter, p)
    }

    /// Client -> server: no payload. Server -> client: 8-byte entrance fraction.
    static func exit(fraction: Double? = nil) -> Data {
        if let fraction { return frame(.exit, leDouble(fraction)) }
        return frame(.exit)
    }

    static func move(dx: Int32, dy: Int32) -> Data {
        var p = le32(dx)
        p.append(le32(dy))
        return frame(.move, p)
    }

    static func button(number: Int32, down: Bool, clickState: UInt16) -> Data {
        var p = Data([UInt8(truncatingIfNeeded: number), down ? 1 : 0])
        p.append(le16(clickState))
        return frame(.button, p)
    }

    static func scroll(lineX: Int32, lineY: Int32, pointX: Int32, pointY: Int32,
                       phase: Int32, momentum: Int32, continuous: Int32, count: Int32) -> Data {
        var p = Data()
        for v in [lineX, lineY, pointX, pointY, phase, momentum, continuous, count] { p.append(le32(v)) }
        return frame(.scroll, p)
    }

    static func key(keyCode: UInt16, down: Bool, autoRepeat: Bool) -> Data {
        var p = le16(keyCode)
        p.append(down ? 1 : 0)
        p.append(autoRepeat ? 1 : 0)
        return frame(.key, p)
    }

    static func flags(keyCode: UInt16, flags: UInt64) -> Data {
        var p = le16(keyCode)
        p.append(le64(flags))
        return frame(.flags, p)
    }

    static func readEnter(_ payload: Data) -> (side: Side, fraction: Double)? {
        guard payload.count == 9, let side = Side(wireByte: payload[payload.startIndex]) else { return nil }
        return (side, payload.rdDouble(payload.startIndex + 1))
    }

    static func readExitFraction(_ payload: Data) -> Double? {
        guard payload.count == 8 else { return nil }
        return payload.rdDouble(payload.startIndex)
    }

    static func readMove(_ payload: Data) -> (dx: Int32, dy: Int32)? {
        guard payload.count == 8 else { return nil }
        return (payload.rdI32(payload.startIndex), payload.rdI32(payload.startIndex + 4))
    }

    static func readButton(_ payload: Data) -> (number: Int32, down: Bool, clickState: UInt16)? {
        guard payload.count == 4 else { return nil }
        return (Int32(payload[payload.startIndex]), payload[payload.startIndex + 1] != 0, payload.rdU16(payload.startIndex + 2))
    }

    static func readScroll(_ payload: Data) -> [Int32]? {
        guard payload.count == 32 else { return nil }
        var out: [Int32] = []
        for n in 0..<8 { out.append(payload.rdI32(payload.startIndex + n * 4)) }
        return out
    }

    static func readKey(_ payload: Data) -> (keyCode: UInt16, down: Bool, autoRepeat: Bool)? {
        guard payload.count == 4 else { return nil }
        return (payload.rdU16(payload.startIndex), payload[payload.startIndex + 2] != 0, payload[payload.startIndex + 3] != 0)
    }

    static func readFlags(_ payload: Data) -> (keyCode: UInt16, flags: UInt64)? {
        guard payload.count == 10 else { return nil }
        return (payload.rdU16(payload.startIndex), payload.rdU64(payload.startIndex + 2))
    }

    static func readTimestamp(_ payload: Data) -> UInt64? {
        guard payload.count == 8 else { return nil }
        return payload.rdU64(payload.startIndex)
    }
}
