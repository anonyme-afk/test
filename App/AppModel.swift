import Foundation
import SwiftUI
import TermuxCore

/// Application-wide state.
///
/// It owns profiles, live sessions, theme and the filesystem root. All disk
/// access goes through `SessionStore`, which writes atomically, so a
/// suspension mid-write cannot corrupt saved state.
@MainActor
final class AppModel: ObservableObject {

    @Published var profiles: [Profile] = []
    @Published var sessions: [ShellSession] = []
    @Published var selectedSessionID: UUID?
    @Published var theme: AppTheme = .midnight
    @Published var fontSize: Double = 13
    @Published var errorMessage: String?
    @Published var capabilities: [BackendCapability] = BackendCapability.current()

    let store: SessionStore
    let filesystem: LocalFileSystem
    /// Where each session's pending commands are kept between launches.
    let commandQueueStore: CommandQueueStore
    var remoteTransport: RemoteTransport? {
        didSet {
            capabilities = BackendCapability.current(hasRemoteTransport: remoteTransport != nil)
        }
    }

    private var hasBootstrapped = false

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let root = documents.path
        let support = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("TermuxIOS", isDirectory: true).path

        self.filesystem = LocalFileSystem(root: root)
        self.store = SessionStore(directory: support)
        self.commandQueueStore = CommandQueueStore(directory: support + "/queues")
        self.remoteTransport = NIOSSHRemoteTransport()
        self.capabilities = BackendCapability.current(hasRemoteTransport: true)

