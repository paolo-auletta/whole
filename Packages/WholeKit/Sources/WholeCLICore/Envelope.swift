import Foundation
import WholeKit

/// The `whole/v1` envelope: `{schema, ok, data}` or `{schema, ok, error: {code, message, hint?}}`.
enum Envelope {
    static func success(_ data: JSONValue) -> String {
        encode(Body(ok: true, data: data, error: nil))
    }

    static func failure(_ error: WholeError) -> String {
        encode(Body(ok: false, data: nil, error: error))
    }

    private static func encode(_ body: Body) -> String {
        // Every value here is plain JSON, so encoding can't fail in practice; keep a valid envelope if it ever does.
        guard let data = try? WholeJSON.makeEncoder().encode(body), let text = String(data: data, encoding: .utf8)
        else {
            return
                #"{"error":{"code":"internal","message":"Couldn't encode the output."},"ok":false,"schema":"whole/v1"}"#
                + "\n"
        }
        return text + "\n"
    }

    private struct Body: Encodable {
        var ok: Bool
        var data: JSONValue?
        var error: WholeError?

        enum CodingKeys: String, CodingKey { case schema, ok, data, error }
        enum ErrorKeys: String, CodingKey { case code, message, hint }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(WholeJSON.schema, forKey: .schema)
            try container.encode(ok, forKey: .ok)
            if let data { try container.encode(data, forKey: .data) }
            if let error {
                var nested = container.nestedContainer(keyedBy: ErrorKeys.self, forKey: .error)
                try nested.encode(error.code, forKey: .code)
                try nested.encode(error.message, forKey: .message)
                try nested.encodeIfPresent(error.hint, forKey: .hint)
            }
        }
    }
}
