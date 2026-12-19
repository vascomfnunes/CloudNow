import Foundation

/// Immutable device identity used by Amazon's Code-Based Linking (CBL) TV auth flow.
nonisolated struct LunaDeviceFingerprint: Codable, Equatable, Sendable {
    let deviceModel: String
    let osVersion: String
    let deviceType: String
    let deviceSerial: String
    let appName: String
    let appVersion: String

    static func makeDefault(deviceSerial: String = generateSerial()) -> LunaDeviceFingerprint {
        LunaDeviceFingerprint(
            deviceModel: "Generic TV",
            osVersion: "999",
            deviceType: "A1MPSLFC7L5AFK",
            deviceSerial: deviceSerial,
            appName: "Amazon Luna",
            appVersion: "999"
        )
    }

    static func generateSerial() -> String {
        "0000" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    var registrationData: [String: String] {
        let suffix = String(deviceSerial.suffix(6)).uppercased()
        return [
            "domain": "Device",
            "device_name": "CloudNow Apple TV \(suffix)",
            "device_model": deviceModel,
            "os_version": osVersion,
            "device_type": deviceType,
            "device_serial": deviceSerial,
            "app_name": appName,
            "app_version": appVersion,
        ]
    }
}

nonisolated struct LunaCBLCodePair: Equatable, Sendable {
    let publicCode: String
    let privateCode: String
    let expiresInSeconds: Int
    let pollingIntervalSeconds: Int
    let verificationURL: String

    var verificationURLComplete: String {
        verificationURL
    }
}

nonisolated struct LunaSupportedRegion: Codable, Equatable, Sendable {
    let region: String
    let endpoint: String
    let endpointURL: String
}

nonisolated struct LunaPageContext: Codable, Equatable, Sendable {
    let pageId: String
    let pageType: String
    let productStage: String?
    let encryptPageId: Bool?

    init(
        pageId: String,
        pageType: String,
        productStage: String? = "Release",
        encryptPageId: Bool? = false
    ) {
        self.pageId = pageId
        self.pageType = pageType
        self.productStage = productStage
        self.encryptPageId = encryptPageId
    }

    func encodedServiceToken() throws -> String {
        var payload: [String: Any] = [
            "pageId": pageId,
            "pageType": pageType,
        ]
        if let encryptPageId {
            payload["encryptPageId"] = encryptPageId
        }
        if let productStage {
            payload["productStage"] = productStage
        }
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return data.base64EncodedString()
    }
}

nonisolated struct LunaAppConfig: Equatable, Sendable {
    let clientProxyURL: URL
    let marketplaceId: String
    let countryOfResidence: String
    let defaultLocale: String
    let tdi: String
    let profilePageContext: LunaPageContext
    let initialPageContext: LunaPageContext
    let supportedRegions: [LunaSupportedRegion]
}

nonisolated struct LunaProfileOption: Equatable, Sendable {
    let profileId: String
    let displayName: String
}

nonisolated struct LunaTokenSession: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var deviceSerial: String
    var profileToken: String
    var profileId: String
    var profileName: String
    var clientProxyURLString: String
    var marketplaceId: String
    var countryOfResidence: String
    var locale: String
    var tdi: String
    var supportedRegions: [LunaSupportedRegion]

    var clientProxyURL: URL? {
        URL(string: clientProxyURLString)
    }

    var isAccessTokenExpired: Bool {
        Date().addingTimeInterval(120) >= expiresAt
    }

    func proxyHeaders(sessionID: String = UUID().uuidString) -> [String: String] {
        var headers: [String: String] = [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "x-amz-access-token": accessToken,
            "x-amz-client-version": "-",
            "x-amz-country-of-residence": countryOfResidence,
            "x-amz-device-serial-number": deviceSerial,
            "x-amz-device-type": "browser",
            "x-amz-locale": locale,
            "x-amz-marketplace-id": marketplaceId,
            "x-amz-platform": "web",
            "x-amz-react-version": "1.0.38100.0",
            "x-amz-session-id": sessionID,
            "x-amz-tdi": tdi,
            "x-amz-timezone": TimeZone.current.identifier,
            "x-amzn-requestid": UUID().uuidString,
        ]
        if !profileToken.isEmpty {
            headers["x-amz-profile-token"] = profileToken
        }
        return headers
    }
}

