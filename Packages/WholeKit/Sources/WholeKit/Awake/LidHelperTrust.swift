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
