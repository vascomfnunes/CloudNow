import Foundation

/// Minimal, zero-dependency Protobuf3 wire encoder for Amazon Luna DataChannels.
nonisolated struct LunaProtoWriter {
    private(set) var data = Data()

    mutating func writeVarint(_ value: UInt64) {
        var remaining = value
        while remaining >= 0x80 {
            data.append(UInt8((remaining & 0x7F) | 0x80))
            remaining >>= 7
        }
        data.append(UInt8(remaining))
    }

    mutating func writeTag(field: Int, wireType: UInt8) {
        writeVarint((UInt64(field) << 3) | UInt64(wireType))
    }

    mutating func writeUInt32(field: Int, value: UInt32, omitIfZero: Bool = true) {
        if omitIfZero, value == 0 {
            return
        }
        writeTag(field: field, wireType: 0)
        writeVarint(UInt64(value))
    }

    mutating func writeUInt64(field: Int, value: UInt64, omitIfZero: Bool = true) {
        if omitIfZero, value == 0 {
            return
        }
        writeTag(field: field, wireType: 0)
        writeVarint(value)
    }

    mutating func writeInt64(field: Int, value: Int64, omitIfZero: Bool = true) {
        if omitIfZero, value == 0 {
            return
        }
        writeTag(field: field, wireType: 0)
        writeVarint(UInt64(bitPattern: value))
    }

    mutating func writeSInt32(field: Int, value: Int32, omitIfZero: Bool = true) {
        if omitIfZero, value == 0 {
            return
        }
        let zigzag = UInt32(bitPattern: (value << 1) ^ (value >> 31))
        writeTag(field: field, wireType: 0)
        writeVarint(UInt64(zigzag))
    }

    mutating func writeString(field: Int, value: String, omitIfEmpty: Bool = true) {
        if omitIfEmpty, value.isEmpty {
            return
        }
        writeBytes(field: field, value: Data(value.utf8), omitIfEmpty: omitIfEmpty)
    }

    mutating func writeBytes(field: Int, value: Data, omitIfEmpty: Bool = true) {
        if omitIfEmpty, value.isEmpty {
            return
        }
        writeTag(field: field, wireType: 2)
        writeVarint(UInt64(value.count))
        data.append(value)
    }

    mutating func writeMessage(field: Int, _ build: (inout LunaProtoWriter) -> Void) {
        var nested = LunaProtoWriter()
        build(&nested)
        writeTag(field: field, wireType: 2)
        writeVarint(UInt64(nested.data.count))
        data.append(nested.data)
    }
}

/// Minimal Protobuf3 wire reader for decoding Luna server DataChannel responses.
nonisolated struct LunaProtoReader {
    private let bytes: [UInt8]
    private var index = 0

    init(data: Data) {
        bytes = Array(data)
    }

    var hasRemaining: Bool {
        index < bytes.count
    }

    mutating func readVarint() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            index += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
        }
        return nil
    }

    mutating func readTag() -> (field: Int, wireType: UInt8)? {
        guard let tag = readVarint(), tag > 0 else { return nil }
        return (Int(tag >> 3), UInt8(tag & 0x07))
    }

    mutating func readLengthDelimited() -> Data? {
        guard let length = readVarint(),
              let count = Int(exactly: length),
              count >= 0,
              count <= bytes.count - index
        else { return nil }
        let slice = Data(bytes[index ..< (index + count)])
        index += count
        return slice
    }

    mutating func skip(wireType: UInt8) -> Bool {
        switch wireType {
        case 0:
            return readVarint() != nil
        case 1:
            guard index + 8 <= bytes.count else { return false }
            index += 8
            return true
        case 2:
            return readLengthDelimited() != nil
        case 5:
            guard index + 4 <= bytes.count else { return false }
            index += 4
            return true
        default:
            return false
        }
    }
}

/// Strips the 16-byte little-endian framing header (`uint64 timestamp`, `uint32 length`, `uint32 flags`)
/// prepended by Luna's server on incoming WebRTC DataChannel binary messages.
nonisolated enum LunaServerFrame {
    static func unwrapPayload(from frame: Data) -> Data? {
        guard frame.count >= 16 else { return nil }
        let length = frame.withUnsafeBytes { raw -> UInt32 in
            raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian
        }
        let payloadLength = Int(length)
        guard payloadLength > 0, 16 + payloadLength <= frame.count else {
            return nil
        }
        return frame.subdata(in: 16 ..< (16 + payloadLength))
    }
}
