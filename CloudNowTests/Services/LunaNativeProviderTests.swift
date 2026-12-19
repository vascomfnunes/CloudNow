import AVFoundation
@testable import CloudNow
import Foundation
import Testing

private actor MockLunaHTTPTransport: HTTPTransport {
    private let handler: @Sendable (URLRequest) throws -> (Data, URLResponse)

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try handler(request)
    }
}

private func makeHTTPResponse(url: URL, statusCode: Int) -> HTTPURLResponse {
    HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json"]
    )!
}

@Suite("Native Amazon Luna Provider Tests")
struct LunaNativeProviderTests {
    @Test("Page context encodes Base64 JSON service token")
    func serviceTokenEncoding() throws {
        let context = LunaPageContext(pageId: "default", pageType: "landing_library")
        let token = try context.encodedServiceToken()
        let decodedData = try #require(Data(base64Encoded: token))
        let json = try #require(JSONSerialization.jsonObject(with: decodedData) as? [String: Any])
        #expect(json["pageId"] as? String == "default")
        #expect(json["pageType"] as? String == "landing_library")
    }

    @Test("CBL codepair and registration polling flow")
    func cblCodePairAndRegistration() async throws {
        let transport = MockLunaHTTPTransport { request in
            let url = request.url!
            if url.path == "/auth/create/codepair" {
                let payload = """
                {
                  "public_code": "ABCD1234",
                  "private_code": "priv-999",
                  "expires_in": "600",
                  "polling_interval_in_seconds": "5"
                }
                """
                return (Data(payload.utf8), makeHTTPResponse(url: url, statusCode: 200))
            }
            if url.path == "/auth/register" {
                let payload = """
                {
                  "response": {
                    "success": {
                      "tokens": {
                        "bearer": {
                          "access_token": "Atza|test-access",
                          "refresh_token": "Atzr|test-refresh",
                          "expires_in": "3600"
                        }
                      }
                    }
                  }
                }
                """
                return (Data(payload.utf8), makeHTTPResponse(url: url, statusCode: 200))
            }
            return (Data(), makeHTTPResponse(url: url, statusCode: 404))
        }

        let client = LunaAuthClient(transport: transport)
        let device = LunaDeviceFingerprint.makeDefault(deviceSerial: "0000111122223333")
        let pair = try await client.requestCodePair(device: device)
        #expect(pair.publicCode == "ABCD1234")
        #expect(pair.pollingIntervalSeconds == 5)

        let poll = try await client.pollRegistration(codePair: pair, device: device)
        #expect(poll == .registered(accessToken: "Atza|test-access", refreshToken: "Atzr|test-refresh", expiresInSeconds: 3600))
    }

