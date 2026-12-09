import Foundation

public enum ValidationIssue: Hashable, Sendable {
    case emptyName
    case emptyCommand
    case plaintextSecret(field: String)
    case relativeWorkingDirectory
    case invalidPort(Int)
    case missingConnectionHost
    case duplicateName(String)

    public var message: String {
        switch self {
        case .emptyName:
            return "The profile needs a name."
        case .emptyCommand:
            return "The profile needs a command to launch."
        case .plaintextSecret(let field):
            return "\(field) looks like a literal credential. Store it in the Keychain instead."
        case .relativeWorkingDirectory:
            return "The working directory must be absolute or start with ~."
        case .invalidPort(let port):
            return "Port \(port) is outside 1..65535."
        case .missingConnectionHost:
            return "A remote profile needs a host."
        case .duplicateName(let name):
            return "Another profile is already named \"\(name)\"."
        }
    }
}

public enum ProfileValidator {

    /// Heuristics for "this string is a secret, not a reference".
    private static let secretPrefixes = ["sk-", "sk_", "sk-ant-", "ghp_", "gho_", "github_pat_", "xoxb-", "AIza"]

    public static func isLikelySecret(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("keychain:") { return false }
        if secretPrefixes.contains(where: { trimmed.hasPrefix($0) }) { return true }
        // A long unbroken token with no spaces and no path separators reads as
        // a credential rather than a URL or an identifier.
        if trimmed.count >= 32,
           !trimmed.contains(" "),
           !trimmed.contains("/"),
           trimmed.rangeOfCharacter(from: .alphanumerics) != nil {
            return true
        }
        return false
    }

    public static func issues(for profile: Profile, among others: [Profile] = []) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []

        if profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(.emptyName)
        }

        // An SSH profile is defined by its host and needs no command. Every
        // other profile, including agents that run over a remote backend,
        // must name the command to launch.
        if profile.kind == .remote {
            if profile.connection?.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                issues.append(.missingConnectionHost)
            }
        } else if profile.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(.emptyCommand)
        }

        if let port = profile.connection?.port, !(1...65535).contains(port) {
            issues.append(.invalidPort(port))
        }

        if !profile.workingDirectory.isEmpty,
           !profile.workingDirectory.hasPrefix("/"),
           !profile.workingDirectory.hasPrefix("~") {
            issues.append(.relativeWorkingDirectory)
        }

        var secretFields: [String] = []
        if let key = profile.api?.apiKey, isLikelySecret(key) { secretFields.append("apiKey") }
        for (key, value) in profile.environment where isLikelySecret(value) {
            secretFields.append("environment.\(key)")
        }
        for (key, value) in profile.api?.extraHeaders ?? [:] where isLikelySecret(value) {
            secretFields.append("api.extraHeaders.\(key)")
        }
        issues.append(contentsOf: secretFields.map { .plaintextSecret(field: $0) })

        if others.contains(where: {
            $0.id != profile.id && $0.name.caseInsensitiveCompare(profile.name) == .orderedSame
        }) {
            issues.append(.duplicateName(profile.name))
        }

        return issues
    }
}
