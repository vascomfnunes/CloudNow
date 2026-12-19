import AVFoundation
import AVKit
import GameController
import SwiftUI
import UIKit

/// Native tvOS Amazon Luna root shell (zero WebKit).
struct LunaNativeRootView: View {
    @Environment(LunaAuthManager.self) private var lunaAuthManager
    @Environment(CloudGamingProviderCoordinator.self) private var providerCoordinator

    var body: some View {
        Group {
            if lunaAuthManager.isAuthenticated {
                LunaNativeLibraryView()
            } else {
                LunaNativeLoginView()
            }
        }
        .accessibilityIdentifier("service-shell.amazon-luna")
    }
}

private struct LunaNativeLoginView: View {
    @Environment(LunaAuthManager.self) private var lunaAuthManager
    @Environment(CloudGamingProviderCoordinator.self) private var providerCoordinator

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.03, blue: 0.16),
                    Color(red: 0.03, green: 0.02, blue: 0.07),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if let codePair = lunaAuthManager.activeCodePair {
                CloudNowDeviceCodeView(
                    title: "Sign in to Amazon Luna",
                    code: codePair.publicCode,
                    verificationURL: codePair.verificationURL,
                    verificationURLComplete: codePair.verificationURLComplete,
                    accentColor: .purple,
                    accessibilityIdentifier: "luna-device-code-login",
                    onCancel: {
                        lunaAuthManager.cancelSignIn()
                    }
                )
            } else {
                VStack(spacing: 32) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 72))
                        .foregroundStyle(.purple)

                    Text("Amazon Luna")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.white)

                    Text("Sign in with your Amazon account using a QR code on your phone.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 760)

                    if let error = lunaAuthManager.errorMessage {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 760)
                    }

                    HStack(spacing: 24) {
                        Button {
                            lunaAuthManager.startDeviceCodeSignIn()
                        } label: {
                            if lunaAuthManager.isSigningIn {
                                ProgressView()
                            } else {
                                Label("Sign in with Amazon", systemImage: "qrcode")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .disabled(lunaAuthManager.isSigningIn)

                        LunaProviderSwitcherMenu()
                    }
                }
                .padding(60)
            }
        }
        .onAppear {
            if !lunaAuthManager.isSigningIn, lunaAuthManager.errorMessage == nil {
                lunaAuthManager.startDeviceCodeSignIn()
            }
        }
    }
}

