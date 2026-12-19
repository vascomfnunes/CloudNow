import Foundation
@preconcurrency import LiveKitWebRTC

typealias ObjectMap = [String: Any]

@MainActor
final class NativePeer: NSObject {
    private let factory: LKRTCPeerConnectionFactory
    private let send: (ObjectMap) -> Void
    private let video: VideoOutput
    private var connection: LKRTCPeerConnection?
    private var channels: [Int: LKRTCDataChannel] = [:]
    private var source: LKRTCVideoSource?
    private var pump: Task<Void, Never>?
    private var track: LKRTCVideoTrack?
    private var lastState = ""

    init(factory: LKRTCPeerConnectionFactory, options: ObjectMap, video: VideoOutput,
         send: @escaping (ObjectMap) -> Void) throws
    {
        self.factory = factory
        self.video = video
        self.send = send
        super.init()
        let config = LKRTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        let servers = options["iceServers"] as? [ObjectMap] ?? []
        config.iceServers = servers.prefix(8).compactMap { server in
            let urls = server["urls"] as? [String] ?? [server["urls"] as? String ?? ""]
            let allowed = urls.prefix(8).filter { url in
                url.utf8.count < 2048 && ["stun:", "turn:", "turns:"].contains(where: url.hasPrefix)
            }
            guard !allowed.isEmpty else { return nil }
            return LKRTCIceServer(urlStrings: allowed, username: server["username"] as? String,
                                  credential: server["credential"] as? String)
        }
        if options["iceTransportPolicy"] as? String == "relay" {
            config.iceTransportPolicy = .relay
        }
        connection = factory.peerConnection(with: config, constraints: constraints, delegate: self)
        guard connection != nil else { throw Failure("create") }
    }

    private var constraints: LKRTCMediaConstraints {
        LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    }

    func close() {
        pump?.cancel()
        if let track {
            track.remove(video)
        }
        track = nil
        for channel in channels.values {
            channel.delegate = nil
        }
        channels.removeAll()
        connection?.delegate = nil
        connection?.close()
        connection = nil
    }

    func perform(_ operation: String, _ args: ObjectMap, local: Bool) async throws -> Any {
        guard let pc = connection else { throw Failure("closed") }
        let key = args["channel"] as? Int ?? -1
        switch operation {
        case "transceiver":
            let kind = args["kind"] as? String == "audio" ? "audio" : "video"
            let options = LKRTCRtpTransceiverInit()
            options.direction = .recvOnly
            guard pc.transceivers.count < 8,
                  let transceiver = pc.addTransceiver(of: kind == "audio" ? .audio : .video, init: options)
            else { throw Failure("transceiver") }
            let codecs = factory.rtpReceiverCapabilities(forKind: kind).codecs.filter {
                kind == "audio" ? $0.name.lowercased() == "opus" :
                    $0.name.lowercased() == "h264" && $0.parameters["packetization-mode"] == "1"
            }
            guard !codecs.isEmpty else { throw Failure("codec") }
            try transceiver.setCodecPreferences(codecs, error: ())
        case "channel":
            let config = LKRTCDataChannelConfiguration()
            config.isOrdered = args["ordered"] as? Bool ?? true
            config.protocol = args["protocol"] as? String ?? ""
            if let limit = args["maxRetransmits"] as? Int {
                guard let value = UInt16(exactly: limit) else { throw Failure("retransmits") }
                config.maxRetransmits = Int32(value)
            }
            guard let label = args["label"] as? String, channels.count < 16, key >= 0, channels[key] == nil,
                  let dc = pc.dataChannel(forLabel: label, configuration: config) else { throw Failure("channel") }
            channels[key] = dc
            dc.delegate = self
        case "send":
            guard let dc = channels[key], let text = args["payload"] as? String else { throw Failure("send") }
            let binary = args["binary"] as? Bool == true
            guard let data = binary ? Data(base64Encoded: text) : Data(text.utf8),
                  dc.sendData(LKRTCDataBuffer(data: data, isBinary: binary)) else { throw Failure("send") }
        case "channelClose": channels[key]?.close()
        case "offer", "answer":
            let sdp = operation == "offer" ? try await pc.offer(for: constraints) : try await pc.answer(for: constraints)
            return ["type": operation, "sdp": sdp.sdp]
        case "local", "remote":
            guard let type = args["type"] as? String, ["offer", "answer"].contains(type),
                  let sdp = args["sdp"] as? String else { throw Failure("description") }
            let desc = LKRTCSessionDescription(type: type == "offer" ? .offer : .answer, sdp: sdp)
            if operation == "local" {
                try await pc.setLocalDescription(desc)
            } else {
                try await pc.setRemoteDescription(desc)
            }
            publishState()
            if let incoming = pc.receivers.compactMap({ $0.track as? LKRTCVideoTrack }).first, track == nil {
                track = incoming
                incoming.add(video)
                send(["event": "track", "kind": "video"])
            }
        case "candidate":
            if let sdp = args["candidate"] as? String, !sdp.isEmpty {
                let index = args["sdpMLineIndex"] as? Int ?? 0
                guard let line = Int32(exactly: index) else { throw Failure("line") }
                try await pc.add(LKRTCIceCandidate(sdp: sdp, sdpMLineIndex: line, sdpMid: args["sdpMid"] as? String))
            }
        case "stats":
            let report = await pc.statistics()
            return report.statistics.values.compactMap { stat -> ObjectMap? in
                guard ["inbound-rtp", "codec", "data-channel", "candidate-pair", "transport"].contains(stat.type) else { return nil }
                var row: ObjectMap = ["id": stat.id, "type": stat.type, "timestamp": stat.timestamp_us / 1000]
                for (key, value) in stat.values where value is NSNumber || value is NSString {
                    row[key] = value
                }
                return row
            }
        case "source" where local:
            let source = factory.videoSource()
            guard self.source == nil, pc.add(factory.videoTrack(with: source, trackId: "pattern"), streamIds: ["test"]) != nil
            else { throw Failure("source") }
            self.source = source
        case "pump" where local:
            guard let source, pump == nil else { throw Failure("source") }
            _ = pc.setBweMinBitrateBps(nil, currentBitrateBps: 15_000_000, maxBitrateBps: nil)
            pump = Task { try? await VideoOutput.pattern(source) }
        default: throw Failure("operation")
        }
        return NSNull()
    }

