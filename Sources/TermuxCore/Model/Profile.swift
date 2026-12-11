import Foundation

/// A launchable, fully user-editable environment description.
///
/// The profile is the primary user-facing abstraction of the app. It is
/// deliberately *not* limited to AI agents: anything that can be expressed as
/// "a command, some arguments, an environment and a working directory" is a
/// profile. The on-disk representation is plain JSON so that a user can edit
/// it by hand or generate it with a script.
///
/// Secrets are never stored in the profile. A profile references a Keychain
/// item through `SecretReference`; the secret itself lives in the Keychain.
public struct Profile: Codable, Identifiable, Hashable, Sendable {

    /// What the profile is conceptually for. Affects UI grouping and which
    /// optional sections are shown, never what the executor does.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case shell
        case agent
        case remote
        case script
    }

    /// How the command is actually executed.
    ///
    /// Only `builtin` is guaranteed to exist on every install. The others are
    /// capability-gated at runtime and the app must present their real
    /// availability rather than pretending they work.
    public enum Backend: String, Codable, Sendable, CaseIterable {
        /// In-process POSIX-like interpreter shipped with the app.
        case builtin
        /// WebAssembly module run by the embedded interpreter.
        case wasm
        /// An SSH session to a host the user owns.
        case remote
        /// A helper executable. Unavailable on stock iOS; used on macOS.
        case external

        public var displayName: String {
            switch self {
            case .builtin: return "Integrated shell"
            case .wasm: return "WebAssembly"
            case .remote: return "SSH"
            case .external: return "External executable"
            }
        }
    }

    public var id: UUID
    public var name: String
    /// SF Symbol name.
    public var icon: String
    public var summary: String
    public var kind: Kind
    public var backend: Backend

    public var command: String
    public var arguments: [String]
    public var environment: [String: String]
    /// Absolute path inside the app sandbox, or `~` for the default directory.
    public var workingDirectory: String

    public var startupScript: String?
    public var shutdownScript: String?

    public var api: APISettings?
    public var connection: ConnectionSettings?
    public var terminal: TerminalSettings

    /// Free-form key/value pairs. Reserved for forward compatibility: an
    /// older build round-trips keys it does not understand instead of
    /// dropping them.
    public var metadata: [String: String]

    /// Seeded on first launch and not deletable, but fully editable and
    /// duplicable like any other profile.
    public var isBuiltin: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "terminal",
        summary: String = "",
        kind: Kind = .shell,
        backend: Backend = .builtin,
        command: String = "",
        arguments: [String] = [],
        environment: [String: String] = [:],
        workingDirectory: String = "~",
        startupScript: String? = nil,
        shutdownScript: String? = nil,
        api: APISettings? = nil,
        connection: ConnectionSettings? = nil,
        terminal: TerminalSettings = TerminalSettings(),
        metadata: [String: String] = [:],
        isBuiltin: Bool = false
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.summary = summary
        self.kind = kind
        self.backend = backend
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.startupScript = startupScript
        self.shutdownScript = shutdownScript
        self.api = api
        self.connection = connection
        self.terminal = terminal
        self.metadata = metadata
        self.isBuiltin = isBuiltin
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, summary, kind, backend, command, arguments
        case environment, workingDirectory, startupScript, shutdownScript
        case api, connection, terminal, metadata, isBuiltin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "terminal"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .shell
        backend = try c.decodeIfPresent(Backend.self, forKey: .backend) ?? .builtin
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory) ?? "~"
        startupScript = try c.decodeIfPresent(String.self, forKey: .startupScript)
        shutdownScript = try c.decodeIfPresent(String.self, forKey: .shutdownScript)
        api = try c.decodeIfPresent(APISettings.self, forKey: .api)
        connection = try c.decodeIfPresent(ConnectionSettings.self, forKey: .connection)
        terminal = try c.decodeIfPresent(TerminalSettings.self, forKey: .terminal) ?? TerminalSettings()
        metadata = try c.decodeIfPresent([String: String].self, forKey: .metadata) ?? [:]
        isBuiltin = try c.decodeIfPresent(Bool.self, forKey: .isBuiltin) ?? false
    }
}