private struct LunaNativeLibraryView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case home = "Home"
        case gameNight = "GameNight"
        case myStuff = "My Stuff"
        case browse = "Browse"

        var id: String {
            rawValue
        }
    }

    @Environment(LunaAuthManager.self) private var lunaAuthManager
    @State private var selectedTab: SectionTab = .home
    @State private var snapshots: [SectionTab: LunaCatalogSnapshot] = [:]
    @State private var selectedGenre: String?
    @State private var loadingTabs: Set<SectionTab> = []
    @State private var errorMessages: [SectionTab: String] = [:]
    @State private var selectedGame: LunaCatalogGame?
    @FocusState private var focusedTab: SectionTab?

    private let catalogClient = LunaCatalogClient()

    private var activeSnapshot: LunaCatalogSnapshot? {
        snapshots[selectedTab]
    }

    private var isLoading: Bool {
        loadingTabs.contains(selectedTab)
    }

    private var errorMessage: String? {
        errorMessages[selectedTab]
    }

    private var availableGenres: [String] {
        guard let games = snapshots[.browse]?.allGames else { return [] }
        let unique = Set(games.flatMap(\.genres))
        return unique.sorted()
    }

    private var filteredBrowseGames: [LunaCatalogGame] {
        let games = snapshots[.browse]?.allGames ?? []
        guard let selectedGenre else { return games }
        return games.filter { $0.genres.contains(selectedGenre) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.07, green: 0.03, blue: 0.14),
                        Color(red: 0.02, green: 0.02, blue: 0.05),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                VStack(alignment: .leading, spacing: 28) {
                    headerBar

                    sectionContent
                        .onExitCommand {
                            focusedTab = selectedTab
                        }
                }
                .padding(.top, 36)
            }
            .navigationDestination(item: $selectedGame) { game in
                LunaGameDetailView(game: game) {
                    Task { await refreshAfterFavoriteChange() }
                }
            }
        }
        .task {
            let cached = await LunaCatalogCache.shared.loadAll()
            for tab in SectionTab.allCases {
                if let snapshot = cached[tab.rawValue] {
                    snapshots[tab] = snapshot
                }
            }
            await refresh(force: false)
        }
        .onChange(of: selectedTab) { _, _ in
            if activeSnapshot == nil {
                Task { await refresh(force: false) }
            }
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        if let errorMessage, activeSnapshot == nil {
            VStack(spacing: 20) {
                Text(errorMessage)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Button("Retry") {
                    Task { await refresh(force: true) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if selectedTab == .browse, activeSnapshot != nil {
            browseGridContent
        } else if let snapshot = activeSnapshot, !snapshot.carousels.isEmpty {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 44) {
                    ForEach(snapshot.carousels) { carousel in
                        VStack(alignment: .leading, spacing: 18) {
                            Text(carousel.title)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 60)

                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 32) {
                                    ForEach(carousel.games) { game in
                                        Button {
                                            selectedGame = game
                                        } label: {
                                            LunaGameCardView(game: game)
                                        }
                                        .buttonStyle(.card)
                                    }
                                }
                                .padding(.horizontal, 60)
                                .padding(.vertical, 16)
                            }
                        }
                    }
                }
                .padding(.bottom, 60)
            }
        } else if isLoading {
            VStack(spacing: 20) {
                ProgressView()
                Text("Loading Amazon Luna…")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 20) {
                Text("No games found in this section.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Button("Refresh") {
                    Task { await refresh(force: true) }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var browseGridContent: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 36), count: 4)
        return VStack(alignment: .leading, spacing: 20) {
            if !availableGenres.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 16) {
                        Button("All Games") {
                            selectedGenre = nil
                        }
                        .buttonStyle(.bordered)
                        .tint(selectedGenre == nil ? .purple : .gray)

                        ForEach(availableGenres, id: \.self) { genre in
                            Button(genre) {
                                selectedGenre = genre
                            }
                            .buttonStyle(.bordered)
                            .tint(selectedGenre == genre ? .purple : .gray)
                        }
                    }
                    .padding(.horizontal, 60)
                    .padding(.vertical, 8)
                }
            }

            ScrollView(.vertical) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 36) {
                    ForEach(filteredBrowseGames) { game in
                        Button {
                            selectedGame = game
                        } label: {
                            LunaGameCardView(game: game, fixedWidth: nil)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 20)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "moon.stars.fill")
                    .foregroundStyle(.purple)
                Text("Luna")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 12) {
                ForEach(SectionTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.bordered)
                    .tint(selectedTab == tab ? .purple : .gray)
                    .focused($focusedTab, equals: tab)
                }
            }

            Spacer(minLength: 16)

            HStack(spacing: 12) {
                Button {
                    Task { await refresh(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .accessibilityLabel("Refresh")
                }
                .buttonStyle(.bordered)
                .disabled(isLoading)

                LunaProviderSwitcherMenu()
                    .fixedSize(horizontal: true, vertical: false)

                Button(role: .destructive) {
                    Task {
                        try? await LunaCatalogCache.shared.clear()
                        await lunaAuthManager.signOut()
                    }
                } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 60)
    }

    private func refresh(force: Bool) async {
        await refresh(tab: selectedTab, force: force)
    }

    private func refresh(tab: SectionTab, force: Bool) async {
        guard !loadingTabs.contains(tab) || force else { return }
        loadingTabs.insert(tab)
        errorMessages[tab] = nil
        defer { loadingTabs.remove(tab) }

        do {
            let session = try await lunaAuthManager.ensureValidSession()
            let snapshot: LunaCatalogSnapshot = switch tab {
            case .home:
                try await catalogClient.fetchHome(session: session)
            case .gameNight:
                try await catalogClient.fetchGameNight(session: session)
            case .myStuff:
                try await catalogClient.fetchLibrary(session: session)
            case .browse:
                try await catalogClient.fetchBrowseAllGames(session: session)
            }
            snapshots[tab] = snapshot
            if tab == .browse, let genre = selectedGenre, !availableGenres.contains(genre) {
                selectedGenre = nil
            }
            await LunaCatalogCache.shared.save(snapshot, for: tab.rawValue)
        } catch {
            errorMessages[tab] = error.localizedDescription
        }
    }

    private func refreshAfterFavoriteChange() async {
        let tabsToRefresh: [SectionTab] = [.myStuff, .home].filter {
            snapshots[$0] != nil || selectedTab == $0
        }
        for tab in tabsToRefresh {
            await refresh(tab: tab, force: true)
        }
    }
}

