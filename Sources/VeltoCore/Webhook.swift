import Foundation

public struct WebhookConnection: Codable, Sendable {
    public let url: URL
    public let bearer: String

    public init?(url: String, bearer: String = "") {
        guard let endpoint = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              Self.valid(endpoint, bearer: bearer) else { return nil }
        self.url = endpoint
        self.bearer = bearer
    }

    private static func valid(_ url: URL, bearer: String) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false &&
        url.user == nil && url.password == nil && url.fragment == nil &&
        bearer.utf8.allSatisfy { (33...126).contains($0) }
    }

    public func request(for event: WebhookEvent) throws -> URLRequest {
        guard Self.valid(url, bearer: bearer) else { throw FetchError.invalidURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue(WebhookEvent.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(event.id.uuidString, forHTTPHeaderField: "Idempotency-Key")
        if !bearer.isEmpty { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        request.httpBody = try event.encoded()
        return request
    }
}

public enum WebhookTransport {
    public static func send(_ event: WebhookEvent, to connection: WebhookConnection) async throws -> Int {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration, delegate: WebhookDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        // The response status is sufficient. The receiver can return arbitrary or sensitive content.
        let (_, response) = try await session.bytes(for: connection.request(for: event))
        guard let http = response as? HTTPURLResponse else { throw FetchError.unexpectedResponse }
        return http.statusCode
    }
}

private final class WebhookDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
