import Foundation

/// The one encoder and decoder configuration for all `whole/v1` output and IPC frames (docs/CLI.md, "Field
/// conventions"): sorted keys, unescaped slashes, dates as RFC 3339 UTC strings.
public enum WholeJSON {
    public static let schema = "whole/v1"

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Converts an `Encodable` value into a `JSONValue` through the shared configuration.
    public static func value(of encodable: some Encodable) throws -> JSONValue {
        try makeDecoder().decode(JSONValue.self, from: makeEncoder().encode(encodable))
    }

    /// Decodes a `JSONValue` into a typed value through the shared configuration.
    public static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        try makeDecoder().decode(type, from: makeEncoder().encode(value))
    }
}
