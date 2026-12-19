import Foundation
import Observation
import os

private nonisolated let lunaAuthLog = Logger(
    subsystem: "com.owenselles.CloudNow2",
    category: "LunaAuth"
)

@MainActor
@Observable
final class LunaAuthManager {
    enum StartupPhase: Equatable {
        case idle
        case restoring
        case ready
    }

    private(set) var startupPhase: StartupPhase = .idle
    private(set) var session: LunaTokenSession?
    private(set) var activeCodePair: LunaCBLCodePair?
    private(set) var isSigningIn = false
    private(set) var errorMessage: String?

    var isAuthenticated: Bool {
        session != nil
    }

    private let client: LunaAuthClient
    private let credentialStore: any SecureCredentialStore
    private var signInTask: Task<Void, Never>?
    private var refreshTask: Task<LunaTokenSession, Error>?

    init(
        client: LunaAuthClient = LunaAuthClient(),
        credentialStore: any SecureCredentialStore = KeychainCredentialStore(namespace: .amazonLuna)
    ) {
        self.client = client
        self.credentialStore = credentialStore
    }

    func restorePersistedSession() async {
        guard startupPhase == .idle else { return }
        startupPhase = .restoring
        defer { startupPhase = .ready }

        do {
            let data = try credentialStore.load()
            let stored = try JSONDecoder().decode(LunaTokenSession.self, from: data)
            session = stored
            if stored.isAccessTokenExpired {
                _ = try await refreshSessionIfNeeded()
            }
        } catch {
            session = nil
            try? credentialStore.delete()
        }
    }

    func startDeviceCodeSignIn() {
        cancelSignIn()
        errorMessage = nil
        isSigningIn = true

        signInTask = Task { [weak self] in
            guard let self else { return }
            await performDeviceCodeSignIn()
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        activeCodePair = nil
        isSigningIn = false
    }

    func ensureValidSession() async throws -> LunaTokenSession {
        guard let current = session else {
            throw LunaServiceError.notAuthenticated
        }
        if !current.isAccessTokenExpired {
            return current
        }
        return try await refreshSessionIfNeeded()
    }

    func signOut() async {
        cancelSignIn()
        refreshTask?.cancel()
        refreshTask = nil
        let tokenToDeregister = session?.accessToken
        session = nil
        errorMessage = nil
        try? credentialStore.delete()
        if let tokenToDeregister, !tokenToDeregister.isEmpty {
            await client.deregister(accessToken: tokenToDeregister)
        }
    }

    // MARK: - Private

    private func performDeviceCodeSignIn() async {
        defer {
            isSigningIn = false
            activeCodePair = nil
            signInTask = nil
        }

        let device = LunaDeviceFingerprint.makeDefault()
        do {
            let codePair = try await client.requestCodePair(device: device)
            guard !Task.isCancelled else { return }
            activeCodePair = codePair

            let deadline = Date().addingTimeInterval(TimeInterval(codePair.expiresInSeconds))
            let interval = UInt64(max(2, codePair.pollingIntervalSeconds))

            while !Task.isCancelled, Date() < deadline {
                try await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }

                let poll = try await client.pollRegistration(codePair: codePair, device: device)
                if case let .registered(accessToken, refreshToken, expiresInSeconds) = poll {
                    let built = try await completeBootstrap(
                        accessToken: accessToken,
                        refreshToken: refreshToken,
                        expiresInSeconds: expiresInSeconds,
                        deviceSerial: device.deviceSerial
                    )
                    persist(built)
                    session = built
                    lunaAuthLog.info("Amazon Luna native sign-in completed")
                    return
                }
            }

            if !Task.isCancelled {
                errorMessage = LunaServiceError.signInExpired.errorDescription
            }
        } catch is CancellationError {
            return
        } catch {
            let detail = (error as? LunaServiceError)?.debugDescription ?? error.localizedDescription
            lunaAuthLog.error("Amazon Luna sign-in failed: \(detail, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func refreshSessionIfNeeded() async throws -> LunaTokenSession {
        if let inFlight = refreshTask {
            return try await inFlight.value
        }
        guard var current = session else {
            throw LunaServiceError.notAuthenticated
        }
        let task = Task<LunaTokenSession, Error> { [client] in
            let device = LunaDeviceFingerprint.makeDefault(deviceSerial: current.deviceSerial)
            let refreshed = try await client.refreshAccessToken(
                refreshToken: current.refreshToken,
                device: device
            )
            current.accessToken = refreshed.accessToken
            current.expiresAt = Date().addingTimeInterval(TimeInterval(refreshed.expiresInSeconds))

            if let proxyURL = current.clientProxyURL, !current.profileId.isEmpty {
                let config = LunaAppConfig(
                    clientProxyURL: proxyURL,
                    marketplaceId: current.marketplaceId,
                    countryOfResidence: current.countryOfResidence,
                    defaultLocale: current.locale,
                    tdi: current.tdi,
                    profilePageContext: LunaPageContext(pageId: "default", pageType: "player_selection"),
                    initialPageContext: LunaPageContext(pageId: "default", pageType: "multistate_navigation"),
                    supportedRegions: current.supportedRegions
                )
                if let newProfileToken = try? await client.loginProfile(
                    config: config,
                    accessToken: current.accessToken,
                    deviceSerial: current.deviceSerial,
                    profileId: current.profileId
                ) {
                    current.profileToken = newProfileToken
                }
            }
            return current
        }
        refreshTask = task
        defer { refreshTask = nil }

        do {
            let updated = try await task.value
            persist(updated)
            session = updated
            return updated
        } catch {
            let detail = (error as? LunaServiceError)?.debugDescription ?? error.localizedDescription
            lunaAuthLog.error("Amazon Luna token refresh failed: \(detail, privacy: .public)")
            if case let LunaServiceError.httpStatus(code, _) = error, code == 400 || code == 401 {
                session = nil
                try? credentialStore.delete()
            }
            throw error
        }
    }

    private func completeBootstrap(
        accessToken: String,
        refreshToken: String,
        expiresInSeconds: Int,
        deviceSerial: String
    ) async throws -> LunaTokenSession {
        let config = try await client.fetchAppConfig(
            accessToken: accessToken,
            deviceSerial: deviceSerial
        )
        let profiles = await (try? client.fetchProfiles(
            config: config,
            accessToken: accessToken,
            deviceSerial: deviceSerial
        )) ?? []

        var profileToken = ""
        var selectedProfileId = ""
        var selectedProfileName = "Amazon Luna"
        if let first = profiles.first {
            selectedProfileId = first.profileId
            selectedProfileName = first.displayName
            profileToken = try await client.loginProfile(
                config: config,
                accessToken: accessToken,
                deviceSerial: deviceSerial,
                profileId: first.profileId
            )
        }

        return LunaTokenSession(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(expiresInSeconds)),
            deviceSerial: deviceSerial,
            profileToken: profileToken,
            profileId: selectedProfileId,
            profileName: selectedProfileName,
            clientProxyURLString: config.clientProxyURL.absoluteString,
            marketplaceId: config.marketplaceId,
            countryOfResidence: config.countryOfResidence,
            locale: config.defaultLocale,
            tdi: config.tdi,
            supportedRegions: config.supportedRegions
        )
    }

    private func persist(_ session: LunaTokenSession) {
        if let data = try? JSONEncoder().encode(session) {
            try? credentialStore.save(data)
        }
    }
}