        // A background refresh asks the model to flush; the observer is
        // installed once and lives as long as the model.
        flushObserver = NotificationCenter.default.addObserver(
            forName: .toishFlushRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.persistAllSessions() }
        }
    }

    private var flushObserver: NSObjectProtocol?

    /// The instance the App Intents use.
    ///
    /// An intent can be run by Siri without a window, so there is no SwiftUI
    /// environment to reach the running model through. `TermuxIOSApp` sets
    /// this on its model; an intent that finds it nil says so instead of
    /// silently doing nothing.
    @MainActor static var shared: AppModel?

    deinit {
        if let flushObserver {
            NotificationCenter.default.removeObserver(flushObserver)
        }
    }

    // MARK: - Lifecycle

    func bootstrap() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        loadProfiles()
        reloadFromDisk()

        if sessions.isEmpty {
            // Always leave the user with something runnable.
            launch(SampleProfiles.integratedShell)
        }
    }

    func loadProfiles() {
        do {
            let loaded = try store.loadProfiles()
            if loaded.isEmpty {
                profiles = SampleProfiles.all()
                try store.saveProfiles(profiles)
            } else {
                profiles = loaded
            }
        } catch {
            profiles = SampleProfiles.all()
            errorMessage = "Could not read profiles: \(error.localizedDescription)"
        }
    }

    func reloadFromDisk() {
        do {
            let snapshots = try store.loadAll()
            let existing = Set(sessions.map(\.id))
            for snapshot in snapshots where !existing.contains(snapshot.id) {
                let restored = ShellSession.restore(from: snapshot, filesystem: filesystem)
                restored.status = .suspended
                sessions.append(restored)
            }
        } catch {
            errorMessage = "Could not restore sessions: \(error.localizedDescription)"
        }
    }

    func persist(_ session: ShellSession) {
        do {
            try store.save(session.snapshot())
        } catch {
            errorMessage = "Could not save session: \(error.localizedDescription)"
        }
    }

    func persistAllSessions() {
        for session in sessions { persist(session) }
        try? store.saveProfiles(profiles)
    }

    // MARK: - Sessions

    @discardableResult
    func launch(_ profile: Profile) -> ShellSession? {
        let launcher = ProfileLauncher(store: store, remoteTransport: remoteTransport)
        do {
            let session = try launcher.makeSession(
                for: profile,
                among: profiles,
                filesystem: filesystem,
                capabilities: capabilities
            )
            // Secrets are resolved from the Keychain only to be redacted out
            // of the transcript; a remote session also receives its resolved
            // SSH credential when `connection.identity` references a Keychain item.
            let secrets = KeychainStore.resolve(profile)
            if !secrets.isEmpty {
                session.redactor = SecretRedactor(secrets: secrets)
            }
            if profile.backend == .remote,
               let reference = profile.connection?.credentialRef ?? profile.connection?.identity,
               let secretID = KeychainStore.id(from: reference) {
                session.remoteCredential = try? KeychainStore.read(id: secretID)
            }
            sessions.insert(session, at: 0)
            selectedSessionID = session.id
            if let script = profile.startupScript, !script.isEmpty {
                session.run(script)
            }
            persist(session)
            return session
        } catch {
            errorMessage = "\(error)"
            return nil
        }
    }

    func close(_ session: ShellSession) {
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions.remove(at: index)
        }
        try? store.delete(session.id)
        if selectedSessionID == session.id {
            selectedSessionID = sessions.first?.id
        }
    }

    func session(with id: UUID?) -> ShellSession? {
        guard let id else { return nil }
        return sessions.first { $0.id == id }
    }

    var selectedSession: ShellSession? { session(with: selectedSessionID) }

    // MARK: - Intents and deep links

    /// Runs `command` in a new session, for the Siri intent.
    func runFromIntent(_ command: String) {
        let session = ShellSession(title: "Siri", filesystem: filesystem)
        sessions.insert(session, at: 0)
        selectedSessionID = session.id
        session.run(command)
        persist(session)
    }

    /// Launches the profile whose name matches, case-insensitively.
    func launchProfileFromIntent(named name: String) {
        if let profile = profiles.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            _ = launch(profile)
        } else {
            errorMessage = "No profile named '\(name)'."
        }
    }

    /// Handles a `toish://` URL. Returns false when it could not be parsed.
    @discardableResult
    func handle(url: URL) -> Bool {
        do {
            switch try DeepLink.parse(url) {
            case .run(let command):
                runFromIntent(command)
            case .profile(let id, let name):
                let profile = id.flatMap { wanted in profiles.first { $0.id == wanted } }
                    ?? name.flatMap { wanted in profiles.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame } }
                if let profile {
                    _ = launch(profile)
                } else {
                    errorMessage = "No matching profile."
                }
            case .importProfiles(let remote):
                // A shared document arrives as a local file URL; an https one
                // is fetched by the import itself.
                importProfiles(from: remote)
            case .openFile(let path):
                // The Files tab owns navigation; the path is only validated here.
                let resolved = PathResolver.absolute(path, cwd: filesystem.home, home: filesystem.home)
                if filesystem.exists(resolved) {
                    openFileRequest = resolved
                } else {
                    errorMessage = "No such file: \(path)"
                }
            case .terminal:
                break
            }
            return true
        } catch {
            errorMessage = "\(error)"
            return false
        }
    }

    /// Set by a `toish://file` link, read by the Files tab.
    @Published var openFileRequest: String?

    // MARK: - Profiles

    func save(_ profile: Profile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        do {
            try store.saveProfiles(profiles)
        } catch {
            errorMessage = "Could not save profiles: \(error.localizedDescription)"
        }
    }

    func delete(_ profile: Profile) {
        profiles.removeAll { $0.id == profile.id }
        try? store.saveProfiles(profiles)
    }

    func duplicate(_ profile: Profile) -> Profile {
        var copy = profile
        copy.id = UUID()
        copy.name = "\(profile.name) Copy"
        copy.isBuiltin = false
        save(copy)
        return copy
    }

    func importProfiles(from url: URL) {
        do {
            let data: Data
            if url.isFileURL {
                data = try Data(contentsOf: url)
            } else {
                data = try Network.HTTPClient().get(url.absoluteString).data
            }
            let imported = try store.importProfiles(from: data)
            for profile in imported {
                var fresh = profile
                fresh.id = UUID()
                fresh.isBuiltin = false
                if profiles.contains(where: { $0.name.caseInsensitiveCompare(fresh.name) == .orderedSame }) {
                    fresh.name += " (imported)"
                }
                profiles.append(fresh)
            }
            try store.saveProfiles(profiles)
        } catch {
            errorMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    func exportProfiles(_ selection: [Profile]) -> URL? {
        do {
            let data = try store.exportProfiles(selection.isEmpty ? profiles : selection)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("toish-profiles-\(Int(Date().timeIntervalSince1970)).json")
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            errorMessage = "Export failed: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - Shared documents

    /// A document opened from Files, received through the doc types the app
    /// declares. It is imported once, then forgotten so a relaunch does not
    /// import it again.
    @Published var pendingDocumentURL: URL?

    /// Called when the app is opened with a document (share sheet, Files, drag
    /// and drop). Only JSON is accepted, and only as profiles.
    func openDocument(at url: URL) {
        pendingDocumentURL = url
        importPendingDocument()
    }

    func importPendingDocument() {
        guard let url = pendingDocumentURL else { return }
        pendingDocumentURL = nil
        guard url.pathExtension.lowercased() == "json" else {
            errorMessage = "Only JSON profile documents can be imported."
            return
        }
        importProfiles(from: url)
    }
}
