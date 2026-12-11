import Foundation

#if canImport(Dispatch)
import Dispatch
#endif

extension ProfileLauncher {

    public enum RemoteLaunchError: Error, CustomStringConvertible {
        case noTransport
        case transportFailure(String)

        public var description: String {
            switch self {
            case .noTransport:
                return "No remote transport is registered. The SSH backend needs a transport wired in at app startup."
            case .transportFailure(let message):
                return "The remote command failed: \(message)"
            }
        }
    }

    /// Builds the `RemoteRequest` a profile describes, validating as it goes.
    /// Throws a readable error rather than a socket failure.
    public static func remoteRequest(for profile: Profile) throws -> RemoteRequest {
        guard profile.backend == .remote else {
            throw RemoteRequest.RemoteError.unsupportedBackend(profile.backend.rawValue)
        }
        let connection = profile.connection ?? ConnectionSettings()
        let legacyIdentity = connection.credentialRef == nil ? connection.identity : nil
        let credentialRef = connection.credentialRef ?? connection.identity.flatMap { $0.hasPrefix("keychain:") ? $0 : nil }
        let auth: RemoteRequest.AuthMethod
        if legacyIdentity?.hasPrefix("keychain:") == true {
            // Older profiles used `identity` for a keychain-backed private key.
            auth = .key
        } else {
            switch connection.authentication {
            case .password: auth = .password
            case .publicKey: auth = .key
            case .agent: auth = .agent
            case .keyboardInteractive: auth = .keyboardInteractive
            }
        }
        let commandLine: String
        if profile.command.isEmpty {
            commandLine = connection.remoteCommand ?? ""
        } else if profile.arguments.isEmpty {
            commandLine = profile.command
        } else {
            commandLine = ([profile.command] + profile.arguments).joined(separator: " ")
        }
        let request = RemoteRequest(
            host: connection.host,
            port: connection.port,
            user: connection.user,
            auth: auth,
            credentialRef: credentialRef,
            hostKey: connection.hostKey,
            command: commandLine
        )
        try request.validate()
        return request
    }

    /// Prepares a remote session: validated profile, a live `ShellSession`
    /// the output lands in, and a launch record. The actual `execute` call is
    /// the caller's (the app or a test), because it is async and needs the
    /// credential from the Keychain.
    public func makeRemoteSession(
        for profile: Profile,
        among profiles: [Profile],
        filesystem: ShellFileSystem,
        capabilities: [BackendCapability] = BackendCapability.current(),
        transport: RemoteTransport?
    ) throws -> ShellSession {
        let issues = validator(profile, profiles)
        if !issues.isEmpty {
            throw LaunchError.invalidProfile(issues)
        }
        if transport == nil {
            throw RemoteLaunchError.noTransport
        }
        if let capability = capabilities.first(where: { $0.backend == profile.backend }),
           capability.availability == .unavailable {
            throw LaunchError.backendUnavailable(profile.backend, detail: capability.detail)
        }
        let request = try Self.remoteRequest(for: profile)
        let session = ShellSession(
            title: profile.name,
            filesystem: filesystem,
            environment: environment(for: profile, base: [:]),
            profileID: profile.id
        )
        session.remoteTransport = transport
        session.remoteProfile = profile
        session.note("remote: \(request.user)@\(request.host):\(request.port) (\(request.auth.displayName))")
        return session
    }

    /// Runs a request on the transport and appends its streams to the session
    /// transcript, redacting the credential if one was used. Returns the
    /// remote exit code.
    @discardableResult
    public static func run(
        _ request: RemoteRequest,
        on transport: RemoteTransport,
        credential: String?,
        in session: ShellSession
    ) async throws -> Int32 {
        let result: RemoteResult
        do {
            result = try await transport.execute(request, credential: credential, deadline: nil)
        } catch {
            let message = session.redactor.redact(String(describing: error))
            session.note(message)
            throw RemoteLaunchError.transportFailure(message)
        }
        if !result.stdout.isEmpty {
            session.note(session.redactor.redact(result.stdout))
        }
        if !result.stderr.isEmpty {
            session.note("stderr: \(session.redactor.redact(result.stderr))")
        }
        session.lastExitCode = result.exitCode
        return result.exitCode
    }

    /// Synchronous bridge for `RemoteTransport.execute`, safe to call from a
    /// non-main queue (such as `TerminalController.workQueue` or `TermuxShellCLI`).
    public static func runSync(
        _ request: RemoteRequest,
        on transport: RemoteTransport,
        credential: String?,
        deadline: TimeInterval? = 30
    ) throws -> RemoteResult {
        final class ResultBox: @unchecked Sendable {
            var result: Result<RemoteResult, Error>?
        }
        let box = ResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let value = try await transport.execute(request, credential: credential, deadline: deadline)
                box.result = .success(value)
            } catch {
                box.result = .failure(error)
            }
            semaphore.signal()
        }
        let timeout: DispatchTime = deadline.map { .now() + $0 + 2 } ?? .distantFuture
        if semaphore.wait(timeout: timeout) == .timedOut {
            throw RemoteLaunchError.transportFailure("remote command timed out")
        }
        switch box.result {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        case nil:
            throw RemoteLaunchError.transportFailure("remote transport finished without a result")
        }
    }
}