nonisolated enum LunaMarketplace {
    static func resolve(
        regionCode: String? = Locale.current.region?.identifier
    ) -> (country: String, locale: String, marketplaceId: String) {
        let code = (regionCode ?? "US").uppercased()
        switch code {
        case "GB", "UK":
            return ("GB", "en_GB", "A1F83G8C2ARO7P")
        case "IE":
            return ("IE", "en_GB", "A1F83G8C2ARO7P")
        case "DE":
            return ("DE", "de_DE", "A1PA6795UKMFR9")
        case "AT":
            return ("AT", "de_DE", "A1PA6795UKMFR9")
        case "FR":
            return ("FR", "fr_FR", "A13V1IB3VIYZZH")
        case "ES":
            return ("ES", "es_ES", "A1RKKUPIHCS9HS")
        case "IT":
            return ("IT", "it_IT", "APJ6JRA9NG5V4")
        case "CA":
            return ("CA", "en_CA", "A2EUQ1WTGCTBG2")
        case "NL":
            return ("NL", "nl_NL", "A1805IZSGTT6HS")
        case "PL":
            return ("PL", "pl_PL", "A1C3SOZRARQ6R3")
        case "SE":
            return ("SE", "sv_SE", "A2NODRKZP88ZB9")
        case "BE":
            return ("BE", "fr_BE", "AMEN7PMS3EDWL")
        default:
            return ("US", "en_US", "ATVPDKIKX0DER")
        }
    }
}

nonisolated enum LunaClientEndpoints {
    static let amazonAuthBaseURL = URL(string: "https://api.amazon.com")!
    static let globalProxyBaseURL = URL(string: "https://proxy-prod.tempo.digital.a2z.com")!
    static let verificationURL = "https://www.amazon.com/code"
    static let defaultBrowserMetadata: [String: Any] = [
        "browserClientRole": "browser",
        "browserType": "Chrome",
        "browserVersion": "159.0.0.0",
        "deviceModel": "Apple TV",
        "deviceType": "tvOS",
        "osName": "Mac OS",
        "osVersion": "27.3.0",
    ]

    static func validateProxyURL(_ urlString: String) -> URL? {
        guard let url = URL(string: urlString),
              url.scheme == "https",
              let host = url.host?.lowercased(),
              host == "proxy-prod.tempo.digital.a2z.com"
              || host.hasSuffix(".tempo.digital.a2z.com")
        else {
            return nil
        }
        return url
    }

    static func validatePingURL(_ urlString: String) -> URL? {
        guard let url = URL(string: urlString),
              url.scheme == "https",
              let host = url.host?.lowercased(),
              host.hasSuffix(".tempo.digital.a2z.com")
        else {
            return nil
        }
        return url
    }
}

nonisolated enum LunaServiceError: LocalizedError, CustomDebugStringConvertible, Equatable, Sendable {
    case invalidEndpoint(String)
    case httpStatus(Int, String)
    case invalidResponse(String)
    case signInExpired
    case signInCancelled
    case notAuthenticated
    case missingPlayToken
    case sessionFailed(String)
    case sessionTimedOut

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            "Couldn't connect to Amazon Luna. Please try again."
        case let .httpStatus(code, _):
            switch code {
            case 401, 403:
                "Your Amazon Luna session expired. Please sign in again."
            case 429:
                "Amazon Luna is busy right now. Please try again in a moment."
            case 500 ... 599:
                "Amazon Luna is temporarily unavailable. Please try again."
            default:
                "Couldn't reach Amazon Luna. Please try again."
            }
        case .invalidResponse:
            "Something went wrong communicating with Amazon Luna. Please try again."
        case .signInExpired:
            "The sign-in code expired. Please try again."
        case .signInCancelled:
            "Sign-in cancelled."
        case .notAuthenticated:
            "Sign in to Amazon Luna to continue."
        case .missingPlayToken:
            "This game isn't currently playable on your account."
        case .sessionFailed:
            "Couldn't start the game session. Please try again."
        case .sessionTimedOut:
            "Timed out waiting for a game server. Please try again."
        }
    }

    var debugDescription: String {
        switch self {
        case let .invalidEndpoint(detail):
            "invalidEndpoint(\(detail))"
        case let .httpStatus(code, context):
            "httpStatus(\(code), \(context))"
        case let .invalidResponse(context):
            "invalidResponse(\(context))"
        case .signInExpired:
            "signInExpired"
        case .signInCancelled:
            "signInCancelled"
        case .notAuthenticated:
            "notAuthenticated"
        case .missingPlayToken:
            "missingPlayToken"
        case let .sessionFailed(reason):
            "sessionFailed(\(reason))"
        case .sessionTimedOut:
            "sessionTimedOut"
        }
    }
}