/// Endpoint and model configuration for agent-style profiles.
///
/// `apiKey` holds a *reference* (`keychain:<id>`), never the key itself. A
/// plaintext key found in a profile is rejected by `ProfileValidator` so that
/// a hand-edited file cannot leak a credential into backups or exports.
public struct APISettings: Codable, Hashable, Sendable {
    public enum Provider: String, Codable, Sendable, CaseIterable {
        case anthropic
        case openAICompatible
        case google
        case custom
    }

    public var provider: Provider
    /// Base URL of the gateway. Empty means "use the provider default".
    public var baseURL: String
    /// `keychain:<uuid>` reference. Never a literal secret.
    public var apiKey: String?
    public var model: String
    public var extraHeaders: [String: String]
    /// Provider-specific switches the CLI understands, passed as env vars.
    public var extraEnvironment: [String: String]

    public init(
        provider: Provider = .anthropic,
        baseURL: String = "",
        apiKey: String? = nil,
        model: String = "",
        extraHeaders: [String: String] = [:],
        extraEnvironment: [String: String] = [:]
    ) {
        self.provider = provider
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.extraHeaders = extraHeaders
        self.extraEnvironment = extraEnvironment
    }

    private enum CodingKeys: String, CodingKey {
        case provider, baseURL, apiKey, model, extraHeaders, extraEnvironment
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(Provider.self, forKey: .provider) ?? .anthropic
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey)
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        extraHeaders = try c.decodeIfPresent([String: String].self, forKey: .extraHeaders) ?? [:]
        extraEnvironment = try c.decodeIfPresent([String: String].self, forKey: .extraEnvironment) ?? [:]
    }
}

/// SSH target description. Credentials are Keychain references.
public struct ConnectionSettings: Codable, Hashable, Sendable {
    public enum Authentication: String, Codable, Sendable, CaseIterable {
        case password
        case publicKey
        case agent
        /// RFC 4256. Some servers (and most 2FA setups) only offer this.
        case keyboardInteractive

        public var displayName: String {
            switch self {
            case .password: return "Password"
            case .publicKey: return "Public key"
            case .agent: return "SSH agent"
            case .keyboardInteractive: return "Keyboard-interactive"
            }
        }
    }

    public var host: String
    public var port: Int
    public var user: String
    public var authentication: Authentication
    public var identity: String?
    public var credentialRef: String?
    public var remoteCommand: String?
    /// Full OpenSSH host public key used for strict server identity pinning.
    public var hostKey: String?

    public init(host: String = "", port: Int = 22, user: String = "", authentication: Authentication = .password, identity: String? = nil, credentialRef: String? = nil, remoteCommand: String? = nil, hostKey: String? = nil) {
        self.host = host
        self.port = port
        self.user = user
        self.authentication = authentication
        self.identity = identity
        self.credentialRef = credentialRef
        self.remoteCommand = remoteCommand
        self.hostKey = hostKey
    }

    private enum CodingKeys: String, CodingKey {
        case host, port, user, authentication, identity, credentialRef, remoteCommand, hostKey
    }

    /// Tolerant decoding: a hand-written or older profile may omit a field,
    /// and losing a whole profile over a missing port would be rude.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        authentication = try c.decodeIfPresent(Authentication.self, forKey: .authentication) ?? .password
        identity = try c.decodeIfPresent(String.self, forKey: .identity)
        credentialRef = try c.decodeIfPresent(String.self, forKey: .credentialRef)
        remoteCommand = try c.decodeIfPresent(String.self, forKey: .remoteCommand)
        hostKey = try c.decodeIfPresent(String.self, forKey: .hostKey)
    }
}

/// Per-profile terminal appearance overrides.
public struct TerminalSettings: Codable, Hashable, Sendable {
    public var fontName: String
    public var fontSize: Double
    public var theme: String
    public var cursorStyle: String
    public var scrollbackLines: Int

    public init(fontName: String = "Menlo", fontSize: Double = 13, theme: String = "default", cursorStyle: String = "block", scrollbackLines: Int = 10_000) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.theme = theme
        self.cursorStyle = cursorStyle
        self.scrollbackLines = scrollbackLines
    }

    private enum CodingKeys: String, CodingKey {
        case fontName, fontSize, theme, cursorStyle, scrollbackLines
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? "Menlo"
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 13
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "default"
        cursorStyle = try c.decodeIfPresent(String.self, forKey: .cursorStyle) ?? "block"
        scrollbackLines = try c.decodeIfPresent(Int.self, forKey: .scrollbackLines) ?? 10_000
    }
}
