import CryptoKit
import Foundation
import Security

/// How the app and its lid helper recognize each other: each trusts only the other's identifier, signed the way it is
/// itself. A build signed by an Apple team (one made from source with `make install`) checks that team. The public
/// download has no team: it's signed with Whole's own release certificate (`scripts/release.sh`), so it checks that
/// exact certificate, which only its private key can sign with. Unsigned and ad hoc builds trust nothing.
public enum LidHelperTrust {
    /// The code signing requirement for `identifier`, signed like code with this team or leaf certificate.
    public static func requirement(identifier: String, teamID: String?, leafCertificate: Data?) -> String? {
        if let teamID, !teamID.isEmpty {
            return
                "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
        }
        guard let leafCertificate, !leafCertificate.isEmpty else { return nil }
        let hash = Insecure.SHA1.hash(data: leafCertificate).map { String(format: "%02X", $0) }.joined()
        return "identifier \"\(identifier)\" and certificate leaf = H\"\(hash)\""
    }

    /// The exact build macOS ties an approval to, for a helper at `url` signed without an Apple team; nil with one.
    ///
    /// With a team, macOS lets any later build of the team run under the same approval. Without one it allows only the
    /// code directory it registered: after an update it refuses the new helper (a launch constraint violation), then
    /// drops the approval. So such a helper is registered afresh for each build (`needsFreshRegistration`).
    public static func pinnedBuild(at url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess,
            let info = info as? [String: Any],
            (info[kSecCodeInfoTeamIdentifier as String] as? String ?? "").isEmpty,
            let hash = info[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    /// Whether what macOS has registered may be another build's: `registered` is the build last registered, if known.
    public static func needsFreshRegistration(registered: String?, current: String?) -> Bool {
        current != nil && registered != current
    }

    /// The requirement for `identifier`, signed like the running process.
    public static func requirement(identifier: String) -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard
            SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess,
            let info = info as? [String: Any]
        else { return nil }
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        let leaf = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        return requirement(
            identifier: identifier, teamID: team, leafCertificate: leaf.map { SecCertificateCopyData($0) as Data })
    }
}
