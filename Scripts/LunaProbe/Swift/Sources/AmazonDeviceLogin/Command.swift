import Foundation

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void)
    {
        completionHandler(nil)
    }
}

@main
struct Command {
    static func main() async {
        print("Enter the public Amazon TV device client ID (never a client secret):")
        guard let id = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty, !id.contains(where: \.isWhitespace)
        else {
            print("Missing or invalid client ID. No request sent.")
            exit(2)
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let login = DeviceLogin(send: { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw LoginFailure.invalidResponse }
            return (http.statusCode, data)
        })
        do {
            try await login.verify(clientID: id) { url, code in
                print("Open \(url) and enter \(code) privately. Waiting for approval…")
            }
            print("Amazon identity verified. Luna access remains untested. No tokens saved.")
        } catch {
            let reason = (error as? LoginFailure).map { String(describing: $0) } ?? "network or cancellation"
            print("Amazon identity check failed (\(reason)).")
            exit(1)
        }
    }
}
