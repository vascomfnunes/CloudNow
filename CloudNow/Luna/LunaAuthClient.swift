import Foundation

nonisolated enum LunaRegistrationPollResult: Equatable, Sendable {
    case pending
    case registered(accessToken: String, refreshToken: String, expiresInSeconds: Int)
}

nonisolated struct LunaAuthClient: Sendable {
    private static let maxResponseBytes = 4 * 1024 * 1024
    private let transport: any HTTPTransport

    init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    func requestCodePair(device: LunaDeviceFingerprint) async throws -> LunaCBLCodePair {
        let url = LunaClientEndpoints.amazonAuthBaseURL.appending(path: "/auth/create/codepair")
        let body: [String: Any] = ["code_data": device.registrationData]
        let (data, http) = try await postJSON(url: url, headers: cblHeaders(), body: body)
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, Self.errorContext("codepair", data: data))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let publicCode = json["public_code"] as? String, !publicCode.isEmpty,
              let privateCode = json["private_code"] as? String, !privateCode.isEmpty
        else {
            throw LunaServiceError.invalidResponse("decoding codepair")
        }
        let expiresIn = Self.parseInt(json["expires_in"]) ?? 600
        let interval = max(2, Self.parseInt(json["polling_interval_in_seconds"]) ?? 5)
        return LunaCBLCodePair(
            publicCode: publicCode,
            privateCode: privateCode,
            expiresInSeconds: expiresIn,
            pollingIntervalSeconds: interval,
            verificationURL: LunaClientEndpoints.verificationURL
        )
    }

    func pollRegistration(
        codePair: LunaCBLCodePair,
        device: LunaDeviceFingerprint
    ) async throws -> LunaRegistrationPollResult {
        let url = LunaClientEndpoints.amazonAuthBaseURL.appending(path: "/auth/register")
        let body: [String: Any] = [
            "auth_data": [
                "code_pair": [
                    "public_code": codePair.publicCode,
                    "private_code": codePair.privateCode,
                ],
            ],
            "registration_data": device.registrationData,
            "requested_token_type": ["bearer"],
        ]
        let (data, http) = try await postJSON(url: url, headers: cblHeaders(), body: body)
        if http.statusCode == 401 {
            return .pending
        }
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, Self.errorContext("register", data: data))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = json["response"] as? [String: Any],
              let success = response["success"] as? [String: Any],
              let tokens = success["tokens"] as? [String: Any],
              let bearer = tokens["bearer"] as? [String: Any],
              let accessToken = bearer["access_token"] as? String, !accessToken.isEmpty,
              let refreshToken = bearer["refresh_token"] as? String, !refreshToken.isEmpty
        else {
            throw LunaServiceError.invalidResponse("decoding register tokens")
        }
        let expiresIn = Self.parseInt(bearer["expires_in"]) ?? 3600
        return .registered(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresInSeconds: expiresIn
        )
    }

    func refreshAccessToken(
        refreshToken: String,
        device: LunaDeviceFingerprint
    ) async throws -> (accessToken: String, expiresInSeconds: Int) {
        let url = LunaClientEndpoints.amazonAuthBaseURL.appending(path: "/auth/token")
        let body: [String: Any] = [
            "app_name": device.appName,
            "app_version": device.appVersion,
            "requested_token_type": "access_token",
            "source_token": refreshToken,
            "source_token_type": "refresh_token",
        ]
        let (data, http) = try await postJSON(url: url, headers: cblHeaders(), body: body)
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, Self.errorContext("refreshToken", data: data))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty
        else {
            throw LunaServiceError.invalidResponse("decoding refreshed token")
        }
        let expiresIn = Self.parseInt(json["expires_in"]) ?? 3600
        return (accessToken, expiresIn)
    }

    func deregister(accessToken: String) async {
        let url = LunaClientEndpoints.amazonAuthBaseURL.appending(path: "/auth/deregister")
        var headers = cblHeaders()
        headers["Authorization"] = "Bearer \(accessToken)"
        _ = try? await postJSON(url: url, headers: headers, body: [:])
    }

    func fetchAppConfig(
        accessToken: String,
        deviceSerial: String
    ) async throws -> LunaAppConfig {
        let market = LunaMarketplace.resolve()
        let url = LunaClientEndpoints.globalProxyBaseURL.appending(path: "/getAppConfig")
        let headers = bootstrapHeaders(
            accessToken: accessToken,
            deviceSerial: deviceSerial,
            country: market.country,
            locale: market.locale,
            marketplaceId: market.marketplaceId
        )
        let (data, http) = try await postJSON(url: url, headers: headers, body: ["stageOverride": "Prod"])
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, Self.errorContext("getAppConfig", data: data))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LunaServiceError.invalidResponse("decoding getAppConfig JSON")
        }

        let endpoints = json["endpoints"] as? [String: Any]
        let proxyURL: URL = if let proxyString = endpoints?["clientProxy"] as? String,
                               let validated = LunaClientEndpoints.validateProxyURL(proxyString)
        {
            validated
        } else {
            LunaClientEndpoints.globalProxyBaseURL
        }

        let marketplaceId = (json["marketplaceId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? market.marketplaceId
        let defaultLocale = (json["defaultLocale"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? market.locale
        let tdi = (json["tdi"] as? String) ?? ""
        let profilePageContext = Self.parsePageContext(
            json["profilePageContext"] as? [String: Any],
            fallback: LunaPageContext(pageId: "default", pageType: "player_selection")
        )
        let initialPageContext = Self.parsePageContext(
            json["initialPageContext"] as? [String: Any],
            fallback: LunaPageContext(pageId: "default", pageType: "multistate_navigation")
        )

        var supportedRegions: [LunaSupportedRegion] = []
        if let rawRegions = endpoints?["supportedRegions"] as? [[String: Any]] {
            for item in rawRegions {
                guard let region = item["region"] as? String,
                      let endpoint = item["endpoint"] as? String,
                      let endpointURL = item["endpointUrl"] as? String,
                      LunaClientEndpoints.validatePingURL(endpointURL) != nil
                else { continue }
                supportedRegions.append(
                    LunaSupportedRegion(
                        region: region,
                        endpoint: endpoint,
                        endpointURL: endpointURL
                    )
                )
            }
        }

        return LunaAppConfig(
            clientProxyURL: proxyURL,
            marketplaceId: marketplaceId,
            countryOfResidence: market.country,
            defaultLocale: defaultLocale,
            tdi: tdi,
            profilePageContext: profilePageContext,
            initialPageContext: initialPageContext,
            supportedRegions: supportedRegions
        )
    }

    func fetchProfiles(
        config: LunaAppConfig,
        accessToken: String,
        deviceSerial: String
    ) async throws -> [LunaProfileOption] {
        let url = config.clientProxyURL.appending(path: "/getPage")
        let serviceToken = try config.profilePageContext.encodedServiceToken()
        let headers = configHeaders(
            config: config,
            accessToken: accessToken,
            deviceSerial: deviceSerial
        )
        let body: [String: Any] = [
            "timeout": 10000,
            "featureScheme": "WEB_V1",
            "serviceToken": serviceToken,
            "cacheKey": UUID().uuidString.lowercased(),
            "clientContext": [
                "browserMetadata": LunaClientEndpoints.defaultBrowserMetadata,
                "refMarker": NSNull(),
                "referrer": NSNull(),
            ],
            "inputContext": ["gamepadTypes": []],
            "dynamicFeatures": [],
        ]
        let (data, http) = try await postJSON(url: url, headers: headers, body: body)
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, "playerSelection")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LunaServiceError.invalidResponse("decoding playerSelection")
        }
        return Self.extractProfiles(from: json)
    }

    func loginProfile(
        config: LunaAppConfig,
        accessToken: String,
        deviceSerial: String,
        profileId: String
    ) async throws -> String {
        let url = config.clientProxyURL.appending(path: "/player/playerLogin")
        let headers = configHeaders(
            config: config,
            accessToken: accessToken,
            deviceSerial: deviceSerial
        )
        let (data, http) = try await postJSON(
            url: url,
            headers: headers,
            body: ["profileId": profileId]
        )
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, Self.errorContext("playerLogin", data: data))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String, !token.isEmpty
        else {
            throw LunaServiceError.invalidResponse("decoding playerLogin token")
        }
        return token
    }

    // MARK: - Helpers

    private func postJSON(
        url: URL,
        headers: [String: String],
        body: [String: Any]
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await transport.data(
            for: request,
            maximumResponseSize: Self.maxResponseBytes
        )
        guard let http = response as? HTTPURLResponse else {
            throw LunaServiceError.invalidResponse("non-HTTP response")
        }
        return (data, http)
    }

    private func cblHeaders() -> [String: String] {
        [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "Accept-Language": "en_US",
        ]
    }

    private func bootstrapHeaders(
        accessToken: String,
        deviceSerial: String,
        country: String,
        locale: String,
        marketplaceId: String
    ) -> [String: String] {
        [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "x-amz-access-token": accessToken,
            "x-amz-client-version": "-",
            "x-amz-country-of-residence": country,
            "x-amz-device-serial-number": deviceSerial,
            "x-amz-device-type": "browser",
            "x-amz-locale": locale,
            "x-amz-marketplace-id": marketplaceId,
            "x-amz-platform": "web",
            "x-amz-react-version": "1.0.38100.0",
            "x-amz-session-id": UUID().uuidString,
            "x-amz-timezone": TimeZone.current.identifier,
            "x-amzn-requestid": UUID().uuidString,
        ]
    }

    private func configHeaders(
        config: LunaAppConfig,
        accessToken: String,
        deviceSerial: String
    ) -> [String: String] {
        var headers = bootstrapHeaders(
            accessToken: accessToken,
            deviceSerial: deviceSerial,
            country: config.countryOfResidence,
            locale: config.defaultLocale,
            marketplaceId: config.marketplaceId
        )
        headers["x-amz-tdi"] = config.tdi
        return headers
    }

    private static func errorContext(_ operation: String, data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return operation
        }
        let responseError = (json["response"] as? [String: Any])?["error"] as? [String: Any]
        let topError = json["error"] as? [String: Any]
        let errObj = responseError ?? topError ?? json
        let code = (errObj["code"] as? String) ?? (json["error"] as? String)
        let message = (errObj["message"] as? String) ?? (json["error_description"] as? String)
        let detail = [code, message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
        guard !detail.isEmpty else { return operation }
        return "\(operation) — \(detail.prefix(160))"
    }

    private static func parseInt(_ raw: Any?) -> Int? {
        if let value = raw as? Int {
            return value
        }
        if let text = raw as? String {
            return Int(text)
        }
        return nil
    }

    private static func parsePageContext(
        _ raw: [String: Any]?,
        fallback: LunaPageContext
    ) -> LunaPageContext {
        guard let raw,
              let pageId = raw["pageId"] as? String,
              let pageType = raw["pageType"] as? String
        else {
            return fallback
        }
        return LunaPageContext(
            pageId: pageId,
            pageType: pageType,
            productStage: raw["productStage"] as? String ?? "Release",
            encryptPageId: raw["encryptPageId"] as? Bool ?? false
        )
    }

    static func extractProfiles(from json: [String: Any]) -> [LunaProfileOption] {
        var found: [LunaProfileOption] = []
        var seenIds = Set<String>()

        func inspectPayload(_ payloadString: String, fallbackName: String?) {
            guard let data = payloadString.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let profileId = dict["profileId"] as? String, !profileId.isEmpty,
                  seenIds.insert(profileId).inserted
            else { return }
            let name = (dict["profileName"] as? String)
                ?? (dict["displayName"] as? String)
                ?? fallbackName
                ?? "Player"
            found.append(LunaProfileOption(profileId: profileId, displayName: name))
        }

        func walk(_ node: Any, currentName: String?) {
            if let dict = node as? [String: Any] {
                var name = currentName
                if let pdString = dict["presentationData"] as? String,
                   let pdData = pdString.data(using: .utf8),
                   let pd = try? JSONSerialization.jsonObject(with: pdData) as? [String: Any]
                {
                    if let title = (pd["primaryText"] as? String)
                        ?? (pd["profileName"] as? String)
                        ?? (pd["displayName"] as? String),
                        !title.isEmpty
                    {
                        name = title
                    }
                }
                if let profileId = dict["profileId"] as? String, !profileId.isEmpty,
                   seenIds.insert(profileId).inserted
                {
                    found.append(LunaProfileOption(profileId: profileId, displayName: name ?? "Player"))
                }
                if let payload = dict["payload"] as? String {
                    inspectPayload(payload, fallbackName: name)
                }
                for value in dict.values {
                    walk(value, currentName: name)
                }
            } else if let array = node as? [Any] {
                for item in array {
                    walk(item, currentName: currentName)
                }
            }
        }

        walk(json, currentName: nil)
        return found
    }
}
