import Foundation

nonisolated struct LunaRegionLatency: Equatable, Sendable {
    let region: String
    let endpoint: String
    let endpointURL: String
    let latencyMs: Int
}

nonisolated struct LunaGameSessionJob: Equatable, Sendable {
    let jobId: String
    let status: String
    let retryAfterMs: Int
    let isReconnect: Bool
    let sessionId: String?
    let region: String?
    let answerSDP: String?

    var isSucceeded: Bool {
        status == "COMPLETED_SUCCEEDED" && answerSDP != nil
    }

    var isTerminalFailure: Bool {
        status.hasPrefix("COMPLETED_") && status != "COMPLETED_SUCCEEDED"
            || status.contains("FAILED")
            || status.contains("CANCELLED")
            || status.contains("EXPIRED")
    }
}

nonisolated struct LunaSessionAPI: Sendable {
    private static let maxResponseBytes = 2 * 1024 * 1024
    private let transport: any HTTPTransport

    init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    func measureRegionLatencies(
        regions: [LunaSupportedRegion]
    ) async -> [LunaRegionLatency] {
        guard !regions.isEmpty else { return [] }
        return await withTaskGroup(of: LunaRegionLatency?.self) { group in
            for item in regions {
                group.addTask {
                    await probeRegion(item)
                }
            }
            var results: [LunaRegionLatency] = []
            for await result in group {
                if let result {
                    results.append(result)
                }
            }
            return results.sorted { $0.latencyMs < $1.latencyMs }
        }
    }

    func createGameSessionJob(
        session: LunaTokenSession,
        gameId: String,
        playToken: String,
        offerSDP: String,
        regionLatencies: [LunaRegionLatency]
    ) async throws -> (jobId: String, startPollingAfterMs: Int) {
        guard let proxyURL = session.clientProxyURL else {
            throw LunaServiceError.invalidEndpoint("missing clientProxyURL")
        }
        let signalingPayload = try JSONSerialization.data(
            withJSONObject: ["type": "offer", "sdp": offerSDP]
        )
        guard let signalingRequest = String(data: signalingPayload, encoding: .utf8) else {
            throw LunaServiceError.invalidResponse("encoding offer SDP")
        }

        let latenciesJSON: [[String: Any]] = regionLatencies.map {
            [
                "endpoint": $0.endpoint,
                "endpointUrl": $0.endpointURL,
                "region": $0.region,
                "latencyMs": $0.latencyMs,
            ]
        }
        let preferencesJSON: [[String: Any]] = regionLatencies.prefix(1).map {
            ["region": $0.region]
        }

        let body: [String: Any] = [
            "timeout": 10000,
            "gameId": gameId,
            "playToken": playToken,
            "productStage": "Release",
            "signalingRequest": signalingRequest,
            "regionLatencies": latenciesJSON,
            "regionPreferences": preferencesJSON,
            "transferRequest": false,
            "revokeProfileActivityRequest": false,
            "clientFeatures": [
                "dataUsage": "STANDARD",
                "routing": ["TURN"],
            ],
            "clientContext": [
                "browserMetadata": LunaClientEndpoints.defaultBrowserMetadata,
                "refMarker": NSNull(),
                "referrer": NSNull(),
            ],
        ]

        let (data, http) = try await postJSON(
            url: proxyURL.appending(path: "/createGameSessionJob"),
            headers: session.proxyHeaders(),
            body: body
        )
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, "createGameSessionJob")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let jobId = json["gameSessionJobId"] as? String, !jobId.isEmpty
        else {
            throw LunaServiceError.invalidResponse("decoding createGameSessionJob")
        }
        let pollMs = (json["startPollingAfterMs"] as? Int) ?? 1500
        return (jobId, max(500, pollMs))
    }

    func getGameSessionJob(
        session: LunaTokenSession,
        jobId: String
    ) async throws -> LunaGameSessionJob {
        guard let proxyURL = session.clientProxyURL else {
            throw LunaServiceError.invalidEndpoint("missing clientProxyURL")
        }
        let (data, http) = try await postJSON(
            url: proxyURL.appending(path: "/getGameSessionJob"),
            headers: session.proxyHeaders(),
            body: ["gameSessionJobId": jobId]
        )
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, "getGameSessionJob")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = json["status"] as? String
        else {
            throw LunaServiceError.invalidResponse("decoding getGameSessionJob")
        }
        let retryAfterMs = (json["retryAfterMs"] as? Int) ?? 1500
        let isReconnect = (json["isReconnect"] as? Bool) ?? false

        var sessionId: String?
        var region: String?
        var answerSDP: String?
        if let gameSession = json["gameSession"] as? [String: Any] {
            sessionId = gameSession["sessionId"] as? String
            region = gameSession["region"] as? String
            if let signalingResponse = gameSession["signalingResponse"] as? String,
               let responseData = signalingResponse.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
               let sdp = parsed["sdp"] as? String, !sdp.isEmpty
            {
                answerSDP = sdp
            }
        }

        return LunaGameSessionJob(
            jobId: jobId,
            status: status,
            retryAfterMs: max(500, retryAfterMs),
            isReconnect: isReconnect,
            sessionId: sessionId,
            region: region,
            answerSDP: answerSDP
        )
    }

    // MARK: - Helpers

    private func probeRegion(_ item: LunaSupportedRegion) async -> LunaRegionLatency? {
        guard let url = LunaClientEndpoints.validatePingURL(item.endpointURL) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 3
        let start = ContinuousClock.now
        do {
            let (_, response) = try await transport.data(for: request, maximumResponseSize: 16384)
            guard let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode) else {
                return nil
            }
            let elapsed = start.duration(to: .now)
            let ms = max(1, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
            return LunaRegionLatency(
                region: item.region,
                endpoint: item.endpoint,
                endpointURL: item.endpointURL,
                latencyMs: ms
            )
        } catch {
            return nil
        }
    }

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
}
