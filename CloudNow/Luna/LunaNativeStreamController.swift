import AVFoundation
import Foundation
import GameController
@preconcurrency import LiveKitWebRTC
import Observation
import os

private nonisolated let lunaStreamLog = Logger(
    subsystem: "com.owenselles.CloudNow2",
    category: "LunaStream"
)

@MainActor
@Observable
final class LunaNativeStreamController {
    enum State: Equatable {
        case idle
        case connecting(String)
        case streaming
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var activeRegion: String?
    private(set) var rttMs: Int?
    private(set) var menuPressCount = 0

    let video = LunaVideoOutput()

    /// 1.8s at the 8ms (125 Hz) input polling interval, matching GFN and Xbox overlay holds.
    private static let overlayLongPressTicks = 225

    private let sessionAPI: LunaSessionAPI
    private let audioSessionCoordinator = CloudAudioSessionCoordinator()
    private var transport: LunaWebRTCTransport?
    private var launchTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var inputTask: Task<Void, Never>?
    private var rumbleTimeoutTask: Task<Void, Never>?
    private var hapticsController: GCController?
    private var controllerHaptics: ControllerHaptics?
    private var packetNumber: UInt32 = 0
    private var isInputPaused = false

    init(sessionAPI: LunaSessionAPI = LunaSessionAPI()) {
        self.sessionAPI = sessionAPI
        video.setFirstFrameHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, case .connecting = state else { return }
                lunaStreamLog.info("Luna native stream first frame rendered")
                state = .streaming
            }
        }
    }

    func start(
        detail: LunaGameDetail,
        session: LunaTokenSession
    ) {
        stop()
        guard let playToken = detail.playToken, !playToken.isEmpty else {
            state = .failed(LunaServiceError.missingPlayToken.localizedDescription)
            return
        }
        state = .connecting("Finding the best server…")
        audioSessionCoordinator.configurePlayback()

        launchTask = Task { [weak self] in
            guard let self else { return }
            await performLaunch(detail: detail, playToken: playToken, session: session)
        }
    }

    func setInputPaused(_ paused: Bool) {
        isInputPaused = paused
        if paused {
            rumbleTimeoutTask?.cancel()
            rumbleTimeoutTask = nil
            controllerHaptics?.stop()
        }
    }

    func stop() {
        launchTask?.cancel()
        launchTask = nil
        pingTask?.cancel()
        pingTask = nil
        inputTask?.cancel()
        inputTask = nil
        rumbleTimeoutTask?.cancel()
        rumbleTimeoutTask = nil
        controllerHaptics?.cleanup()
        controllerHaptics = nil
        hapticsController = nil
        transport?.close()
        transport = nil
        video.resetFrameTracking()
        video.layer.sampleBufferRenderer.flush(removingDisplayedImage: true)
        activeRegion = nil
        rttMs = nil
        packetNumber = 0
        isInputPaused = false
        menuPressCount = 0
        state = .idle
    }

    // MARK: - Private

    private func performLaunch(
        detail: LunaGameDetail,
        playToken: String,
        session: LunaTokenSession
    ) async {
        do {
            let latencies = await sessionAPI.measureRegionLatencies(regions: session.supportedRegions)
            guard !Task.isCancelled else { return }

            state = .connecting("Preparing connection…")
            let rtc = try LunaWebRTCTransport(video: video)
            wireTransport(rtc)
            transport = rtc

            let offerSDP = try await rtc.createGatheredOffer()
            guard !Task.isCancelled else { return }

            state = .connecting("Starting your game…")
            let created = try await sessionAPI.createGameSessionJob(
                session: session,
                gameId: detail.gameId,
                playToken: playToken,
                offerSDP: offerSDP,
                regionLatencies: latencies
            )
            guard !Task.isCancelled else { return }

            var delayMs = created.startPollingAfterMs
            let deadline = Date().addingTimeInterval(180)
            var finalJob: LunaGameSessionJob?

            while !Task.isCancelled, Date() < deadline {
                try await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }

                let job = try await sessionAPI.getGameSessionJob(session: session, jobId: created.jobId)
                if job.isSucceeded {
                    finalJob = job
                    break
                }
                if job.isTerminalFailure {
                    throw LunaServiceError.sessionFailed(job.status)
                }
                state = .connecting(Self.friendlyStatusMessage(for: job.status))
                delayMs = job.retryAfterMs
            }

            guard let completed = finalJob, let answerSDP = completed.answerSDP else {
                throw LunaServiceError.sessionTimedOut
            }

            activeRegion = completed.region
            state = .connecting("Connecting…")
            try await rtc.applyRemoteAnswer(answerSDP)
        } catch is CancellationError {
            return
        } catch {
            let detail = (error as? LunaServiceError)?.debugDescription ?? error.localizedDescription
            lunaStreamLog.error("Luna native launch failed: \(detail, privacy: .public)")
            transport?.close()
            transport = nil
            state = .failed(error.localizedDescription)
        }
    }

    private static func friendlyStatusMessage(for rawStatus: String) -> String {
        let upper = rawStatus.uppercased()
        if upper.contains("QUEUE") {
            return "Waiting in queue…"
        }
        if upper.contains("LAUNCH") || upper.contains("START") || upper.contains("PROVISION") || upper.contains("ALLOC") {
            return "Starting your game…"
        }
        return "Getting your game ready…"
    }

    private func wireTransport(_ rtc: LunaWebRTCTransport) {
        rtc.onConnectionStateChanged = { [weak self] newState in
            guard let self else { return }
            switch newState {
            case .failed:
                if case .streaming = state {
                    state = .failed("Your game session disconnected.")
                } else if case .connecting = state {
                    state = .failed("Couldn't connect to the game. Please try again.")
                }
            case .disconnected, .closed:
                if case .streaming = state {
                    state = .failed("Your game session disconnected.")
                }
            default:
                break
            }
        }

        rtc.onControlChannelOpen = { [weak self, weak rtc] in
            guard let self, let rtc else { return }
            _ = rtc.sendControl(LunaControlChannelCodec.encodeFeatureFlags())
            _ = rtc.sendControl(LunaControlChannelCodec.encodeDisplayConfig())
            _ = rtc.sendControl(LunaControlChannelCodec.encodeClientMetadata())
            startPingLoop(rtc: rtc)
        }

        rtc.onControlMessage = { [weak self] data in
            guard let self else { return }
            if let echoedMs = LunaControlChannelCodec.decodePongClientTimestampMs(from: data) {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                rttMs = max(1, Int(nowMs - echoedMs))
            }
        }

        rtc.onInputChannelOpen = { [weak self, weak rtc] in
            guard let self, let rtc else { return }
            startInputLoop(rtc: rtc)
        }

        rtc.onInputMessage = { [weak self] data in
            guard let self,
                  let feedback = LunaInputCodec.decodeRumbleFeedback(from: data)
            else { return }
            applyRumble(feedback)
        }
    }

    private func applyRumble(_ feedback: LunaInputCodec.RumbleFeedback) {
        rumbleTimeoutTask?.cancel()
        rumbleTimeoutTask = nil

        if feedback.leftMotor == 0, feedback.rightMotor == 0 {
            controllerHaptics?.stop()
            return
        }

        guard let haptics = activeHaptics() else { return }
        let strong = UInt16(min(feedback.leftMotor, 255) * 257)
        let weak = UInt16(min(feedback.rightMotor, 255) * 257)
        haptics.setMotors(strong: strong, weak: weak)

        // Match Luna's 1 s playEffect duration so rumble never gets stuck if an unordered stop frame drops.
        rumbleTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.controllerHaptics?.stop()
        }
    }

    private func activeHaptics() -> ControllerHaptics? {
        let controller = (GCController.current?.extendedGamepad != nil ? GCController.current : nil)
            ?? GCController.controllers().first(where: { $0.extendedGamepad != nil })
        guard let controller else {
            controllerHaptics?.cleanup()
            controllerHaptics = nil
            hapticsController = nil
            return nil
        }
        if controller === hapticsController {
            return controllerHaptics
        }
        controllerHaptics?.cleanup()
        hapticsController = controller
        controllerHaptics = ControllerHaptics(controller: controller)
        return controllerHaptics
    }

    private func startPingLoop(rtc: LunaWebRTCTransport) {
        pingTask?.cancel()
        pingTask = Task { [weak self, weak rtc] in
            while !Task.isCancelled, let self, let rtc {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                _ = rtc.sendControl(LunaControlChannelCodec.encodePing(timestampMs: nowMs))
                try? await Task.sleep(for: .seconds(1))
                _ = self
            }
        }
    }

    private func startInputLoop(rtc: LunaWebRTCTransport) {
        inputTask?.cancel()
        inputTask = Task { [weak self, weak rtc] in
            var wasConnected = false
            var lastSnapshot: LunaInputCodec.GamepadSnapshot?
            var ticksSinceLastSend = 0
            var menuHoldTicks = 0
            var menuHoldTriggered = false

            while !Task.isCancelled, let self, let rtc {
                let pad = LunaGamepad.current()
                let isConnected = pad != nil

                if isConnected != wasConnected {
                    _ = rtc.sendInput(
                        LunaInputCodec.encodeGamepadConnection(deviceId: 0, connected: isConnected)
                    )
                    wasConnected = isConnected
                    lastSnapshot = nil
                    menuHoldTicks = 0
                    menuHoldTriggered = false
                }

                if isInputPaused {
                    menuHoldTicks = 0
                    menuHoldTriggered = false
                    if wasConnected {
                        let neutral = LunaInputCodec.GamepadSnapshot.neutral(deviceId: 0)
                        if lastSnapshot != neutral {
                            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                            packetNumber &+= 1
                            _ = rtc.sendInput(
                                LunaInputCodec.encodeGamepadEvent(
                                    neutral,
                                    packetNumber: packetNumber,
                                    timestampMs: nowMs
                                )
                            )
                            lastSnapshot = neutral
                            ticksSinceLastSend = 0
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(isConnected ? 16 : 200))
                    continue
                }

                if let pad {
                    let menuPressed = pad.pressed.count > 9 && pad.pressed[9]
                    if menuPressed {
                        menuHoldTicks += 1
                        if !menuHoldTriggered, menuHoldTicks >= Self.overlayLongPressTicks {
                            menuHoldTriggered = true
                            menuPressCount &+= 1
                        }
                    } else {
                        menuHoldTicks = 0
                        menuHoldTriggered = false
                    }

                    let snapshot = LunaInputCodec.GamepadSnapshot.from(pad, deviceId: 0)
                    ticksSinceLastSend += 1
                    if snapshot != lastSnapshot || ticksSinceLastSend >= 120 {
                        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                        packetNumber &+= 1
                        _ = rtc.sendInput(
                            LunaInputCodec.encodeGamepadEvent(
                                snapshot,
                                packetNumber: packetNumber,
                                timestampMs: nowMs
                            )
                        )
                        lastSnapshot = snapshot
                        ticksSinceLastSend = 0
                    }
                }
                try? await Task.sleep(for: .milliseconds(isConnected ? 8 : 200))
            }
        }
    }
}
