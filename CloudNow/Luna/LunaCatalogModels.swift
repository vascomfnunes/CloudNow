import Foundation

nonisolated struct LunaCatalogGame: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let asin: String?
    let landscapeImageURL: URL?
    let portraitImageURL: URL?
    let backgroundImageURL: URL?
    let lastPlayedText: String?
    let subtitle: String?
    let metacriticText: String?
    let ageRatingText: String?
    let supportedInputsText: String?
    let genres: [String]
    let trailerURL: URL?
    let detailServiceToken: String

    init(
        id: String,
        title: String,
        asin: String?,
        landscapeImageURL: URL?,
        portraitImageURL: URL?,
        backgroundImageURL: URL?,
        lastPlayedText: String?,
        subtitle: String?,
        metacriticText: String?,
        ageRatingText: String?,
        supportedInputsText: String?,
        genres: [String] = [],
        trailerURL: URL? = nil,
        detailServiceToken: String
    ) {
        self.id = id
        self.title = title
        self.asin = asin
        self.landscapeImageURL = landscapeImageURL
        self.portraitImageURL = portraitImageURL
        self.backgroundImageURL = backgroundImageURL
        self.lastPlayedText = lastPlayedText
        self.subtitle = subtitle
        self.metacriticText = metacriticText
        self.ageRatingText = ageRatingText
        self.supportedInputsText = supportedInputsText
        self.genres = genres
        self.trailerURL = trailerURL
        self.detailServiceToken = detailServiceToken
    }
}

nonisolated struct LunaCatalogCarousel: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let games: [LunaCatalogGame]
}

nonisolated struct LunaCatalogSnapshot: Codable, Equatable, Sendable {
    let carousels: [LunaCatalogCarousel]
    let updatedAt: Date

    var allGames: [LunaCatalogGame] {
        var seen = Set<String>()
        var result: [LunaCatalogGame] = []
        for carousel in carousels {
            for game in carousel.games where seen.insert(game.id).inserted {
                result.append(game)
            }
        }
        return result
    }
}

nonisolated struct LunaGameDetail: Equatable, Sendable {
    let gameId: String
    let title: String
    let description: String?
    let genres: [String]
    let heroImageURL: URL?
    let trailerURL: URL?
    let ageRatingText: String?
    let entitlementText: String?
    let primaryButtonText: String
    let asin: String?
    let buildId: String?
    let playToken: String?
    let supportedInputTypes: [String]
    var isFavorited: Bool
    let playlistProductId: String?
    let addToFavoritesText: String?
    let removeFromFavoritesText: String?

    var isPlayable: Bool {
        guard let playToken, !playToken.isEmpty else { return false }
        return true
    }
}
