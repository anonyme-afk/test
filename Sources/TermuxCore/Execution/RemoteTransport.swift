import Foundation

/// Portable model and glue for the remote (SSH) backend.
///
/// This file contains everything that can be built and tested without an SSH
/// library: the request model, credential reference handling, command-line
/// assembly, and the transport abstraction. The actual SSH wire protocol is
/// delegated to a `RemoteTransport`. Nothing here pretends to speak SSH.
public struct RemoteRequest: Codable, Hashable, Sendable {

    public enum AuthMethod: String, Codable, Sendable {
        /// Interactive password, held by the host app's credential store.
        case password
        /// Public-key, held by the host app's credential store.
        case key
        /// The SSH agent, when the platform provides one.
        case agent
        /// Keyboard-interactive (RFC 4256). On a server that uses it for a
        /// password prompt it behaves like `password`; on one that uses it for
        /// OTP it carries the one-time code the same way.
        case keyboardInteractive

        public var displayName: String {
            switch self {
            case .password: return "Password"
            case .key: return "Public key"
            case .agent: return "SSH agent"
            case .keyboardInteractive: return "Keyboard-interactive"
            }
        }
    }

    public enum RemoteError: Error, CustomStringConvertible {
        case missingHost
        case missingUser
        case missingCredential(method: AuthMethod)
        case invalidPort(Int)
        case unsupportedBackend(String)

        public var description: String {
            switch self {
            case .missingHost:
                return "The remote profile has no host."
            case .missingUser:
                return "The remote profile has no user."
            case .missingCredential(let method):
                return "The remote profile has no \(method.displayName) credential. Store one and reference it with keychain:<id>."
            case .invalidPort(let port):
                return "Port \(port) is outside 1..65535."
            case .unsupportedBackend(let name):
                return "The backend \"\(name)\" is not a remote backend."
            }
        }
    }

    public var host: String
    public var port: Int
    public var user: String
    public var auth: AuthMethod
    /// A `keychain:<id>` reference to the password or private key. Never the
    /// secret itself.
    public var credentialRef: String?
    /// Pinned OpenSSH host public key. SSH clients must reject an unpinned host.
    public var hostKey: String?
    /// The command line to run on the host. Empty means "interactive shell",
    /// which only a transport that can keep a channel open can serve.
    public var command: String
    public var requestID: UUID

    public init(
        host: String,
        port: Int = 22,
        user: String,
        auth: AuthMethod = .password,
        credentialRef: String? = nil,
        hostKey: String? = nil,
        command: String = "",
        requestID: UUID = UUID()
    ) {
        self.host = host
        self.port = port
        self.user = user
        self.auth = auth
        self.credentialRef = credentialRef
        self.hostKey = hostKey
        self.command = command
        self.requestID = requestID
    }

    /// Validates the request before any network call is attempted, so a
    /// malformed profile fails with a readable message rather than a socket
    /// error on a host string like "host:2222".
    public func validate() throws {
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw RemoteError.missingHost
        }
        if user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw RemoteError.missingUser
        }
        guard (1...65535).contains(port) else {
            throw RemoteError.invalidPort(port)
        }
        if auth != .agent, (credentialRef ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw RemoteError.missingCredential(method: auth)
        }
        if auth != .agent,
           let ref = credentialRef?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ref.isEmpty,
           !ref.hasPrefix("keychain:") {
            // A literal secret in the profile would be copied into backups and
            // exports, so it is rejected for every method that takes one.
            throw RemoteError.missingCredential(method: auth)
        }
    }

    /// Builds the argument list an external `ssh` client would need. This is
    /// also the canonical description of the connection for logging and for
    /// transports that shell out to a system client (macOS, Linux).
    ///
    /// Batch mode (`-o BatchMode=yes`) is set for agent/key auth so a missing
    /// key fails fast instead of hanging on a password prompt no one can see.
    public func cliArguments(extraOptions: [String] = []) -> [String] {
        var args: [String] = []
        args.append("-p")
        args.append(String(port))
        args.append(contentsOf: extraOptions.flatMap { ["-o", $0] })
        if auth == .password || auth == .keyboardInteractive {
            // Password auth through a bare `ssh` needs a PTY and a human; a
            // transport that shells out must use an askpass helper instead.
            args.append(contentsOf: ["-o", "NumberOfPasswordPrompts=1"])
        } else {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }
        args.append("\(user)@\(host)")
        if !command.isEmpty {
            args.append(command)
        }
        return args
    }
}

