import Foundation

/// What a backend can actually do on the current device.
///
/// The app queries this before offering a profile, so it never promises an
/// execution environment that is not present.
public struct BackendCapability: Sendable, Hashable {
    public enum Availability: String, Sendable {
        case available
        case requiresSetup
        case unavailable

        public var isUsable: Bool { self != .unavailable }
    }

    public var backend: Profile.Backend
    public var availability: Availability
    /// Shown in the UI next to the backend.
    public var detail: String

    public init(backend: Profile.Backend, availability: Availability, detail: String) {
        self.backend = backend
        self.availability = availability
        self.detail = detail
    }

    /// The honest capabilities of a stock, non-jailbroken iOS install.
    ///
    /// `external` is reported unavailable because a sandboxed iOS app cannot
    /// `fork`/`exec` an arbitrary binary, and App Review rejects downloading
    /// executables. `remote` and `wasm` are reported as requiring setup
    /// because their transports are not compiled into this build; the UI must
    /// not offer them as if they worked.
    public static func current(
        platform: Platform = .detect(),
        hasRemoteTransport: Bool = false
    ) -> [BackendCapability] {
        let remoteCapability = hasRemoteTransport
            ? BackendCapability(backend: .remote, availability: .available, detail: "SSH transport wired.")
            : BackendCapability(backend: .remote, availability: .requiresSetup, detail: "SSH transport is not compiled into this build.")

        switch platform {
        case .iOS:
            return [
                BackendCapability(backend: .builtin, availability: .available, detail: "Runs in-process. No setup."),
                BackendCapability(backend: .wasm, availability: .requiresSetup, detail: "WebAssembly support is not compiled into this build."),
                remoteCapability,
                BackendCapability(backend: .external, availability: .unavailable, detail: "iOS forbids spawning unsigned executables."),
            ]
        case .macOS:
            return [
                BackendCapability(backend: .builtin, availability: .available, detail: "Runs in-process. No setup."),
                BackendCapability(backend: .wasm, availability: .requiresSetup, detail: "WebAssembly support is not compiled into this build."),
                remoteCapability,
                BackendCapability(backend: .external, availability: .available, detail: "Local processes are permitted here."),
            ]
        case .other:
            return [
                BackendCapability(backend: .builtin, availability: .available, detail: "Runs in-process. No setup."),
                BackendCapability(backend: .wasm, availability: .requiresSetup, detail: "WebAssembly support is not compiled into this build."),
                remoteCapability,
                BackendCapability(backend: .external, availability: .unavailable, detail: "Not supported on this platform."),
            ]
        }
    }

    public enum Platform: Sendable {
        case iOS
        case macOS
        case other

        public static func detect() -> Platform {
            #if os(iOS)
            return .iOS
            #elseif os(macOS)
            return .macOS
            #else
            return .other
            #endif
        }
    }
}
