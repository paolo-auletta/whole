import Foundation

/// Puts one day's message on Whole's site. Nothing goes with it: no cookies, no identifier, no answer kept.
public struct UsageSender: Sendable {
    public static let address = URL(string: "https://whole.paolo.sh/api/usage")!

    private let deliver: @Sendable (URLRequest) async throws -> Int
    private let url: URL

    /// `deliver` gives the reply's status code.
    public init(
        to url: URL = Self.address, deliver: @escaping @Sendable (URLRequest) async throws -> Int = Self.live
    ) {
        self.url = url
        self.deliver = deliver
    }

    static func request(_ report: UsageReport, to url: URL) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The system's own would name the macOS version, which the user isn't told about.
        request.setValue("Whole", forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        request.httpBody = try encoder.encode(report)
        return request
    }

    /// Sends the finished days still waiting, oldest first, and stops at the first that fails: it goes next time. A
    /// message the site refuses for good (400) is dropped, or it would block the ones after it.
    public func sendPending(from recorder: UsageRecorder) async {
        for report in recorder.pending {
            // Sharing may have been turned off meanwhile.
            guard !Task.isCancelled, recorder.choice == .sharing,
                let request = try? Self.request(report, to: url), let status = try? await deliver(request),
                (200..<300).contains(status) || status == 400
            else { return }
            recorder.sent(report)
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    public static let live: @Sendable (URLRequest) async throws -> Int = { request in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 15
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.bytes(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}
