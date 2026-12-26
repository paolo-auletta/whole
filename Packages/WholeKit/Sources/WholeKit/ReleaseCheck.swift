import Foundation

/// Only a stable, numeric tag can become display text. Never follow a URL from release metadata.
public enum ReleaseCheck {
    private struct Release: Decodable {
        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable { let name: String }
    }

    private static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
            numbers.map(String.init).joined(separator: ".") == version
        else { return nil }
        return numbers
    }

    public static func newer(_ version: String, than installed: String = Whole.version) -> Bool {
        guard let candidate = components(version), let current = components(installed) else { return false }
        return current.lexicographicallyPrecedes(candidate)
    }

    public static func due(lastAttempt: Date?, succeeded: Bool, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        let age = now.timeIntervalSince(lastAttempt)
        return age < 0 || age >= (succeeded ? 86400 : 3600)
    }

    static func version(from data: Data) throws -> String {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Release.self, from: data)
        let version = String(release.tagName.dropFirst())
        guard release.tagName.first == "v", components(version) != nil, !release.draft, !release.prerelease,
            Set(release.assets.map(\.name)).isSuperset(of: ["Whole.zip", "Whole.dmg"])
        else { throw URLError(.cannotParseResponse) }
        return version
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    public static func latest() async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 10
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "Whole"]
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://api.github.com/repos/paolo-auletta/whole/releases/latest")!
        let (bytes, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 262144 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try version(from: data)
    }
}
