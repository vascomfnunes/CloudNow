import Foundation
import GameController
@preconcurrency import LiveKitWebRTC

struct Failure: Error {
    let reason: String
    init(_ reason: String) {
        self.reason = reason
    }
}


@MainActor
final class PageBridge {
    private static let factory = LKRTCPeerConnectionFactory(encoderFactory: LKRTCDefaultVideoEncoderFactory(),
                                                            decoderFactory: LKRTCDefaultVideoDecoderFactory())
    private weak var page: WebSurface?
    private let local: Bool
    private let video: VideoOutput
    private var document: String?
    private var input: Task<Void, Never>?
    private var peers: [Int: NativePeer] = [:]
    private var streaming = false
    private var sendCount = 0
    var onStreamingChanged: ((Bool) -> Void)?

    init(_ page: WebSurface, local: Bool, video: VideoOutput) {
        self.page = page
        self.local = local
        self.video = video
        page.onRequest = { [weak self] json in self?.receive(json) }
    }

    func reset() {
        input?.cancel()
        input = nil
        document = nil
        peers.values.forEach { $0.close() }
        peers.removeAll()
        setStreaming(false)
        flush()
    }

    private func setStreaming(_ active: Bool) {
        guard !local, streaming != active else { return }
        streaming = active
        onStreamingChanged?(active)
    }

    private func startInput(_ doc: String) {
        input = Task { [weak self] in
            var previous: Gamepad?
            var wasConnected = false
            var updates = 0
            while !Task.isCancelled, self?.document == doc {
                let pad = Gamepad.current()
                let isConnected = pad != nil
                if isConnected != wasConnected {
                    NSLog("LunaProbe gamepad connected=%d id=%@ cat=%@ total=%d",
                          isConnected ? 1 : 0, pad?.id ?? "none", pad?.category ?? "none", GCController.controllers().count)
                    wasConnected = isConnected
                }
                if pad != previous {
                    var packet: ObjectMap = ["event": "gamepad", "connected": isConnected]
                    if let pad {
                        packet["id"] = pad.id
                        packet["axes"] = pad.axes
                        packet["buttons"] = pad.buttons
                        packet["pressed"] = pad.pressed
                    }
                    self?.reply(packet, peer: 0, doc: doc)
                    previous = pad
                    updates += 1
                    if updates == 1 || updates % 100 == 0 {
                        let pressedCount = pad?.pressed.filter { $0 }.count ?? 0
                        NSLog("LunaProbe gamepad updates=%d pressed=%d", updates, pressedCount)
                    }
                }
                try? await Task.sleep(for: .milliseconds(isConnected ? 8 : 250))
            }
        }
    }

    private func flush() {
        video.layer.sampleBufferRenderer.flush(removingDisplayedImage: true)
    }

    private func receive(_ json: String) {
        guard let request = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? ObjectMap,
              let doc = request["doc"] as? String, doc.count == 32,
              let op = request["op"] as? String, let id = request["peer"] as? Int,
              let seq = request["seq"] as? Int else { return }
        if op == "ready", document == nil {
            document = doc
            if !local {
                startInput(doc)
            }
            return
        }
        guard doc == document else { return }
        if op == "leave" {
            reset(); return
        }
        if !local, ["offer-ok", "offer-failed"].contains(op), ProcessInfo.processInfo.arguments.contains("--check-offer") {
            page?.onEvent?(op)
            return
        }
        if local, ["passed", "failed-test", "connected"].contains(op) {
            page?.onEvent?(op); return
        }
        let args = request["args"] as? ObjectMap ?? [:]
        Task { [self] in
            guard document == doc else { return }
            var result: ObjectMap = ["seq": seq]
            do {
                if op == "create" {
                    guard peers.count < 4, peers[id] == nil else { throw Failure("peer limit") }
                    peers[id] = try NativePeer(factory: Self.factory, options: args, video: video) { [weak self] event in
                        guard let self, document == doc, peers[id] != nil else { return }
                        if !local, let kind = event["event"] as? String, kind != "message", kind != "gamepad", kind != "candidate" {
                            if kind == "state" {
                                let conn = event["connectionState"] as? String ?? "-"
                                let ice = event["iceConnectionState"] as? String ?? "-"
                                let gather = event["iceGatheringState"] as? String ?? "-"
                                NSLog("LunaProbe rtc peer=%d state conn=%@ ice=%@ gather=%@", id, conn, ice, gather)
                                if conn == "connected" || ice == "connected" || ice == "completed" {
                                    setStreaming(true)
                                } else if conn == "closed" || conn == "failed" || conn == "disconnected" {
                                    setStreaming(false)
                                }
                            } else if kind == "channel" {
                                let ch = event["channel"] as? Int ?? -1
                                let st = event["state"] as? String ?? "-"
                                NSLog("LunaProbe rtc peer=%d channel=%d state=%@", id, ch, st)
                            } else {
                                NSLog("LunaProbe rtc peer=%d event=%@", id, kind)
                            }
                        }
                        reply(event, peer: id, doc: doc)
                    }
                } else if op == "close" {
                    peers.removeValue(forKey: id)?.close()
                    if peers.isEmpty, !local {
                        setStreaming(false)
                        flush()
                    }
                } else if op == "channelClose", peers[id] == nil {
                    // Ignore late channelClose after pc.close().
                } else {
                    guard let peer = peers[id] else { throw Failure("unknown peer") }
                    result["value"] = try await peer.perform(op, args, local: local)
                }
            } catch {
                result["error"] = true
                NSLog("LunaProbe %@ operation failed peer=%d op=%@", local ? "local" : "rtc", id, op)
            }
            if !local, op == "send", result["error"] == nil {
                sendCount += 1
                if sendCount == 1 || sendCount % 250 == 0 {
                    NSLog("LunaProbe rtc sends=%d", sendCount)
                }
            }
            if !local, op != "send", op != "stats", op != "candidate", result["error"] == nil {
                NSLog("LunaProbe rtc op ok peer=%d op=%@", id, op)
            }
            if document == doc {
                reply(result, peer: id, doc: doc)
            }
        }
    }

    private func reply(_ data: ObjectMap, peer: Int, doc: String) {
        var packet = data
        packet["doc"] = doc
        packet["peer"] = peer
        guard let bytes = try? JSONSerialization.data(withJSONObject: packet) else { return }
        page?.deliver(String(decoding: bytes, as: UTF8.self))
    }
}
