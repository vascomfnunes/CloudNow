import Foundation

/// Encodes and decodes Protobuf3 messages exchanged on Luna's reliable `clientMessageChannel`.
nonisolated enum LunaControlChannelCodec {
    /// Feature negotiation message (field 30): announces server-reconfigure and display config support.
    static func encodeFeatureFlags(
        _ flags: [String] = ["server-reconfigure", "client-display-config-flag"]
    ) -> Data {
        var outer = LunaProtoWriter()
        outer.writeMessage(field: 30) { msg in
            for flag in flags {
                msg.writeString(field: 1, value: flag)
            }
        }
        return outer.data
    }

    /// Display session configuration message (field 40): requests 1920x1080 @ 60fps H.264.
    static func encodeDisplayConfig(
        width: UInt32 = 1920,
        height: UInt32 = 1080,
        refreshRate: UInt32 = 60,
        negotiationId: UInt32 = 1
    ) -> Data {
        var outer = LunaProtoWriter()
        outer.writeMessage(field: 40) { cfg in
            cfg.writeUInt32(field: 1, value: negotiationId)
            cfg.writeMessage(field: 3) { display in
                display.writeMessage(field: 1) { resolution in
                    resolution.writeUInt32(field: 1, value: width)
                    resolution.writeUInt32(field: 2, value: height)
                }
                display.writeUInt32(field: 2, value: refreshRate)
                display.writeMessage(field: 3) { _ in
                    // Zero safe-zone insets
                }
            }
            cfg.writeMessage(field: 4) { codec in
                // H.264 High profile (100), level 5.2 (52), max 4 reference frames
                codec.writeUInt32(field: 2, value: 100)
                codec.writeUInt32(field: 3, value: 52)
                codec.writeUInt32(field: 5, value: 4)
            }
            cfg.writeString(field: 5, value: "dynamic-downsampling")
            cfg.writeUInt64(field: 6, value: 6_000_000)
            cfg.writeUInt64(field: 7, value: 30_000_000)
            cfg.writeUInt64(field: 8, value: 15_000_000)
        }
        return outer.data
    }

    /// Client browser/device metadata message (field 42).
    static func encodeClientMetadata() -> Data {
        var outer = LunaProtoWriter()
        outer.writeMessage(field: 42) { container in
            container.writeMessage(field: 1) { meta in
                meta.writeString(field: 1, value: "Chrome")
                meta.writeString(field: 2, value: "159.0.0.0")
                meta.writeString(field: 3, value: "Apple TV")
                meta.writeString(field: 4, value: "tvOS")
                meta.writeString(field: 5, value: "Mac OS")
                meta.writeString(field: 6, value: "27.3.0")
            }
        }
        return outer.data
    }

    /// Periodic keepalive ping (field 20) carrying client epoch timestamp in milliseconds.
    static func encodePing(timestampMs: Int64) -> Data {
        var outer = LunaProtoWriter()
        outer.writeMessage(field: 20) { ping in
            ping.writeInt64(field: 1, value: timestampMs)
        }
        return outer.data
    }

    /// Parses a server pong on `clientMessageChannel` and returns the echoed client timestamp in ms.
    static func decodePongClientTimestampMs(from serverFrame: Data) -> Int64? {
        guard let payload = LunaServerFrame.unwrapPayload(from: serverFrame) else { return nil }
        var reader = LunaProtoReader(data: payload)
        while let (field, wireType) = reader.readTag() {
            if field == 20, wireType == 2, let pongData = reader.readLengthDelimited() {
                var pongReader = LunaProtoReader(data: pongData)
                while let (pField, pWire) = pongReader.readTag() {
                    if pField == 1, pWire == 0, let ts = pongReader.readVarint() {
                        return Int64(bitPattern: ts)
                    }
                    if !pongReader.skip(wireType: pWire) {
                        break
                    }
                }
            } else if !reader.skip(wireType: wireType) {
                break
            }
        }
        return nil
    }
}
