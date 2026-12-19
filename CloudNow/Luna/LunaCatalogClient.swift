import Foundation

nonisolated struct LunaCatalogClient: Sendable {
    private static let maxResponseBytes = 8 * 1024 * 1024
    private let transport: any HTTPTransport

    init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    func fetchLibrary(session: LunaTokenSession) async throws -> LunaCatalogSnapshot {
        let token = try LunaPageContext(pageId: "default", pageType: "landing_library").encodedServiceToken()
        let json = try await fetchPage(session: session, serviceToken: token)
        return Self.parseCatalogSnapshot(from: json)
    }

    func fetchHome(session: LunaTokenSession) async throws -> LunaCatalogSnapshot {
        let token = try LunaPageContext(pageId: "default", pageType: "landing_home").encodedServiceToken()
        let json = try await fetchPage(session: session, serviceToken: token)
        return Self.parseCatalogSnapshot(from: json)
    }

    func fetchGameNight(session: LunaTokenSession) async throws -> LunaCatalogSnapshot {
        let token = try LunaPageContext(pageId: "default", pageType: "landing_game_night").encodedServiceToken()
        let json = try await fetchPage(session: session, serviceToken: token)
        return Self.parseCatalogSnapshot(from: json)
    }

    func fetchBrowseAllGames(session: LunaTokenSession) async throws -> LunaCatalogSnapshot {
        let token = try LunaPageContext(pageId: "default", pageType: "browse_results_my_games").encodedServiceToken()
        let json = try await fetchPage(session: session, serviceToken: token)
        return Self.parseCatalogSnapshot(from: json)
    }

    func fetchGameDetail(
        session: LunaTokenSession,
        game: LunaCatalogGame
    ) async throws -> LunaGameDetail {
        let json = try await fetchPage(session: session, serviceToken: game.detailServiceToken)
        return Self.parseGameDetail(from: json, fallbackGame: game)
    }

    func addToFavorites(
        session: LunaTokenSession,
        productId: String
    ) async throws {
        try await updateList(session: session, path: "/addToList", productId: productId)
    }

    func removeFromFavorites(
        session: LunaTokenSession,
        productId: String
    ) async throws {
        try await updateList(session: session, path: "/removeFromList", productId: productId)
    }

    // MARK: - Networking

    private func updateList(
        session: LunaTokenSession,
        path: String,
        productId: String
    ) async throws {
        guard let proxyURL = session.clientProxyURL else {
            throw LunaServiceError.invalidEndpoint("missing clientProxyURL")
        }
        let url = proxyURL.appending(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        for (key, value) in session.proxyHeaders() {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let body: [String: Any] = [
            "timeout": 10000,
            "productId": productId,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await transport.data(
            for: request,
            maximumResponseSize: Self.maxResponseBytes
        )
        guard let http = response as? HTTPURLResponse else {
            throw LunaServiceError.invalidResponse("non-HTTP \(path) response")
        }
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, path)
        }
    }

    private func fetchPage(
        session: LunaTokenSession,
        serviceToken: String
    ) async throws -> [String: Any] {
        guard let proxyURL = session.clientProxyURL else {
            throw LunaServiceError.invalidEndpoint("missing clientProxyURL")
        }
        let url = proxyURL.appending(path: "/getPage")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        for (key, value) in session.proxyHeaders() {
            request.setValue(value, forHTTPHeaderField: key)
        }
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
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await transport.data(
            for: request,
            maximumResponseSize: Self.maxResponseBytes
        )
        guard let http = response as? HTTPURLResponse else {
            throw LunaServiceError.invalidResponse("non-HTTP getPage response")
        }
        guard (200 ... 299).contains(http.statusCode) else {
            throw LunaServiceError.httpStatus(http.statusCode, "getPage")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LunaServiceError.invalidResponse("decoding getPage JSON")
        }
        return json
    }

    // MARK: - Parsing

    static func parseCatalogSnapshot(from json: [String: Any]) -> LunaCatalogSnapshot {
        guard let groups = json["pageMemberGroups"] as? [String: Any],
              let mainContent = groups["mainContent"] as? [String: Any],
              let widgets = mainContent["widgets"] as? [[String: Any]]
        else {
            return LunaCatalogSnapshot(carousels: [], updatedAt: Date())
        }

        var carousels: [LunaCatalogCarousel] = []
        for (index, widget) in widgets.enumerated() {
            guard let childWidgets = widget["widgets"] as? [[String: Any]], !childWidgets.isEmpty else {
                continue
            }
            let presentation = decodeJSONObject(widget["presentationData"])
            let rawTitle = (presentation?["title"] as? String)
                ?? (presentation?["header"] as? String)
                ?? (presentation?["primaryText"] as? String)
                ?? "Games"
            let title = normalizeTitle(rawTitle)
            let carouselId = (widget["id"] as? String) ?? "carousel-\(index)"

            var games: [LunaCatalogGame] = []
            var seenIds = Set<String>()
            for item in childWidgets {
                if let parsed = parseGameTile(item), seenIds.insert(parsed.id).inserted {
                    games.append(parsed)
                }
            }
            if !games.isEmpty {
                carousels.append(LunaCatalogCarousel(id: carouselId, title: title, games: games))
            }
        }
        return LunaCatalogSnapshot(carousels: carousels, updatedAt: Date())
    }

    static func parseGameTile(_ item: [String: Any]) -> LunaCatalogGame? {
        let widgetType = (item["type"] as? String) ?? ""
        // Skip non-game navigation tiles (e.g. Browse Games / Genre shortcut tiles).
        if widgetType == "BROWSE_GENRE_TILE" || widgetType.contains("BROWSE_") {
            return nil
        }

        let presentation = decodeJSONObject(item["presentationData"]) ?? [:]
        let hover = presentation["hoverDetails"] as? [String: Any] ?? [:]

        let actionInfo = extractDetailAction(from: item["actions"] as? [[String: Any]] ?? [])
        let productId = actionInfo.productId
            ?? extractProductId(from: item["id"] as? String)
            ?? extractProductId(fromServiceToken: actionInfo.serviceToken)
        guard let gameId = productId, !gameId.isEmpty else { return nil }

        let serviceToken: String
        if let token = actionInfo.serviceToken, !token.isEmpty {
            serviceToken = token
        } else if let encoded = try? LunaPageContext(pageId: gameId, pageType: "game_detail").encodedServiceToken() {
            serviceToken = encoded
        } else {
            return nil
        }

        let rawTitle = (presentation["productTitle"] as? String)
            ?? (presentation["gameTitle"] as? String)
            ?? (presentation["title"] as? String)
            ?? (hover["gameTitle"] as? String)
            ?? (hover["title"] as? String)
            ?? (presentation["primaryText"] as? String)
            ?? fallbackTitle(fromTarget: actionInfo.target)
            ?? "Untitled Game"
        let title = normalizeTitle(rawTitle)

        let landscapeURL = firstValidURL(
            presentation["tileImageLandscape"] as? String,
            presentation["imageLandscape"] as? String,
            presentation["focusedImageLandscape"] as? String,
            presentation["focusedImage"] as? String,
            presentation["landscapeImage"] as? String,
            presentation["backgroundImageLandscape"] as? String,
            presentation["backgroundImage"] as? String,
            presentation["imageUrl"] as? String
        )
        let portraitURL = firstValidURL(
            presentation["tileImagePortrait"] as? String,
            presentation["imagePortrait"] as? String,
            presentation["focusedImagePortrait"] as? String,
            presentation["productBackgroundPortrait"] as? String,
            presentation["portraitImage"] as? String,
            presentation["backgroundImagePortrait"] as? String,
            presentation["boxArt"] as? String,
            presentation["tileImage"] as? String,
            presentation["imageUrl"] as? String
        )
        let backgroundURL = firstValidURL(
            presentation["backgroundImageLandscape"] as? String,
            presentation["focusedImageLandscape"] as? String,
            presentation["backgroundImage"] as? String,
            presentation["heroImage"] as? String,
            landscapeURL?.absoluteString
        )

        let metacritic = (hover["metacritic"] as? [String: Any])?["metacriticText"] as? String
        let ageRating = ((hover["ageRating"] as? [String: Any])?["categoryText"] as? String)
            ?? ((presentation["ageRating"] as? [String: Any])?["categoryText"] as? String)
        let inputs = hover["gameInputsString"] as? String
        let subtitle = (presentation["secondaryText"] as? String)
            ?? (presentation["productTitle"] != nil ? presentation["primaryText"] as? String : nil)
        let genres = (presentation["genreTags"] as? [String])
            ?? (hover["genreTags"] as? [String])
            ?? []
        let trailerURL = firstValidURL(
            presentation["videoUrl"] as? String,
            presentation["trailerUrl"] as? String,
            hover["trailerUrl"] as? String,
            hover["videoUrl"] as? String
        )
        let asin = extractASIN(fromURL: hover["productUrl"] as? String)
            ?? extractASIN(fromTarget: actionInfo.target)

        return LunaCatalogGame(
            id: gameId,
            title: title,
            asin: asin,
            landscapeImageURL: landscapeURL,
            portraitImageURL: portraitURL,
            backgroundImageURL: backgroundURL,
            lastPlayedText: presentation["lastPlayedDate"] as? String,
            subtitle: subtitle,
            metacriticText: metacritic,
            ageRatingText: ageRating,
            supportedInputsText: inputs,
            genres: genres,
            trailerURL: trailerURL,
            detailServiceToken: serviceToken
        )
    }

    static func parseGameDetail(
        from json: [String: Any],
        fallbackGame: LunaCatalogGame
    ) -> LunaGameDetail {
        let pageContext = json["pageContext"] as? [String: Any]
        let gameId = (pageContext?["pageId"] as? String) ?? fallbackGame.id
        var title = fallbackGame.title
        var description: String?
        var genres: [String] = []
        var heroURL = fallbackGame.backgroundImageURL ?? fallbackGame.landscapeImageURL
        var trailerURL = fallbackGame.trailerURL
        var ageRating = fallbackGame.ageRatingText
        var entitlementText: String?
        var primaryButtonText = "Play now"
        var asin = fallbackGame.asin
        var buildId: String?
        var playToken: String?
        var supportedInputTypes: [String] = []
        var isFavorited = false
        var playlistProductId: String?
        var addToFavoritesText: String?
        var removeFromFavoritesText: String?

        if let groups = json["pageMemberGroups"] as? [String: Any],
           let main = groups["mainContent"] as? [String: Any],
           let widgets = main["widgets"] as? [[String: Any]]
        {
            for widget in widgets {
                let type = (widget["type"] as? String) ?? ""
                let pd = decodeJSONObject(widget["presentationData"]) ?? [:]
                if type == "PRODUCT_DETAIL" {
                    if let t = (pd["title"] as? String) ?? (pd["gameTitle"] as? String), !t.isEmpty {
                        title = normalizeTitle(t)
                    }
                    if let d = (pd["description"] as? String) ?? (pd["synopsis"] as? String), !d.isEmpty {
                        description = d
                    }
                    if let hero = firstValidURL(
                        pd["backgroundImageLandscape"] as? String,
                        pd["backgroundImage"] as? String,
                        pd["tileImageLandscape"] as? String,
                        pd["imageLandscape"] as? String,
                        pd["heroImage"] as? String,
                        pd["landscapeImage"] as? String
                    ) {
                        heroURL = hero
                    }
                    if let rating = (pd["ageRating"] as? [String: Any])?["categoryText"] as? String {
                        ageRating = rating
                    }
                    if let video = firstValidURL(
                        pd["videoUrl"] as? String,
                        pd["trailerUrl"] as? String
                    ) {
                        trailerURL = video
                    }
                } else if type.contains("METADATA") {
                    for child in widget["widgets"] as? [[String: Any]] ?? [] {
                        if let cpd = decodeJSONObject(child["presentationData"]),
                           let text = cpd["primaryText"] as? String, !text.isEmpty
                        {
                            genres.append(text)
                        }
                    }
                } else if type == "PRODUCT_DETAIL_SUBTEXT_COLLECTION" {
                    for child in widget["widgets"] as? [[String: Any]] ?? [] {
                        if let cpd = decodeJSONObject(child["presentationData"]),
                           let text = (cpd["primaryText"] as? String) ?? (cpd["text"] as? String),
                           !text.isEmpty
                        {
                            entitlementText = text
                        }
                    }
                } else if type == "PRODUCT_DETAIL_BUTTON_CAROUSEL" {
                    for child in widget["widgets"] as? [[String: Any]] ?? [] {
                        let childType = (child["type"] as? String) ?? ""
                        if childType == "PRODUCT_DETAIL_PRIMARY_BUTTON" {
                            if let cpd = decodeJSONObject(child["presentationData"]),
                               let label = cpd["primaryText"] as? String, !label.isEmpty
                            {
                                primaryButtonText = label
                            }
                            for action in child["actions"] as? [[String: Any]] ?? [] {
                                if let payload = decodeJSONObject(action["payload"]) {
                                    if let a = payload["asin"] as? String, !a.isEmpty {
                                        asin = a
                                    }
                                    if let b = payload["buildId"] as? String, !b.isEmpty {
                                        buildId = b
                                    }
                                    if let pt = payload["playToken"] as? String, !pt.isEmpty {
                                        playToken = pt
                                    }
                                    if let inputs = payload["supportedInputTypes"] as? [String] {
                                        supportedInputTypes = inputs
                                    }
                                }
                            }
                        } else if childType == "PLAYLIST_BUTTON" {
                            if let cpd = decodeJSONObject(child["presentationData"]) {
                                if let inPlaylist = cpd["inPlaylist"] as? Bool {
                                    isFavorited = inPlaylist
                                }
                                if let addText = cpd["addToPlaylistText"] as? String, !addText.isEmpty {
                                    addToFavoritesText = addText
                                }
                                if let removeText = cpd["removeFromPlaylistText"] as? String, !removeText.isEmpty {
                                    removeFromFavoritesText = removeText
                                }
                                if let pid = cpd["gameId"] as? String, !pid.isEmpty {
                                    playlistProductId = pid
                                }
                            }
                            for action in child["actions"] as? [[String: Any]] ?? [] {
                                if let payload = decodeJSONObject(action["payload"]),
                                   let pid = payload["gameId"] as? String, !pid.isEmpty
                                {
                                    playlistProductId = pid
                                }
                            }
                        }
                    }
                } else if let children = widget["widgets"] as? [[String: Any]] {
                    for child in children {
                        let childType = (child["type"] as? String) ?? ""
                        guard childType.contains("TRAILER") else { continue }
                        let cpd = decodeJSONObject(child["presentationData"]) ?? [:]
                        if let video = firstValidURL(
                            cpd["videoUrl"] as? String,
                            cpd["trailerUrl"] as? String
                        ) {
                            trailerURL = video
                            break
                        }
                        for action in child["actions"] as? [[String: Any]] ?? [] {
                            if let payload = decodeJSONObject(action["payload"]),
                               let video = firstValidURL(payload["videoUrl"] as? String)
                            {
                                trailerURL = video
                                break
                            }
                        }
                    }
                }
            }
        }

        if playToken == nil {
            playToken = findStringValue(named: "playToken", in: json)
        }

        return LunaGameDetail(
            gameId: gameId,
            title: title,
            description: description,
            genres: genres,
            heroImageURL: heroURL,
            trailerURL: trailerURL,
            ageRatingText: ageRating,
            entitlementText: entitlementText,
            primaryButtonText: primaryButtonText,
            asin: asin,
            buildId: buildId,
            playToken: playToken,
            supportedInputTypes: supportedInputTypes,
            isFavorited: isFavorited,
            playlistProductId: playlistProductId,
            addToFavoritesText: addToFavoritesText,
            removeFromFavoritesText: removeFromFavoritesText
        )
    }

    // MARK: - Private JSON Helpers

    private static func normalizeTitle(_ raw: String) -> String {
        raw == raw.uppercased() && raw != raw.lowercased()
            ? raw.localizedCapitalized
            : raw
    }

    private static func decodeJSONObject(_ raw: Any?) -> [String: Any]? {
        if let dict = raw as? [String: Any] {
            return dict
        }
        guard let str = raw as? String,
              let data = str.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return dict
    }

    private static func extractDetailAction(
        from actions: [[String: Any]]
    ) -> (productId: String?, serviceToken: String?, target: String?) {
        for action in actions {
            if let token = action["serviceToken"] as? String, !token.isEmpty {
                return (nil, token, action["target"] as? String)
            }
            if let payload = decodeJSONObject(action["payload"]) {
                let productId = payload["productId"] as? String
                let fallback = payload["fallbackAction"] as? [String: Any]
                let token = (fallback?["serviceToken"] as? String) ?? (payload["serviceToken"] as? String)
                let target = (fallback?["target"] as? String) ?? (payload["target"] as? String)
                if productId != nil || token != nil {
                    return (productId, token, target)
                }
            }
        }
        return (nil, nil, nil)
    }

    private static func extractProductId(from widgetId: String?) -> String? {
        guard let widgetId else { return nil }
        if let range = widgetId.range(of: "amzn1.") {
            return String(widgetId[range.lowerBound...])
        }
        return nil
    }

    private static func extractProductId(fromServiceToken token: String?) -> String? {
        guard let token,
              let data = Data(base64Encoded: token),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pageId = json["pageId"] as? String, !pageId.isEmpty
        else { return nil }
        return pageId
    }

    private static func fallbackTitle(fromTarget target: String?) -> String? {
        guard let target else { return nil }
        let parts = target.split(separator: "/")
        guard parts.count >= 2, parts[0] == "game" else { return nil }
        return parts[1]
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }

    private static func extractASIN(fromURL urlString: String?) -> String? {
        guard let urlString,
              let components = URLComponents(string: urlString),
              let asin = components.queryItems?.first(where: { $0.name == "asin" })?.value,
              !asin.isEmpty
        else { return nil }
        return asin
    }

    private static func extractASIN(fromTarget target: String?) -> String? {
        guard let target else { return nil }
        let parts = target.split(separator: "/")
        guard parts.count >= 3, parts[0] == "game" else { return nil }
        return String(parts[2])
    }

    private static func firstValidURL(_ candidates: String?...) -> URL? {
        for candidate in candidates {
            if let str = candidate, !str.isEmpty, let url = URL(string: str), url.scheme == "https" {
                return url
            }
        }
        return nil
    }

    private static func findStringValue(named key: String, in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let value = dict[key] as? String, !value.isEmpty {
                return value
            }
            for (k, v) in dict {
                if k == "payload", let payloadStr = v as? String,
                   let nested = decodeJSONObject(payloadStr),
                   let found = findStringValue(named: key, in: nested)
                {
                    return found
                }
                if let found = findStringValue(named: key, in: v) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for item in array {
                if let found = findStringValue(named: key, in: item) {
                    return found
                }
            }
        }
        return nil
    }
}
