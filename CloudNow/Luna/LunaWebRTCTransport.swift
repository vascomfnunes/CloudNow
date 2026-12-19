import Foundation
@preconcurrency import LiveKitWebRTC
import os

private nonisolated let lunaTransportLog = Logger(
    subsystem: "com.owenselles.CloudNow2",
    category: "LunaWebRTC"
)

@MainActor
final class LunaWebRTCTransport: NSObject {
    var onConnectionStateChanged: ((LKRTCPeerConnectionState) -> Void)?
    var onControlChannelOpen: (() -> Void)?
    var onInputChannelOpen: (() -> Void)?
    var onControlMessage: ((Data) -> Void)?
    var onInputMessage: ((Data) -> Void)?

    private let peer: LKRTCPeerConnection
    private let video: LunaVideoOutput
    private var videoTrack: LKRTCVideoTrack?
    private var controlChannel: LKRTCDataChannel?
    private var inputChannel: LKRTCDataChannel?
    private var gatheringContinuation: CheckedContinuation<String, Error>?
    private var gatheringTimeoutTask: Task<Void, Never>?

    init(
        factory: LKRTCPeerConnectionFactory = CloudRTCRuntime.peerConnectionFactory,
        video: LunaVideoOutput
    ) throws {
        self.video = video

        let config = LKRTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.rtcpMuxPolicy = .require
        config.bundlePolicy = .maxBundle
        config.continualGatheringPolicy = .gatherOnce
        config.iceServers = [
            LKRTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"]),
        ]

        let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(
            with: config,
            constraints: constraints,
            delegate: nil
        ) else {
            throw LunaServiceError.sessionFailed("Unable to create WebRTC peer connection.")
        }
        peer = connection
        super.init()
        peer.delegate = self

        // Receive-only audio and video transceivers for Luna game stream
        let audioInit = LKRTCRtpTransceiverInit()
        audioInit.direction = .recvOnly
        _ = peer.addTransceiver(of: .audio, init: audioInit)

        let videoInit = LKRTCRtpTransceiverInit()
        videoInit.direction = .recvOnly
        _ = peer.addTransceiver(of: .video, init: videoInit)

        // Create Luna's two required DataChannels before generating the offer
        let inputConfig = LKRTCDataChannelConfiguration()
        inputConfig.isOrdered = false
        inputConfig.maxRetransmits = 0
        if let dc = peer.dataChannel(forLabel: "inputChannel", configuration: inputConfig) {
            dc.delegate = self
            inputChannel = dc
        }

        let controlConfig = LKRTCDataChannelConfiguration()
        controlConfig.isOrdered = true
        if let dc = peer.dataChannel(forLabel: "clientMessageChannel", configuration: controlConfig) {
            dc.delegate = self
            controlChannel = dc
        }
    }

    func createGatheredOffer(timeoutSeconds: Double = 6.0) async throws -> String {
        let constraints = LKRTCMediaConstraints(
            mandatoryConstraints: [
                "OfferToReceiveAudio": "true",
                "OfferToReceiveVideo": "true",
            ],
            optionalConstraints: nil
        )
        let offer = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<LKRTCSessionDescription, Error>) in
            peer.offer(for: constraints) { sdp, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let sdp {
                    cont.resume(returning: sdp)
                } else {
                    cont.resume(throwing: LunaServiceError.sessionFailed("Empty local SDP offer."))
                }
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            peer.setLocalDescription(offer) { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            }
        }

        if peer.iceGatheringState == .complete, let sdp = peer.localDescription?.sdp {
            return sdp
        }

