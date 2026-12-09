import Foundation

/// Turns a profile into a runnable session.
///
/// The launcher is deliberately small: it validates the profile, resolves the
/// working directory, builds the environment, and hands the command to the
/// backend that the profile names. It never silently downgrades a backend;
/// if `remote` is chosen without a host, the launch fails with a message the
/// UI can show.
public struct ProfileLauncher {

    public enum LaunchError: Error, CustomStringConvertible {
        case invalidProfile([ValidationIssue])
        case backendUnavailable(Profile.Backend, detail: String)
        case notImplemented(Profile.Backend)

        public var description: String {
            switch self {
            case .invalidProfile(let issues):
                return issues.map(\.message).joined(separator: "\n")
            case .backendUnavailable(let backend, let detail):
                return "\(backend.displayName) is unavailable: \(detail)"
            case .notImplemented(let backend):
                return "\(backend.displayName) has no executor in this build."
            }
        }
    }

    public let store: SessionStore
    public let validator: (Profile, [Profile]) -> [ValidationIssue]
    /// The SSH transport for remote profiles. nil keeps the honest
    /// "not compiled in" behaviour; an app that links an SSH implementation
    /// sets this at startup.
    public var remoteTransport: RemoteTransport?

    public init(store: SessionStore, remoteTransport: RemoteTransport? = nil) {
        self.store = store
        self.validator = ProfileValidator.issues(for:among:)
        self.remoteTransport = remoteTransport
    }

    /// Builds the environment a profile runs with.
    public func environment(for profile: Profile, base: [String: String]) -> [String: String] {
        var env = base
        for (key, value) in profile.environment {
            env[key] = value
        }
        if let api = profile.api {
            // Agent CLIs read these; the key is injected at launch time from
            // the Keychain by the caller and never stored in the profile.
            switch api.provider {
            case .anthropic:
                if !api.baseURL.isEmpty { env["ANTHROPIC_BASE_URL"] = api.baseURL }
                if !api.model.isEmpty { env["ANTHROPIC_MODEL"] = api.model }
            case .openAICompatible:
                if !api.baseURL.isEmpty { env["OPENAI_BASE_URL"] = api.baseURL }
                if !api.model.isEmpty { env["OPENAI_MODEL"] = api.model }
            case .google:
                if !api.baseURL.isEmpty { env["GOOGLE_API_BASE"] = api.baseURL }
                if !api.model.isEmpty { env["GOOGLE_MODEL"] = api.model }
            case .custom:
                if !api.baseURL.isEmpty { env["API_BASE_URL"] = api.baseURL }
                if !api.model.isEmpty { env["API_MODEL"] = api.model }
            }
            for (key, value) in api.extraEnvironment {
                env[key] = value
            }
        }
        return env
    }

    /// The working directory a profile starts in, created if needed.
    public func workingDirectory(for profile: Profile, filesystem: ShellFileSystem) -> String {
        let raw = profile.workingDirectory.isEmpty ? "~" : profile.workingDirectory
        let resolved = PathResolver.absolute(raw, cwd: filesystem.home, home: filesystem.home)
        if !filesystem.exists(resolved) {
            try? filesystem.createDirectory(resolved)
        }
        return filesystem.exists(resolved) ? resolved : filesystem.home
    }

    /// Prepares a session for the profile without running it. Used by the UI
    /// so the tab appears before the first command finishes.
    public func makeSession(
        for profile: Profile,
        among profiles: [Profile],
        filesystem: ShellFileSystem,
        capabilities: [BackendCapability] = BackendCapability.current()
    ) throws -> ShellSession {
        let issues = validator(profile, profiles)
        if !issues.isEmpty {
            throw LaunchError.invalidProfile(issues)
        }

        if let capability = capabilities.first(where: { $0.backend == profile.backend }),
           capability.availability == .unavailable {
            throw LaunchError.backendUnavailable(profile.backend, detail: capability.detail)
        }

        switch profile.backend {
        case .builtin, .wasm:
            let env = environment(for: profile, base: [:])
            let session = ShellSession(
                title: profile.name,
                filesystem: filesystem,
                environment: env,
                profileID: profile.id
            )
            let directory = workingDirectory(for: profile, filesystem: filesystem)
            try? filesystem.changeDirectory(to: directory)
            if let script = profile.startupScript, !script.isEmpty {
                session.note("startup: \(script)")
            }
            if profile.backend == .wasm {
                session.note("WASI is ready. Run `wasm <module.wasm> [arguments…]` to execute a module.")
            }
            return session
        case .remote:
            // With a transport wired in, a remote profile is launchable: the
            // session is prepared and the caller drives it with
            // `ProfileLauncher.run(_:on:credential:in:)`. Without one, the
            // honest "not implemented" path is kept.
            if remoteTransport != nil {
                return try makeRemoteSession(
                    for: profile,
                    among: profiles,
                    filesystem: filesystem,
                    capabilities: capabilities,
                    transport: remoteTransport
                )
            }
            throw LaunchError.notImplemented(profile.backend)
        case .external:
            throw LaunchError.notImplemented(profile.backend)
        }
    }
}
