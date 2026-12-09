import Foundation

/// Removes known secret values from text before it is persisted or displayed.
///
/// Agents echo their configuration (`env`, `--version`, a config dump), so a
/// transcript that is written to disk unredacted turns the session file into a
/// credential leak. This type is given the real secret values at launch and
/// replaces every occurrence with `[redacted]`.
///
/// Values shorter than eight characters are ignored: redacting a two-character
/// string would corrupt ordinary output without protecting anything.
public struct SecretRedactor: Equatable, Sendable {

    public static let placeholder = "[redacted]"
    public static let empty = SecretRedactor(secrets: [])

    private var secrets: [String]

    public init(secrets: [String]) {
        // Longest first so a secret that contains another is replaced whole.
        self.secrets = secrets
            .filter { $0.count >= 8 }
            .sorted { $0.count > $1.count }
    }

    public var isEmpty: Bool { secrets.isEmpty }

    public mutating func add(_ secret: String) {
        guard secret.count >= 8, !secrets.contains(secret) else { return }
        secrets.append(secret)
        secrets.sort { $0.count > $1.count }
    }

    public func redact(_ text: String) -> String {
        guard !secrets.isEmpty, !text.isEmpty else { return text }
        var result = text
        for secret in secrets {
            if result.contains(secret) {
                result = result.replacingOccurrences(of: secret, with: Self.placeholder)
            }
        }
        return result
    }

    /// Redacts every value of the given keys in an environment dictionary.
    /// Used to build a redactor from what a profile is about to inject.
    public static func secrets(
        in environment: [String: String],
        keys: Set<String>
    ) -> [String] {
        keys.compactMap { key in
            guard let value = environment[key], value.count >= 8, !value.hasPrefix("keychain:") else {
                return nil
            }
            return value
        }
    }
}
