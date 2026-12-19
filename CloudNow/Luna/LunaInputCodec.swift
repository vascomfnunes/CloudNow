import Foundation

/// Encodes `proto.dcv.input.ClientMessage` packets for Luna's unreliable `inputChannel`
/// and decodes server rumble feedback (`GamePadFeedback`).
nonisolated enum LunaInputCodec {
    /// W3C standard gamepad button indices mapped to Luna's XInput button bitmask.
    private static let buttonBitmaskByIndex: [Int: UInt32] = [
        12: 1, // D-Pad Up
        13: 2, // D-Pad Down
        14: 4, // D-Pad Left
        15: 8, // D-Pad Right
        9: 16, // Start / Menu
        8: 32, // Back / Options
        10: 64, // Left Thumbstick Click (L3)
        11: 128, // Right Thumbstick Click (R3)
        4: 256, // Left Shoulder (LB)
        5: 512, // Right Shoulder (RB)
        0: 4096, // A
        1: 8192, // B
        2: 16384, // X
        3: 32768, // Y
        17: 65536, // Home / Guide
    ]

    struct GamepadSnapshot: Equatable, Sendable {
        let deviceId: UInt32
        let buttonsMask: UInt32
        let leftTrigger: UInt32
        let rightTrigger: UInt32
        let thumbLX: UInt32
        let thumbLY: UInt32
        let thumbRX: UInt32
        let thumbRY: UInt32

        static func neutral(deviceId: UInt32 = 0) -> GamepadSnapshot {
            GamepadSnapshot(
                deviceId: deviceId,
                buttonsMask: 0,
                leftTrigger: 0,
                rightTrigger: 0,
                thumbLX: 32767,
                thumbLY: 32767,
                thumbRX: 32767,
                thumbRY: 32767
            )
        }

        static func from(_ pad: LunaGamepad, deviceId: UInt32 = 0) -> GamepadSnapshot {
            var mask: UInt32 = 0
            for (index, pressed) in pad.pressed.enumerated() where pressed {
                if let bit = buttonBitmaskByIndex[index] {
                    mask |= bit
                }
            }
            let lt = pad.buttons.count > 6 ? min(255, UInt32(max(0, (pad.buttons[6] * 255).rounded()))) : 0
            let rt = pad.buttons.count > 7 ? min(255, UInt32(max(0, (pad.buttons[7] * 255).rounded()))) : 0

            // LunaGamepad already uses W3C +Y down; TempoProtocol negates Y before scaling to 0...65534.
            let lx = scaleAxis(pad.axes.count > 0 ? pad.axes[0] : 0)
            let ly = scaleAxis(pad.axes.count > 1 ? -pad.axes[1] : 0)
            let rx = scaleAxis(pad.axes.count > 2 ? pad.axes[2] : 0)
            let ry = scaleAxis(pad.axes.count > 3 ? -pad.axes[3] : 0)

            return GamepadSnapshot(
                deviceId: deviceId,
                buttonsMask: mask,
                leftTrigger: lt,
                rightTrigger: rt,
                thumbLX: lx,
                thumbLY: ly,
                thumbRX: rx,
                thumbRY: ry
            )
        }

        static func scaleAxis(_ value: Float) -> UInt32 {
            // Quantize slightly to suppress micro-jitter on idle analog sticks
            let clamped = max(-1.0, min(1.0, value))
            let deadzoned: Float = abs(clamped) < 0.04 ? 0 : clamped
            let scaled = Int(floor(32767.0 * Double(deadzoned))) + 32767
            return UInt32(max(0, min(65534, scaled)))
        }
    }

    struct RumbleFeedback: Equatable, Sendable {
        let deviceId: UInt32
        let leftMotor: UInt32
        let rightMotor: UInt32
    }

    /// Field 105: `GamePadConnectionEvent` (`status`: 0 = connected, 1 = disconnected).
    static func encodeGamepadConnection(
        deviceId: UInt32 = 0,
        connected: Bool,
        deviceType: UInt32 = 1
    ) -> Data {
        var outer = LunaProtoWriter()
        outer.writeMessage(field: 105) { event in
            event.writeUInt32(field: 1, value: deviceId, omitIfZero: false)
            event.writeUInt32(field: 2, value: connected ? 0 : 1, omitIfZero: false)
            event.writeUInt32(field: 10, value: deviceType)
        }
        return outer.data
    }

    /// Field 104: `GamePadEvent` with embedded `TempoInputLatency` (field 12).
    static func encodeGamepadEvent(
        _ snapshot: GamepadSnapshot,
        packetNumber: UInt32,
        timestampMs: Int64,
        deviceType: UInt32 = 1
    ) -> Data {
        var outer = LunaProtoWriter()
        outer.writeMessage(field: 104) { event in
            event.writeUInt32(field: 1, value: snapshot.deviceId)
            event.writeUInt32(field: 2, value: packetNumber)
            event.writeUInt32(field: 3, value: snapshot.buttonsMask)
            event.writeUInt32(field: 4, value: snapshot.leftTrigger)
            event.writeUInt32(field: 5, value: snapshot.rightTrigger)
            event.writeUInt32(field: 6, value: snapshot.thumbLX)
            event.writeUInt32(field: 7, value: snapshot.thumbLY)
            event.writeUInt32(field: 8, value: snapshot.thumbRX)
            event.writeUInt32(field: 9, value: snapshot.thumbRY)
            event.writeUInt32(field: 11, value: deviceType)
            event.writeMessage(field: 12) { til in
                til.writeInt64(field: 1, value: timestampMs)
                til.writeInt64(field: 8, value: timestampMs)
            }
        }
        return outer.data
    }

    /// Field 130: `IdleTimeoutReset`.
    static func encodeIdleTimeoutReset() -> Data {
        var outer = LunaProtoWriter()
        outer.writeMessage(field: 130) { _ in }
        return outer.data
    }

    /// Decodes a server `GamePadFeedback` rumble packet if present in an incoming `inputChannel` frame.
    static func decodeRumbleFeedback(from serverFrame: Data) -> RumbleFeedback? {
        guard let payload = LunaServerFrame.unwrapPayload(from: serverFrame) else { return nil }
        var reader = LunaProtoReader(data: payload)
        while let (field, wireType) = reader.readTag() {
            // GamePadFeedback sits under ServerMessage field 104
            if field == 104, wireType == 2, let fbData = reader.readLengthDelimited() {
                var fbReader = LunaProtoReader(data: fbData)
                var deviceId: UInt32 = 0
                var leftMotor: UInt32 = 0
                var rightMotor: UInt32 = 0
                while let (f, wt) = fbReader.readTag() {
                    if wt == 0, let val = fbReader.readVarint() {
                        switch f {
                        case 1: deviceId = UInt32(truncatingIfNeeded: val)
                        case 3: leftMotor = UInt32(truncatingIfNeeded: val)
                        case 4: rightMotor = UInt32(truncatingIfNeeded: val)
                        default: break
                        }
                    } else if !fbReader.skip(wireType: wt) {
                        break
                    }
                }
                return RumbleFeedback(deviceId: deviceId, leftMotor: leftMotor, rightMotor: rightMotor)
            } else if !reader.skip(wireType: wireType) {
                break
            }
        }
        return nil
    }
}
