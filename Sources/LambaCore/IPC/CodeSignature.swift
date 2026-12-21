import Foundation
import Security

/// Who is on the other end of a socket, judged by its code signature.
public enum CodeSignature {
    public static let appIdentifier = "dev.hamur.lamba"
    public static let cliIdentifier = "dev.hamur.lamba.cli"

    /// Team ID this process is signed with; `nil` for ad-hoc (local) builds.
    public static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Signed by `team` with an Apple-issued certificate, under this signing identifier.
    public static func requirement(identifier: String, team: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(identifier)\""
    }

    /// Whether the running process behind `auditToken` satisfies `requirement`.
    public static func process(auditToken: Data, satisfies requirement: String) -> Bool {
        var code: SecCode?
        var compiled: SecRequirement?
        let attributes = [kSecGuestAttributeAudit: auditToken] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess, let compiled
        else { return false }
        return SecCodeCheckValidity(code, [], compiled) == errSecSuccess
    }
}

/// What the root helper lets a peer ask for, on top of the user ID check.
public struct HelperPolicy {
    /// The helper's own Team ID. `nil` (ad-hoc build): the user ID check is all there is.
    public let team: String?

    public init(team: String?) {
        self.team = team
    }

    /// `isSatisfied` checks the peer's code against a requirement.
    public func allows(_ request: HelperRequest, uid: uid_t, isSatisfied: (_ requirement: String) -> Bool) -> Bool {
        // Reading stays open: the app uses it to find out whether the helper needs reinstalling.
        if case .get = request { return true }
        // Root can do all of this without the helper.
        guard let team, uid != 0 else { return true }
        if isSatisfied(CodeSignature.requirement(identifier: CodeSignature.appIdentifier, team: team)) { return true }
        // The CLI only sets the light (when the app isn't running).
        guard case .set = request else { return false }
        return isSatisfied(CodeSignature.requirement(identifier: CodeSignature.cliIdentifier, team: team))
    }
}