private struct LunaGameCardView: View {
    let game: LunaCatalogGame
    var fixedWidth: CGFloat? = 360

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.08))

                if let url = game.landscapeImageURL ?? game.portraitImageURL ?? game.backgroundImageURL {
                    SharedArtworkImage(
                        urlString: url.absoluteString,
                        maxPixelSize: ArtworkImagePipeline.boxArtPixelSize,
                        contentMode: .fill
                    )
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color.purple.opacity(0.28),
                                Color(red: 0.12, green: 0.06, blue: 0.24),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: fixedWidth ?? .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(game.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if let meta = game.lastPlayedText ?? game.subtitle ?? game.metacriticText ?? game.ageRatingText {
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: fixedWidth.map { $0 - 24 } ?? .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .frame(width: fixedWidth)
    }
}

private struct LunaGameDetailView: View {
    let game: LunaCatalogGame
    var onFavoritesChanged: (() -> Void)?

    @Environment(LunaAuthManager.self) private var lunaAuthManager
    @State private var detail: LunaGameDetail?
    @State private var isLoading = true
    @State private var isUpdatingFavorite = false
    @State private var errorMessage: String?
    @State private var presentedCover: DetailCover?

    private enum DetailCover: Identifiable {
        case stream(LunaGameDetail, LunaTokenSession)
        case trailer(URL)

        var id: String {
            switch self {
            case let .stream(detail, _):
                "stream-\(detail.gameId)"
            case let .trailer(url):
                "trailer-\(url.absoluteString)"
            }
        }
    }

    private let catalogClient = LunaCatalogClient()

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.03, blue: 0.14),
                    Color(red: 0.02, green: 0.02, blue: 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if isLoading, detail == nil {
                VStack(spacing: 24) {
                    ProgressView()
                        .scaleEffect(1.3)
                        .tint(.purple)
                    Text(game.title)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            } else if let detail {
                if let heroURL = detail.heroImageURL {
                    SharedArtworkImage(
                        urlString: heroURL.absoluteString,
                        maxPixelSize: ArtworkImagePipeline.heroArtPixelSize,
                        contentMode: .fill
                    )
                    .ignoresSafeArea()
                    .overlay(
                        LinearGradient(
                            colors: [
                                Color.black.opacity(0.85),
                                Color.black.opacity(0.55),
                                Color.black.opacity(0.92),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                }

                HStack(alignment: .center, spacing: 60) {
                    VStack(alignment: .leading, spacing: 24) {
                        Text(detail.title)
                            .font(.largeTitle.weight(.bold))
                            .foregroundStyle(.white)

                        if !detail.genres.isEmpty || detail.ageRatingText != nil {
                            HStack(spacing: 14) {
                                ForEach(detail.genres, id: \.self) { genre in
                                    Text(genre)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color.white.opacity(0.14), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                                if let rating = detail.ageRatingText {
                                    Text(rating)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color.purple.opacity(0.35), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                        }

                        if let entitlement = detail.entitlementText {
                            Text(entitlement)
                                .font(.callout)
                                .foregroundStyle(.purple)
                        }

                        if let description = detail.description {
                            Text(description)
                                .font(.body)
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(6)
                                .frame(maxWidth: 820, alignment: .leading)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.callout)
                                .foregroundStyle(.red)
                        }

                        HStack(spacing: 24) {
                            Button {
                                Task { await launchGame() }
                            } label: {
                                Label(detail.primaryButtonText, systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.purple)
                            .disabled(!detail.isPlayable)

                            Button {
                                Task { await toggleFavorite() }
                            } label: {
                                if isUpdatingFavorite {
                                    ProgressView()
                                } else {
                                    Label(
                                        detail.isFavorited
                                            ? (detail.removeFromFavoritesText ?? L10n.text("remove_from_favorites"))
                                            : (detail.addToFavoritesText ?? L10n.text("add_to_favorites")),
                                        systemImage: detail.isFavorited ? "star.fill" : "star"
                                    )
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isUpdatingFavorite)
                            .accessibilityIdentifier("luna-game.favorite.\(detail.gameId)")

                            if let trailerURL = detail.trailerURL {
                                Button {
                                    presentedCover = .trailer(trailerURL)
                                } label: {
                                    Label("Watch Trailer", systemImage: "film")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    Spacer()
                }
                .padding(80)
            } else {
                VStack(spacing: 24) {
                    Text(errorMessage ?? "Unable to load game details.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Button("Retry") {
                        Task { await loadDetail() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: detail != nil)
        .task {
            await loadDetail()
        }
        .fullScreenCover(item: $presentedCover) { cover in
            switch cover {
            case let .stream(streamDetail, session):
                LunaNativePlayerView(
                    detail: streamDetail,
                    session: session
                ) {
                    presentedCover = nil
                }
            case let .trailer(url):
                LunaTrailerPlayerView(url: url) {
                    presentedCover = nil
                }
                .ignoresSafeArea()
            }
        }
    }

    private func loadDetail() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let session = try await lunaAuthManager.ensureValidSession()
            detail = try await catalogClient.fetchGameDetail(session: session, game: game)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func launchGame() async {
        guard let detail, detail.isPlayable else {
            errorMessage = LunaServiceError.missingPlayToken.localizedDescription
            return
        }
        do {
            let session = try await lunaAuthManager.ensureValidSession()
            presentedCover = .stream(detail, session)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleFavorite() async {
        guard var current = detail, !isUpdatingFavorite else { return }
        isUpdatingFavorite = true
        errorMessage = nil
        defer { isUpdatingFavorite = false }

        let targetFavorite = !current.isFavorited
        let productId = current.playlistProductId ?? current.gameId
        do {
            let session = try await lunaAuthManager.ensureValidSession()
            if targetFavorite {
                try await catalogClient.addToFavorites(session: session, productId: productId)
            } else {
                try await catalogClient.removeFromFavorites(session: session, productId: productId)
            }
            current.isFavorited = targetFavorite
            detail = current
            onFavoritesChanged?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct LunaTrailerPlayerView: View {
    let url: URL
    let onFinished: @MainActor () -> Void

    @State private var player: AVPlayer?
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
            }
        }
        .task {
            await Task.detached(priority: .userInitiated) {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .moviePlayback, options: [])
                try? session.setPreferredIOBufferDuration(0)
                try? session.setActive(true)
            }.value
            guard !Task.isCancelled else { return }

            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 5
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.automaticallyWaitsToMinimizeStalling = true

            let finish = onFinished
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    finish()
                }
            }

            player = newPlayer
            newPlayer.play()
        }
        .onDisappear {
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
        }
    }
}

private struct LunaNativePlayerView: View {
    let detail: LunaGameDetail
    let session: LunaTokenSession
    let onExit: () -> Void

    @State private var controller = LunaNativeStreamController()
    @State private var showOverlay = false

    private var isStreaming: Bool {
        if case .streaming = controller.state {
            return true
        }
        return false
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            LunaVideoLayerView(
                layer: controller.video.layer,
                isStreaming: isStreaming,
                showsOverlay: showOverlay,
                onMenuPress: {
                    if isStreaming {
                        showOverlay.toggle()
                    }
                }
            )
            .ignoresSafeArea()

            switch controller.state {
            case .idle, .connecting:
                VStack(spacing: 24) {
                    ProgressView()
                        .scaleEffect(1.4)
                    Text(detail.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                    if case let .connecting(message) = controller.state {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel") {
                        controller.stop()
                        onExit()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(48)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))

            case .streaming:
                if showOverlay {
                    VStack(spacing: 24) {
                        Text(detail.title)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)

                        if let region = controller.activeRegion {
                            let rttText = controller.rttMs.map { " · \($0) ms" } ?? ""
                            Text("Region: \(region)\(rttText)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 24) {
                            Button("Resume") {
                                showOverlay = false
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.purple)

                            Button("Disconnect", role: .destructive) {
                                controller.stop()
                                onExit()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(48)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                }

            case let .failed(reason):
                VStack(spacing: 24) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.yellow)
                    Text("Stream Interrupted")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 720)
                    HStack(spacing: 24) {
                        Button("Retry") {
                            controller.start(detail: detail, session: session)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)

                        Button("Close") {
                            controller.stop()
                            onExit()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(48)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
            }
        }
        .onAppear {
            controller.start(detail: detail, session: session)
        }
        .onDisappear {
            controller.setInputPaused(false)
            controller.stop()
        }
        .onChange(of: controller.state) { _, _ in
            showOverlay = false
            controller.setInputPaused(false)
        }
        .onChange(of: showOverlay) { _, showing in
            controller.setInputPaused(showing)
        }
        .onChange(of: controller.menuPressCount) { _, _ in
            if isStreaming {
                showOverlay.toggle()
            }
        }
        .onExitCommand {
            if isStreaming {
                showOverlay.toggle()
            } else {
                controller.stop()
                onExit()
            }
        }
        .onPlayPauseCommand {
            if isStreaming {
                showOverlay.toggle()
            }
        }
    }
}

nonisolated struct LunaVideoSurfaceInputRouting: Equatable, Sendable {
    let controllerUserInteractionEnabled: Bool
    let consumesRemoteMenuPresses: Bool

    static func resolve(
        isStreaming: Bool,
        showsOverlay: Bool
    ) -> Self {
        let isActiveGameplay = isStreaming && !showsOverlay
        return Self(
            controllerUserInteractionEnabled: !isActiveGameplay,
            consumesRemoteMenuPresses: isStreaming
        )
    }
}

/// GCEventViewController subclass hosting Luna's AVSampleBufferDisplayLayer.
/// Disables `controllerUserInteractionEnabled` during active gameplay so the
/// game controller's B/Circle button is delivered exclusively to the game
/// instead of triggering tvOS back navigation / fullScreenCover dismissal.
final class LunaStreamingViewController: GCEventViewController {
    let videoHostView: LunaVideoHostUIView

    init(displayLayer: AVSampleBufferDisplayLayer) {
        videoHostView = LunaVideoHostUIView(displayLayer: displayLayer)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        controllerUserInteractionEnabled = true
        view = videoHostView
    }
}

struct LunaVideoLayerView: UIViewControllerRepresentable {
    let layer: AVSampleBufferDisplayLayer
    let isStreaming: Bool
    let showsOverlay: Bool
    let onMenuPress: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> LunaStreamingViewController {
        let controller = LunaStreamingViewController(displayLayer: layer)
        controller.videoHostView.menuPressHandler = onMenuPress
        context.coordinator.applyRouting(
            to: controller,
            isStreaming: isStreaming,
            showsOverlay: showsOverlay
        )
        return controller
    }

    func updateUIViewController(_ uiViewController: LunaStreamingViewController, context: Context) {
        uiViewController.videoHostView.attach(displayLayer: layer)
        uiViewController.videoHostView.menuPressHandler = onMenuPress
        context.coordinator.applyRouting(
            to: uiViewController,
            isStreaming: isStreaming,
            showsOverlay: showsOverlay
        )
    }

    static func dismantleUIViewController(_ uiViewController: LunaStreamingViewController, coordinator _: Coordinator) {
        uiViewController.videoHostView.resignFirstResponder()
        uiViewController.videoHostView.menuPressHandler = nil
    }

    final class Coordinator {
        private var wasActiveGameplay = false

        func applyRouting(
            to controller: LunaStreamingViewController,
            isStreaming: Bool,
            showsOverlay: Bool
        ) {
            let routing = LunaVideoSurfaceInputRouting.resolve(
                isStreaming: isStreaming,
                showsOverlay: showsOverlay
            )
            let isActiveGameplay = isStreaming && !showsOverlay
            controller.controllerUserInteractionEnabled = routing.controllerUserInteractionEnabled
            controller.videoHostView.consumesRemoteMenuPresses = routing.consumesRemoteMenuPresses
            controller.videoHostView.shouldBecomeFirstResponderOnWindowAttach = isActiveGameplay

            if isActiveGameplay, !wasActiveGameplay {
                let hostView = controller.videoHostView
                Task { @MainActor [weak hostView] in
                    await Task.yield()
                    guard let hostView,
                          hostView.window != nil,
                          hostView.shouldBecomeFirstResponderOnWindowAttach
                    else {
                        return
                    }
                    hostView.becomeFirstResponder()
                }
            } else if !isActiveGameplay, wasActiveGameplay {
                controller.videoHostView.resignFirstResponder()
            }
            wasActiveGameplay = isActiveGameplay
        }
    }
}

final class LunaVideoHostUIView: UIView {
    private var displayLayer: AVSampleBufferDisplayLayer?
    var menuPressHandler: (() -> Void)?
    var consumesRemoteMenuPresses = false
    var shouldBecomeFirstResponderOnWindowAttach = false

    init(displayLayer: AVSampleBufferDisplayLayer) {
        super.init(frame: .zero)
        backgroundColor = .black
        attach(displayLayer: displayLayer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeFirstResponder: Bool {
        true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, shouldBecomeFirstResponderOnWindowAttach {
            becomeFirstResponder()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        if consumesRemoteMenuPresses {
            for press in presses where press.type == .menu || press.type == .playPause {
                menuPressHandler?()
                handled = true
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        if consumesRemoteMenuPresses {
            for press in presses where press.type == .menu || press.type == .playPause {
                handled = true
            }
        }
        if !handled {
            super.pressesEnded(presses, with: event)
        }
    }

    func attach(displayLayer: AVSampleBufferDisplayLayer) {
        guard self.displayLayer !== displayLayer else { return }
        self.displayLayer?.removeFromSuperlayer()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = bounds
        layer.addSublayer(displayLayer)
        self.displayLayer = displayLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        displayLayer?.frame = bounds
    }
}

private struct LunaProviderSwitcherMenu: View {
    @Environment(CloudGamingProviderCoordinator.self) private var providerCoordinator

    var body: some View {
        Menu {
            ForEach(CloudGamingProvider.allCases) { provider in
                Button {
                    providerCoordinator.select(provider)
                } label: {
                    Label(
                        provider.displayName,
                        systemImage: provider == .amazonLuna ? "checkmark" : provider.systemImage
                    )
                }
                .disabled(provider == .amazonLuna)
            }
        } label: {
            Label(
                CloudGamingProvider.amazonLuna.navigationDisplayName,
                systemImage: CloudGamingProvider.amazonLuna.systemImage
            )
        }
    }
}
