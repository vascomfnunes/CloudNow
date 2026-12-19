@testable import AmazonDeviceLogin
import Foundation
import Testing

private let pair = #"{"user_code":"TEST","device_code":"a+b&c","verification_uri":"https://www.amazon.com/code","interval":3,"expires_in":60}"#

@Test @MainActor func verifiesOnlyIdentity() async throws {
    var replies = [(200, pair), (400, #"{"error":"authorization_pending"}"#),
                   (429, #"{"error":"slow_down"}"#),
                   (200, #"{"token_type":"bearer","access_token":"fake","refresh_token":"unused"}"#),
                   (200, #"{"user_id":"example"}"#)]
    var requests: [URLRequest] = []
    var waits: [Int] = []
    var login = DeviceLogin(send: { request in
        requests.append(request)
        guard !replies.isEmpty else { throw LoginFailure.invalidResponse }
        let (status, body) = replies.removeFirst()
        return (status, Data(body.utf8))
    })
    login.sleep = { waits.append($0) }
    try await login.verify(clientID: "demo") { url, code in
        #expect(url == "https://www.amazon.com/code")
        #expect(code == "TEST")
    }
    #expect(waits == [3, 8])
    #expect(requests.count == 5)
    #expect(requests[0].url?.path == "/auth/o2/create/codepair")
    #expect(try String(decoding: #require(requests[0].httpBody), as: UTF8.self).contains("scope=profile%3Auser_id"))
    #expect(try String(decoding: #require(requests[1].httpBody), as: UTF8.self).contains("device_code=a%2Bb%26c"))
    #expect(requests.last?.url?.absoluteString == "https://api.amazon.com/user/profile")
    #expect(requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer fake")
}

@Test @MainActor func stopsOnFailure() async {
    for (reason, expected) in [("access_denied", LoginFailure.denied), ("expired_token", .expired),
                               ("invalid_client", .invalidClient), ("invalid_grant", .rejected(400))]
    {
        let login = DeviceLogin(send: { request in
            if request.url?.path == "/auth/o2/create/codepair" {
                return (200, Data(pair.utf8))
            }
            return (400, Data("{\"error\":\"\(reason)\"}".utf8))
        })
        await #expect(throws: expected) { try await login.verify(clientID: "demo") { _, _ in } }
    }
}

@Test @MainActor func respectsExpiry() async {
    var time = ContinuousClock.now
    var polls = 0
    var login = DeviceLogin(send: { request in
        if request.url?.path == "/auth/o2/create/codepair" {
            return (200, Data(pair.utf8))
        }
        polls += 1
        return (400, Data(#"{"error":"authorization_pending"}"#.utf8))
    })
    login.now = { time }
    login.sleep = { time += .seconds($0) }
    await #expect(throws: LoginFailure.expired) { try await login.verify(clientID: "demo") { _, _ in } }
    #expect(polls == 20)
}