    @Test("Catalog parser extracts carousels and game detail playToken")
    func catalogAndDetailParsing() throws {
        let tilePresentation = """
        {
          "title": "Star Wars Outlaws",
          "imageLandscape": "https://m.media-amazon.com/images/I/test-land.png",
          "imagePortrait": "https://m.media-amazon.com/images/I/test-port.png",
          "hoverDetails": {
            "metacritic": { "metacriticText": "Metascore: 77" },
            "productUrl": "https://play.amazon.co.uk/play?asin=B0DDMXR2WZ",
            "trailerUrl": "https://m.media-amazon.com/images/I/hover-trailer.mp4"
          }
        }
        """
        let libraryJSON: [String: Any] = try [
            "pageMemberGroups": [
                "mainContent": [
                    "widgets": [
                        [
                            "id": "carousel_fav",
                            "type": "CAROUSEL",
                            "presentationData": "{\"title\":\"Favorites\"}",
                            "widgets": [
                                [
                                    "id": "game_tile_vertical_amzn1.adg.product.test-1",
                                    "type": "GAME_TILE_VERTICAL",
                                    "presentationData": tilePresentation,
                                    "actions": [
                                        [
                                            "serviceToken": LunaPageContext(
                                                pageId: "amzn1.adg.product.test-1",
                                                pageType: "game_detail"
                                            ).encodedServiceToken(),
                                            "target": "/game/star-wars-outlaws/B0DDMXR2WZ",
                                        ],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]

        let snapshot = LunaCatalogClient.parseCatalogSnapshot(from: libraryJSON)
        #expect(snapshot.carousels.count == 1)
        #expect(snapshot.carousels[0].title == "Favorites")
        let game = try #require(snapshot.carousels[0].games.first)
        #expect(game.id == "amzn1.adg.product.test-1")
        #expect(game.title == "Star Wars Outlaws")
        #expect(game.asin == "B0DDMXR2WZ")
        #expect(game.landscapeImageURL?.absoluteString == "https://m.media-amazon.com/images/I/test-land.png")
        #expect(game.portraitImageURL?.absoluteString == "https://m.media-amazon.com/images/I/test-port.png")
        #expect(game.trailerURL?.absoluteString == "https://m.media-amazon.com/images/I/hover-trailer.mp4")

        let detailJSON: [String: Any] = [
            "pageContext": ["pageId": "amzn1.adg.product.test-1"],
            "pageMemberGroups": [
                "mainContent": [
                    "widgets": [
                        [
                            "type": "PRODUCT_DETAIL_BUTTON_CAROUSEL",
                            "widgets": [
                                [
                                    "type": "PRODUCT_DETAIL_PRIMARY_BUTTON",
                                    "presentationData": "{\"primaryText\":\"Play now\"}",
                                    "actions": [
                                        [
                                            "payload": "{\"asin\":\"B0DDMXR2WZ\",\"buildId\":\"build-1\",\"playToken\":\"tok-xyz\",\"supportedInputTypes\":[\"CONTROLLER\"]}",
                                        ],
                                    ],
                                ],
                                [
                                    "type": "PLAYLIST_BUTTON",
                                    "presentationData": "{\"inPlaylist\":true,\"addToPlaylistText\":\"Add to Favourites\",\"removeFromPlaylistText\":\"Remove from Favourites\",\"gameId\":\"amzn1.luna.product.test-1\"}",
                                    "actions": [
                                        [
                                            "payload": "{\"gameId\":\"amzn1.luna.product.test-1\",\"productStage\":\"Release\"}",
                                            "target": "PLAYLIST",
                                        ],
                                    ],
                                ],
                            ],
                        ],
                        [
                            "type": "CAROUSEL",
                            "widgets": [
                                [
                                    "type": "TRAILER_TILE",
                                    "presentationData": "{\"videoUrl\":\"https://m.media-amazon.com/images/I/detail-trailer.mp4\"}",
                                ],
                            ],
                        ],
                        [
                            "type": "CAROUSEL",
                            "widgets": [
                                [
                                    "type": "GAME_TILE_VERTICAL",
                                    "presentationData": "{\"hoverDetails\":{\"trailerUrl\":\"https://m.media-amazon.com/images/I/other-game.mp4\"}}",
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]

        let detail = LunaCatalogClient.parseGameDetail(from: detailJSON, fallbackGame: game)
        #expect(detail.isPlayable)
        #expect(detail.playToken == "tok-xyz")
        #expect(detail.buildId == "build-1")
        #expect(detail.trailerURL?.absoluteString == "https://m.media-amazon.com/images/I/detail-trailer.mp4")
        #expect(detail.isFavorited)
        #expect(detail.playlistProductId == "amzn1.luna.product.test-1")
        #expect(detail.addToFavoritesText == "Add to Favourites")
        #expect(detail.removeFromFavoritesText == "Remove from Favourites")
    }

    @Test("Add and remove favorites call /addToList and /removeFromList")
    func favoritesToggleEndpoints() async throws {
        final class RequestRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var recorded: [(path: String, method: String?, productId: String?, timeout: Int?)] = []

            func record(path: String, method: String?, productId: String?, timeout: Int?) {
                lock.lock()
                recorded.append((path, method, productId, timeout))
                lock.unlock()
            }

            func snapshot() -> [(path: String, method: String?, productId: String?, timeout: Int?)] {
                lock.lock()
                defer { lock.unlock() }
                return recorded
            }
        }

        let recorder = RequestRecorder()
        let transport = MockLunaHTTPTransport { request in
            let url = request.url!
            let body = request.httpBody
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            recorder.record(
                path: url.path,
                method: request.httpMethod,
                productId: body?["productId"] as? String,
                timeout: body?["timeout"] as? Int
            )
            if url.path == "/addToList" || url.path == "/removeFromList" {
                return (Data("{}".utf8), makeHTTPResponse(url: url, statusCode: 200))
            }
            return (Data(), makeHTTPResponse(url: url, statusCode: 404))
        }

        let session = LunaTokenSession(
            accessToken: "Atza|test-access",
            refreshToken: "Atzr|test-refresh",
            expiresAt: Date().addingTimeInterval(3600),
            deviceSerial: "0000111122223333",
            profileToken: "prof-token",
            profileId: "prof-id",
            profileName: "Player",
            clientProxyURLString: "https://proxy-prod.eu-west-1.tempo.digital.a2z.com",
            marketplaceId: "A1F83G8C2ARO7P",
            countryOfResidence: "GB",
            locale: "en_GB",
            tdi: "tdi-123",
            supportedRegions: []
        )

        let client = LunaCatalogClient(transport: transport)
        let productId = "amzn1.luna.product.53d2e47a-ff65-4568-867a-969f30cae9cd"
        try await client.addToFavorites(session: session, productId: productId)
        try await client.removeFromFavorites(session: session, productId: productId)

        let requests = recorder.snapshot()
        #expect(requests.count == 2)
        #expect(requests[0].path == "/addToList")
        #expect(requests[0].method == "POST")
        #expect(requests[0].productId == productId)
        #expect(requests[0].timeout == 10000)
        #expect(requests[1].path == "/removeFromList")
        #expect(requests[1].method == "POST")
        #expect(requests[1].productId == productId)
        #expect(requests[1].timeout == 10000)
    }

    @Test("Control channel Protobuf ping/pong and feature flags")
    func controlChannelCodec() {
        let flags = LunaControlChannelCodec.encodeFeatureFlags()
        #expect(flags.contains(Data("server-reconfigure".utf8)))
        #expect(flags.contains(Data("client-display-config-flag".utf8)))

        let display = LunaControlChannelCodec.encodeDisplayConfig()
        #expect(display.contains(Data("dynamic-downsampling".utf8)))

        let timestamp: Int64 = 1_766_177_200_123
        let ping = LunaControlChannelCodec.encodePing(timestampMs: timestamp)

        // Wrap ping payload in a 16-byte little-endian server frame header to verify pong decoding
        var frame = Data(count: 16)
        var lengthLE = UInt32(ping.count).littleEndian
        withUnsafeBytes(of: &lengthLE) { bytes in
            frame.replaceSubrange(8 ..< 12, with: bytes)
        }
        frame.append(ping)

        let decodedTs = LunaControlChannelCodec.decodePongClientTimestampMs(from: frame)
        #expect(decodedTs == timestamp)
    }

    @Test("Input channel Protobuf gamepad event and rumble decoding")
    func inputChannelCodec() {
        let snapshot = LunaInputCodec.GamepadSnapshot(
            deviceId: 0,
            buttonsMask: 4096,
            leftTrigger: 128,
            rightTrigger: 255,
            thumbLX: 65534,
            thumbLY: 32767,
            thumbRX: 32767,
            thumbRY: 0
        )
        let encoded = LunaInputCodec.encodeGamepadEvent(snapshot, packetNumber: 7, timestampMs: 123_456)
        #expect(!encoded.isEmpty)

        // Build a synthetic server GamePadFeedback frame (field 104 -> deviceId=0, leftMotor=200, rightMotor=100)
        var fb = LunaProtoWriter()
        fb.writeMessage(field: 104) { msg in
            msg.writeUInt32(field: 1, value: 0, omitIfZero: false)
            msg.writeUInt32(field: 3, value: 200)
            msg.writeUInt32(field: 4, value: 100)
        }
        var frame = Data(count: 16)
        var lengthLE = UInt32(fb.data.count).littleEndian
        withUnsafeBytes(of: &lengthLE) { bytes in
            frame.replaceSubrange(8 ..< 12, with: bytes)
        }
        frame.append(fb.data)

        let rumble = LunaInputCodec.decodeRumbleFeedback(from: frame)
        #expect(rumble == LunaInputCodec.RumbleFeedback(deviceId: 0, leftMotor: 200, rightMotor: 100))
    }

    @Test("Video surface input routing disables controller UI navigation only during active gameplay")
    func videoSurfaceInputRouting() {
        let connecting = LunaVideoSurfaceInputRouting.resolve(isStreaming: false, showsOverlay: false)
        #expect(connecting.controllerUserInteractionEnabled == true)
        #expect(connecting.consumesRemoteMenuPresses == false)

        let activeGameplay = LunaVideoSurfaceInputRouting.resolve(isStreaming: true, showsOverlay: false)
        #expect(activeGameplay.controllerUserInteractionEnabled == false)
        #expect(activeGameplay.consumesRemoteMenuPresses == true)

        let pauseOverlay = LunaVideoSurfaceInputRouting.resolve(isStreaming: true, showsOverlay: true)
        #expect(pauseOverlay.controllerUserInteractionEnabled == true)
        #expect(pauseOverlay.consumesRemoteMenuPresses == true)

        let failedWithStaleOverlay = LunaVideoSurfaceInputRouting.resolve(isStreaming: false, showsOverlay: true)
        #expect(failedWithStaleOverlay.controllerUserInteractionEnabled == true)
        #expect(failedWithStaleOverlay.consumesRemoteMenuPresses == false)
    }

    @Test("LunaStreamingViewController toggles controllerUserInteractionEnabled across gameplay and overlay")
    @MainActor
    func streamingViewControllerTogglesControllerInteraction() {
        let layer = AVSampleBufferDisplayLayer()
        let controller = LunaStreamingViewController(displayLayer: layer)
        controller.loadViewIfNeeded()
        let coordinator = LunaVideoLayerView.Coordinator()

        coordinator.applyRouting(to: controller, isStreaming: false, showsOverlay: false)
        #expect(controller.controllerUserInteractionEnabled == true)
        #expect(controller.videoHostView.consumesRemoteMenuPresses == false)

        coordinator.applyRouting(to: controller, isStreaming: true, showsOverlay: false)
        #expect(controller.controllerUserInteractionEnabled == false)
        #expect(controller.videoHostView.consumesRemoteMenuPresses == true)
        #expect(controller.videoHostView.shouldBecomeFirstResponderOnWindowAttach == true)

        coordinator.applyRouting(to: controller, isStreaming: true, showsOverlay: true)
        #expect(controller.controllerUserInteractionEnabled == true)
        #expect(controller.videoHostView.consumesRemoteMenuPresses == true)
        #expect(controller.videoHostView.shouldBecomeFirstResponderOnWindowAttach == false)

        coordinator.applyRouting(to: controller, isStreaming: true, showsOverlay: false)
        #expect(controller.controllerUserInteractionEnabled == false)
        #expect(controller.videoHostView.shouldBecomeFirstResponderOnWindowAttach == true)
    }

    @Test("Neutral gamepad snapshot releases all buttons and centers sticks")
    func neutralGamepadSnapshot() {
        let neutral = LunaInputCodec.GamepadSnapshot.neutral(deviceId: 0)
        #expect(neutral.buttonsMask == 0)
        #expect(neutral.leftTrigger == 0)
        #expect(neutral.rightTrigger == 0)
        #expect(neutral.thumbLX == 32767)
        #expect(neutral.thumbLY == 32767)
        #expect(neutral.thumbRX == 32767)
        #expect(neutral.thumbRY == 32767)
    }
}