    private func publishState() {
        guard let pc = connection else { return }
        let state = ["new", "connecting", "connected", "disconnected", "failed", "closed"][Int(pc.connectionState.rawValue)]
        let ice = ["new", "checking", "connected", "completed", "failed", "disconnected", "closed", "closed"][Int(pc.iceConnectionState.rawValue)]
        let gathering = ["new", "gathering", "complete"][Int(pc.iceGatheringState.rawValue)]
        let key = state + ice + gathering
        guard lastState != key else { return }
        lastState = key
        var result: ObjectMap = ["event": "state", "connectionState": state, "iceConnectionState": ice, "iceGatheringState": gathering]
        if gathering == "complete", let local = pc.localDescription {
            result["sdp"] = local.sdp
        }
        send(result)
    }

    private func publishChannel(_ dc: LKRTCDataChannel) {
        guard let key = channels.first(where: { $0.value === dc })?.key else { return }
        send(["event": "channel", "channel": key, "id": dc.channelId,
              "state": ["connecting", "open", "closing", "closed"][Int(dc.readyState.rawValue)]])
    }
}

extension NativePeer: LKRTCPeerConnectionDelegate, LKRTCDataChannelDelegate {
    nonisolated func peerConnectionShouldNegotiate(_: LKRTCPeerConnection) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCSignalingState) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCIceConnectionState) {
        update()
    }

    nonisolated func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCPeerConnectionState) {
        update()
    }

    nonisolated func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCIceGatheringState) {
        update()
    }

    private nonisolated func update() {
        Task { @MainActor [weak self] in self?.publishState() }
    }

    nonisolated func peerConnection(_: LKRTCPeerConnection, didRemove _: [LKRTCIceCandidate]) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didAdd _: LKRTCMediaStream) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didRemove _: LKRTCMediaStream) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {
        let sdp = candidate.sdp, mid = candidate.sdpMid ?? "", index = candidate.sdpMLineIndex
        Task { @MainActor [weak self] in
            self?.send(["event": "candidate", "candidate": sdp, "sdpMid": mid, "sdpMLineIndex": index])
        }
    }

    nonisolated func peerConnection(_: LKRTCPeerConnection, didOpen dc: LKRTCDataChannel) {
        Task { @MainActor [weak self] in
            guard let self, connection != nil, channels.count < 16 else { return }
            let key = -channels.count - 1
            channels[key] = dc
            dc.delegate = self
            send(["event": "incoming", "channel": key, "label": dc.label, "ordered": dc.isOrdered, "id": dc.channelId])
            publishChannel(dc)
        }
    }

    nonisolated func dataChannelDidChangeState(_ dc: LKRTCDataChannel) {
        Task { @MainActor [weak self] in self?.publishChannel(dc) }
    }

    nonisolated func dataChannel(_ dc: LKRTCDataChannel, didReceiveMessageWith buffer: LKRTCDataBuffer) {
        let binary = buffer.isBinary
        let payload = binary ? buffer.data.base64EncodedString() : String(decoding: buffer.data, as: UTF8.self)
        Task { @MainActor [weak self] in
            guard let self, let key = channels.first(where: { $0.value === dc })?.key else { return }
            send(["event": "message", "channel": key, "binary": binary, "payload": payload])
        }
    }
}
