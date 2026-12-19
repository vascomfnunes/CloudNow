import CoreVideo
import Foundation
@preconcurrency import LiveKitWebRTC

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) {
        description = message
    }
}

/// The remote peer receives in-band channels. Only the labels of validated
/// synthetic messages cross from WebRTC's callback queue to the main actor.
final class Receiver: NSObject, LKRTCPeerConnectionDelegate, LKRTCDataChannelDelegate {
    private var channels: [LKRTCDataChannel] = []
    private let lock = NSLock()
    private var received: Set<String> = []

    func confirmed(_ label: String) -> Bool {
        lock.withLock { received.contains(label) }
    }

    func peerConnection(_: LKRTCPeerConnection, didOpen channel: LKRTCDataChannel) {
        channels.append(channel)
        channel.delegate = self
    }

    func dataChannel(_ channel: LKRTCDataChannel, didReceiveMessageWith buffer: LKRTCDataBuffer) {
        let name = channel.label
        guard buffer.isBinary, buffer.data == Data(name.utf8),
              (name == "fast" && !channel.isOrdered && channel.maxRetransmits == 0)
              || (name == "reliable" && channel.isOrdered) else { return }
        _ = lock.withLock { received.insert(name) }
    }

    func dataChannelDidChangeState(_: LKRTCDataChannel) {}
    func peerConnectionShouldNegotiate(_: LKRTCPeerConnection) {}
    func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCSignalingState) {}
    func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCIceConnectionState) {}
    func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCIceGatheringState) {}
    func peerConnection(_: LKRTCPeerConnection, didGenerate _: LKRTCIceCandidate) {}
    func peerConnection(_: LKRTCPeerConnection, didRemove _: [LKRTCIceCandidate]) {}
    func peerConnection(_: LKRTCPeerConnection, didAdd _: LKRTCMediaStream) {}
    func peerConnection(_: LKRTCPeerConnection, didRemove _: LKRTCMediaStream) {}
}

@MainActor
func waitFor(_ stage: String, until condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw Failure("Timeout during \(stage)") }
        try await Task.sleep(for: .milliseconds(25))
    }
}

@MainActor
func exchange(_ description: LKRTCSessionDescription, from source: LKRTCPeerConnection,
              to destination: LKRTCPeerConnection) async throws
{
    try await source.setLocalDescription(description)
    try await waitFor("ICE gathering") { source.iceGatheringState == .complete }
    guard let gathered = source.localDescription else { throw Failure("Missing local SDP") }
    try await destination.setRemoteDescription(gathered)
}

@MainActor
func run() async throws {
    let factory = LKRTCPeerConnectionFactory(encoderFactory: LKRTCDefaultVideoEncoderFactory(),
                                             decoderFactory: LKRTCDefaultVideoDecoderFactory())
    let config = LKRTCConfiguration()
    config.sdpSemantics = .unifiedPlan
    config.iceServers = []
    let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    let receiver = Receiver()
    guard let client = factory.peerConnection(with: config, constraints: constraints, delegate: nil),
          let server = factory.peerConnection(with: config, constraints: constraints, delegate: receiver)
    else { throw Failure("Peer creation failed") }
    defer { client.close(); server.close() }

    for (media, kind, codec) in [(LKRTCRtpMediaType.audio, kLKRTCMediaStreamTrackKindAudio, "opus"),
                                 (.video, kLKRTCMediaStreamTrackKindVideo, "h264")]
    {
        let options = LKRTCRtpTransceiverInit()
        options.direction = .recvOnly
        let codecs = factory.rtpReceiverCapabilities(forKind: kind).codecs.filter {
            $0.name.lowercased() == codec && (codec == "opus" || $0.parameters["packetization-mode"] == "1")
        }
        guard !codecs.isEmpty, let transceiver = client.addTransceiver(of: media, init: options)
        else { throw Failure("Missing \(codec) support") }
        try transceiver.setCodecPreferences(codecs, error: ())
    }

    let channels = try ["fast", "reliable"].map { name in
        let options = LKRTCDataChannelConfiguration()
        options.isOrdered = name == "reliable"
        if !options.isOrdered {
            options.maxRetransmits = 0
        }
        guard let channel = client.dataChannel(forLabel: name, configuration: options)
        else { throw Failure("Cannot create \(name)") }
        return channel
    }
    let source = factory.videoSource()
    let track = factory.videoTrack(with: source, trackId: "synthetic")
    guard server.add(track, streamIds: ["loopback"]) != nil else { throw Failure("Video track failed") }
    let offer = try await client.offer(for: constraints)
    try await exchange(offer, from: client, to: server)
    let answer = try await server.answer(for: constraints)
    let sdp = answer.sdp.lowercased()
    guard sdp.contains("opus/48000/2"), sdp.contains("h264/90000"),
          sdp.contains("packetization-mode=1"), sdp.contains("webrtc-datachannel")
    else { throw Failure("Unexpected answer codecs or SCTP transport") }
    print("SDP includes H.264 mode 1, Opus 48 kHz and SCTP")
    try await exchange(answer, from: server, to: client)
    try await waitFor("channel opening") { channels.allSatisfy { $0.readyState == .open } }
    for channel in channels {
        let label = channel.label
        guard channel.sendData(LKRTCDataBuffer(data: Data(label.utf8), isBinary: true))
        else { throw Failure("Send failed on \(label)") }
        try await waitFor(label) { receiver.confirmed(label) }
        print("Received binary test message on \(label)")
    }
    guard server.setBweMinBitrateBps(nil, currentBitrateBps: 15_000_000, maxBitrateBps: nil)
    else { throw Failure("Cannot set starting bitrate") }
    let capturer = LKRTCVideoCapturer(delegate: source)
    var pixels: CVPixelBuffer?
    let status = CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                     [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
    guard status == kCVReturnSuccess, let pixels,
          CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess
    else { throw Failure("Cannot allocate test frame") }
    for plane in 0 ..< 2 {
        let count = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane) * CVPixelBufferGetHeightOfPlane(pixels, plane)
        memset(CVPixelBufferGetBaseAddressOfPlane(pixels, plane), 128, count)
    }
    CVPixelBufferUnlockBaseAddress(pixels, [])
    let buffer = LKRTCCVPixelBuffer(pixelBuffer: pixels)
    for index in 1 ... 120 {
        let frame = LKRTCVideoFrame(buffer: buffer, rotation: ._0,
                                    timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
        source.capturer(capturer, didCapture: frame)
        try await Task.sleep(for: .microseconds(16667))
        guard index.isMultiple(of: 15) else { continue }
        let report = await client.statistics()
        for stat in report.statistics.values where stat.type == "inbound-rtp" {
            if let decoded = stat.values["framesDecoded"] as? NSNumber, decoded.intValue >= 30,
               (stat.values["frameWidth"] as? NSNumber)?.intValue == 1920,
               (stat.values["frameHeight"] as? NSNumber)?.intValue == 1080
            {
                print("Decoded \(decoded) synthetic 1920x1080 frames")
                return
            }
        }
    }
    throw Failure("No confirmed 1080p decode")
}
