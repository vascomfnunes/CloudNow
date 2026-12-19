import Foundation

/// Declares the capabilities provided by CloudNow's native Swift Amazon Luna provider.
nonisolated struct LunaCapabilityAdapter: CloudGamingCapabilityProviding {
    let provider = CloudGamingProvider.amazonLuna
    let capabilities: CloudGamingProviderCapabilities

    init() {
        capabilities = CloudGamingProviderCapabilities(
            provider: .amazonLuna,
            availability: .supported(.available),
            account: .supported(
                CloudAccountCapability(
                    maximumAccounts: 1,
                    persistsSignIn: true
                )
            ),
            catalog: .supported(
                CloudCatalogCapability(
                    filters: [],
                    keepsUnavailableTitlesVisible: true,
                    reasonedPlayability: false,
                    supportsExplicitRefresh: true,
                    supportsFavorites: true,
                    supportsRecentlyPlayed: true
                )
            ),
            streamOptions: .supported(
                CloudStreamOptionsCapability(
                    qualityControls: [.automatic],
                    audioControls: [.automatic],
                    hdrControls: [.sdr],
                    supportsServiceConfirmedRegions: true
                )
            ),
            input: .supported(
                CloudInputCapability(
                    devices: [
                        .controller,
                    ],
                    controllerFeatures: [
                        .menu,
                        .view,
                    ],
                    maximumControllerSlots: 1
                )
            ),
            microphone: .supported(
                CloudMicrophoneCapability(
                    defaultsEnabled: false,
                    supportsAutomaticRouteHotSwap: false,
                    supportsVoiceChat: false
                )
            ),
            session: .supported(
                CloudSessionCapability(
                    supportsBackgroundLeave: true,
                    supportsResume: true,
                    reconnectPolicy: nil
                )
            ),
            diagnostics: .supported(
                CloudDiagnosticsCapability(
                    supportsLocalExport: false,
                    supportsNetworkTest: false,
                    supportsStreamHUD: true
                )
            )
        )
    }
}
