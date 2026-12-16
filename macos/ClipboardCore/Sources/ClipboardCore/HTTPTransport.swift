import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends HTTP requests. The API client depends on this protocol rather
/// than on `URLSession` directly, so tests can substitute a fake that
/// records requests and returns canned responses.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// The real transport, backed by `URLSession` with normal system TLS
/// validation. Certificate validation is never disabled.
///
/// Redirects are refused outright: this API never legitimately
/// redirects, and following one could forward the Bearer token (and a
/// clipboard-content request body) to a host the user never configured.
/// A 3xx response is handed back to the API client as-is, where it maps
/// to a server error the user can see.
public final class URLSessionTransport: HTTPTransport, Sendable {
    private let session: URLSession

    /// The production transport: its own session with the
    /// redirect-refusing delegate installed.
    public init() {
        self.session = URLSession(
            configuration: .default,
            delegate: RedirectRefusingDelegate(),
            delegateQueue: nil
        )
    }

    /// A transport over a caller-provided session (tests, custom
    /// configuration). Note the caller is then responsible for the
    /// session's redirect behaviour.
    public init(session: URLSession) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, let httpResponse = response as? HTTPURLResponse else {
                    continuation.resume(throwing: APIError.invalidResponse)
                    return
                }
                continuation.resume(returning: (data, httpResponse))
            }
            task.resume()
        }
    }
}

/// Refuses every HTTP redirect by answering the redirect callback with
/// nil, which makes URLSession deliver the 3xx response itself instead
/// of following it. See `URLSessionTransport`.
private final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
