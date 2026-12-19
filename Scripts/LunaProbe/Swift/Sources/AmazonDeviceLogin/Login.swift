import Foundation

enum LoginFailure: Error, Equatable {
    case invalidResponse, expired, denied, invalidClient, rejected(Int)
}

@MainActor struct DeviceLogin {
    typealias Send = @MainActor (URLRequest) async throws -> (Int, Data)
    let send: Send
    var now: () -> ContinuousClock.Instant = { .now }
    var sleep: @MainActor (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    private struct Pair: Decodable {
        let userCode, deviceCode, verificationUri: String
        let interval, expiresIn: Int
    }

    private struct Token: Decodable {
        let accessToken, tokenType: String
    }

    private struct Identity: Decodable { let userId: String }
    private struct Rejection: Decodable { let error: String }

    private func post(_ path: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.amazon.com/auth/o2/" + path)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))!
        }.joined(separator: "&").utf8)
        return request
    }

    private func parse<T: Decodable>(_ type: T.Type, _ response: (Int, Data)) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard response.0 == 200 else {
            switch try? decoder.decode(Rejection.self, from: response.1).error {
            case "access_denied": throw LoginFailure.denied
            case "expired_token": throw LoginFailure.expired
            case "invalid_client", "unauthorized_client": throw LoginFailure.invalidClient
            default: throw LoginFailure.rejected(response.0)
            }
        }
        guard let result = try? decoder.decode(type, from: response.1) else { throw LoginFailure.invalidResponse }
        return result
    }

    func verify(clientID: String, display: (String, String) -> Void) async throws {
        let start = now()
        let request = post("create/codepair", [
            "client_id": clientID, "scope": "profile:user_id", "response_type": "device_code",
        ])
        let pair = try await parse(Pair.self, send(request))
        guard (1 ... 86400).contains(pair.expiresIn), (1 ... pair.expiresIn).contains(pair.interval),
              !pair.deviceCode.isEmpty, !pair.userCode.isEmpty,
              pair.userCode.rangeOfCharacter(from: .controlCharacters) == nil,
              pair.verificationUri.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: pair.verificationUri), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil else { throw LoginFailure.invalidResponse }
        let deadline = start + .seconds(pair.expiresIn)
        guard now() < deadline else { throw LoginFailure.expired }
        display(pair.verificationUri, pair.userCode)
        let poll = post("token", [
            "grant_type": "device_code", "device_code": pair.deviceCode, "user_code": pair.userCode,
        ])
        var interval = pair.interval
        while now() < deadline {
            try Task.checkCancellation()
            let response = try await send(poll)
            if response.0 == 400 || response.0 == 429,
               let error = try? JSONDecoder().decode(Rejection.self, from: response.1).error,
               error == "authorization_pending" || error == "slow_down"
            {
                if error == "slow_down" {
                    interval += 5
                }
                guard now() + .seconds(interval) < deadline else { throw LoginFailure.expired }
                try await sleep(interval)
                continue
            }
            let token = try parse(Token.self, response)
            guard token.tokenType.lowercased() == "bearer", !token.accessToken.isEmpty,
                  token.accessToken.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            else { throw LoginFailure.invalidResponse }
            var profile = URLRequest(url: URL(string: "https://api.amazon.com/user/profile")!)
            profile.setValue("Bearer " + token.accessToken, forHTTPHeaderField: "Authorization")
            let identity = try await parse(Identity.self, send(profile))
            guard !identity.userId.isEmpty else { throw LoginFailure.invalidResponse }
            return
        }
        throw LoginFailure.expired
    }
}
