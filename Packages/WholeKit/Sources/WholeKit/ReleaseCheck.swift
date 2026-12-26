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

    private final class ReleaseRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let allowed = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
            guard request.url?.scheme == "https", let host = request.url?.host, allowed.contains(host)
            else { completionHandler(nil); return }
            completionHandler(request)
        }
    }

    public static func latest() async throws -> UpdateRelease {
        do {
            let data = try await fetch("https://github.com/paolo-auletta/whole/releases/latest/download/Whole.json")
            return try UpdateRelease.decode(data)
        } catch URLError.fileDoesNotExist {
            // The first release predates the notes asset.
            let data = try await fetch("https://api.github.com/repos/paolo-auletta/whole/releases/latest")
            return UpdateRelease(version: try version(from: data), changes: [], authors: [])
        }
    }

    private static func fetch(_ address: String) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 10
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "Whole"]
        let session = URLSession(configuration: config, delegate: ReleaseRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: address)!
        let (bytes, response) = try await session.bytes(from: url)
        if (response as? HTTPURLResponse)?.statusCode == 404 { throw URLError(.fileDoesNotExist) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 262144 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}

public struct UpdateRelease: Codable, Sendable, Equatable {
    public let version: String
    public let changes: [String]
    public let authors: [String]

    public init(version: String, changes: [String], authors: [String]) {
        self.version = version
        self.changes = changes
        self.authors = authors
    }

    public static func decode(_ data: Data) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard ReleaseCheck.newer(value.version, than: "0.0.0"), value.version.count <= 16,
            value.changes.count <= 4,
            value.changes.allSatisfy({ !$0.isEmpty && $0.count <= 110 && !$0.contains(where: \.isNewline) }),
            value.authors.count <= 100,
            value.authors.allSatisfy({ name in
                (1...39).contains(name.count)
                    && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            })
        else { throw URLError(.cannotParseResponse) }
        return value
    }
}