/// The transport a `RemoteRequest` travels over.
///
/// The SSH wire protocol (KEX, host key verification, encryption, channel
/// multiplexing) is a large, security-critical surface. This protocol keeps it
/// behind one seam so that:
/// - the portable core above is fully testable without any SSH dependency;
/// - an iOS build can plug in `swift-nio-ssh` (or CitronSSHKit) without
///   touching the rest of the codebase;
/// - a build with no transport compiled in reports honestly that it cannot
///   connect instead of pretending.
public protocol RemoteTransport: Sendable {
    /// Runs `request` on the host and collects its streams. Implementations
    /// must not block the calling thread indefinitely; honour `deadline`
    /// (nil means "until the command exits").
    func execute(
        _ request: RemoteRequest,
        credential: String?,
        deadline: TimeInterval?
    ) async throws -> RemoteResult
}

/// What a transport reports back, mirroring what a local command produces.
public struct RemoteResult: Sendable, Hashable {
    public var stdout: String
    public var stderr: String
    public var exitCode: Int32

    public init(stdout: String, stderr: String, exitCode: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }

    public static func exit(_ code: Int32) -> RemoteResult {
        RemoteResult(stdout: "", stderr: "", exitCode: code)
    }
}

/// A transport that refuses to connect, used as the default on builds with no
/// SSH implementation. It exists so the capability system can stay honest:
/// the error message names exactly what is missing instead of a socket timeout.
public struct UnavailableTransport: RemoteTransport {
    public enum Failure: Error, CustomStringConvertible {
        case noTransport(String)

        public var description: String {
            switch self {
            case .noTransport(let detail):
                return "SSH transport is not compiled into this build: \(detail)"
            }
        }
    }

    public let detail: String

    public init(detail: String = "no SSH library is linked (see README, SSH backend section)") {
        self.detail = detail
    }

    public func execute(
        _ request: RemoteRequest,
        credential: String?,
        deadline: TimeInterval?
    ) async throws -> RemoteResult {
        throw Failure.noTransport(detail)
    }
}

/// A transport that records requests and replays scripted results or delegates
/// to a handler closure. Used by tests to verify ProfileLauncher's remote path
/// end to end without a network.
public final class LoopbackTransport: RemoteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var received: [RemoteRequest] = []
    private var credentials: [String?] = []
    private var script: [RemoteResult]
    private var scriptIndex = 0
    private let handler: (@Sendable (RemoteRequest, String?) async throws -> RemoteResult)?

    public var onExecute: ((RemoteRequest, String?) -> Void)?

    public init(script: [RemoteResult] = []) {
        self.script = script
        self.handler = nil
    }

    public init(handler: @escaping @Sendable (RemoteRequest, String?) async throws -> RemoteResult) {
        self.script = []
        self.handler = handler
    }

    public func execute(
        _ request: RemoteRequest,
        credential: String?,
        deadline: TimeInterval?
    ) async throws -> RemoteResult {
        let scripted = record(request, credential: credential)
        onExecute?(request, credential)
        if let handler {
            return try await handler(request, credential)
        }
        return scripted
    }

    /// Synchronous, so the NSLock is never taken from an async context
    /// (which Swift 6 forbids).
    private func record(_ request: RemoteRequest, credential: String?) -> RemoteResult {
        lock.lock(); defer { lock.unlock() }
        received.append(request)
        credentials.append(credential)
        let result: RemoteResult
        if scriptIndex < script.count {
            result = script[scriptIndex]
        } else if let last = script.last {
            result = last
        } else {
            result = RemoteResult(stdout: "", stderr: "no scripted reply", exitCode: 127)
        }
        scriptIndex += 1
        return result
    }

    public var receivedRequests: [RemoteRequest] {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    public var receivedCredentials: [String?] {
        lock.lock(); defer { lock.unlock() }
        return credentials
    }
}