        return try await withCheckedThrowingContinuation { cont in
            gatheringContinuation = cont
            gatheringTimeoutTask?.cancel()
            gatheringTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled, let self, let pending = gatheringContinuation else { return }
                gatheringContinuation = nil
                gatheringTimeoutTask = nil
                if let sdp = peer.localDescription?.sdp {
                    pending.resume(returning: sdp)
                } else {
                    pending.resume(throwing: LunaServiceError.sessionTimedOut)
                }
            }
        }
    }

    func applyRemoteAnswer(_ sdp: String) async throws {
        let remote = LKRTCSessionDescription(type: .answer, sdp: sdp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            peer.setRemoteDescription(remote) { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            }
        }
    }

    @discardableResult
    func sendControl(_ data: Data) -> Bool {
        guard let controlChannel, controlChannel.readyState == .open else { return false }
        return controlChannel.sendData(LKRTCDataBuffer(data: data, isBinary: true))
    }

    @discardableResult
    func sendInput(_ data: Data) -> Bool {
        guard let inputChannel, inputChannel.readyState == .open else { return false }
        return inputChannel.sendData(LKRTCDataBuffer(data: data, isBinary: true))
    }

    func close() {
        gatheringTimeoutTask?.cancel()
        gatheringTimeoutTask = nil
        if let pending = gatheringContinuation {
            gatheringContinuation = nil
            pending.resume(throwing: CancellationError())
        }
        videoTrack?.remove(video)
        videoTrack = nil
        controlChannel?.delegate = nil
        controlChannel?.close()
        controlChannel = nil
        inputChannel?.delegate = nil
        inputChannel?.close()
        inputChannel = nil
        peer.delegate = nil
        peer.close()
    }
}

extension LunaWebRTCTransport: LKRTCPeerConnectionDelegate {
    nonisolated func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCSignalingState) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didAdd _: LKRTCMediaStream) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didRemove _: LKRTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_: LKRTCPeerConnection) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCIceConnectionState) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didGenerate _: LKRTCIceCandidate) {}
    nonisolated func peerConnection(_: LKRTCPeerConnection, didRemove _: [LKRTCIceCandidate]) {}

    nonisolated func peerConnection(
        _ peerConnection: LKRTCPeerConnection,
        didChange newState: LKRTCIceGatheringState
    ) {
        guard newState == .complete else { return }
        let gatheredSDP = peerConnection.localDescription?.sdp
        Task { @MainActor [weak self] in
            guard let self, let pending = gatheringContinuation else { return }
            gatheringContinuation = nil
            gatheringTimeoutTask?.cancel()
            gatheringTimeoutTask = nil
            if let gatheredSDP {
                pending.resume(returning: gatheredSDP)
            } else {
                pending.resume(throwing: LunaServiceError.sessionFailed("Missing gathered SDP."))
            }
        }
    }

    nonisolated func peerConnection(
        _: LKRTCPeerConnection,
        didChange newState: LKRTCPeerConnectionState
    ) {
        Task { @MainActor [weak self] in
            self?.onConnectionStateChanged?(newState)
        }
    }

    nonisolated func peerConnection(
        _: LKRTCPeerConnection,
        didAdd rtpReceiver: LKRTCRtpReceiver,
        streams _: [LKRTCMediaStream]
    ) {
        guard let track = rtpReceiver.track as? LKRTCVideoTrack else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            videoTrack?.remove(video)
            videoTrack = track
            track.add(video)
            lunaTransportLog.info("Attached Luna native WebRTC video track")
        }
    }

    nonisolated func peerConnection(_: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {
        let label = dataChannel.label
        Task { @MainActor [weak self] in
            guard let self else { return }
            dataChannel.delegate = self
            if label == "clientMessageChannel" {
                controlChannel = dataChannel
            } else if label == "inputChannel" {
                inputChannel = dataChannel
            }
        }
    }
}

extension LunaWebRTCTransport: LKRTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: LKRTCDataChannel) {
        let label = dataChannel.label
        let state = dataChannel.readyState
        Task { @MainActor [weak self] in
            guard let self, state == .open else { return }
            if label == "clientMessageChannel" {
                onControlChannelOpen?()
            } else if label == "inputChannel" {
                onInputChannelOpen?()
            }
        }
    }

    nonisolated func dataChannel(
        _ dataChannel: LKRTCDataChannel,
        didReceiveMessageWith buffer: LKRTCDataBuffer
    ) {
        let data = buffer.data
        let label = dataChannel.label
        guard !data.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if label == "clientMessageChannel" {
                onControlMessage?(data)
            } else if label == "inputChannel" {
                onInputMessage?(data)
            }
        }
    }
}
