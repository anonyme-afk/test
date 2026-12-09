import Foundation

/// One interactive terminal session.
///
/// A session owns its working directory, environment, scrollback and history.
/// It is the unit that survives app suspension: `SessionSnapshot` is written
/// whenever state changes and replayed when the app comes back.
public final class ShellSession: Identifiable {

    public enum Status: String, Codable, Sendable {
        case ready
        case running
        case suspended
        case terminated
    }

    public let id: UUID
    public var title: String
    public var status: Status = .ready
    public let filesystem: ShellFileSystem
    public let env: ShellEnvironment
    public var lastExitCode: Int32 = 0

    /// True once the session has run `exit`.
    ///
    /// The status code alone cannot carry this: `exit 0` is indistinguishable
    /// from a successful command. A caller that drives several lines (the CLI
    /// script runner, `source`) needs this flag to stop, or it keeps running
    /// the rest of the file after the user asked to leave.
    public private(set) var exitRequested = false

    /// Set by the UI to stop the command that is currently running.
    ///
    /// The interpreter polls it between stages and inside the recursive
    /// commands, so a pipeline stops promptly and a single long command stops
    /// at its next checkpoint. It is reset automatically at the start of every
    /// `run`, so a cancelled command does not poison the next one.
    public let cancellation = CancellationFlag()
    /// Cooperative job table: `cmd &` registers here, and `jobs`, `fg`, `bg`,
    /// `wait` read it. It exists for the lifetime of the session.
    public let jobs = JobTable()
    public private(set) var history: [String] = []
    public private(set) var transcript: [TranscriptEntry] = []
    public var profileID: UUID?
    public let createdAt: Date

    /// Optional remote execution binding set by `ProfileLauncher.makeRemoteSession`.
    /// When both are set, `run(_:onOutput:)` executes commands through the transport
    /// instead of the local interpreter.
    public var remoteTransport: RemoteTransport?
    public var remoteProfile: Profile?
    public var remoteCredential: String?

    /// Applied to every transcript entry before it is stored. Set at launch
    /// from the profile's resolved Keychain values so a secret echoed by a
    /// command never reaches the session file.
    public var redactor: SecretRedactor = .empty

    /// Hard cap so a long-running session cannot exhaust memory. Oldest
    /// entries are dropped first.
    public let transcriptLimit: Int

    private let interpreter = ShellInterpreter()
    let registry: CommandRegistry

    /// The listener of the run that is in progress, so a nested `run` (from
    /// `source` or `eval`) reports to the outer caller instead of dropping its
    /// output. Nil between commands.
    private var activeOutput: ((TranscriptEntry) -> Void)?
    private var substitutionDepth = 0

    public struct TranscriptEntry: Codable, Equatable, Sendable {
        public enum Stream: String, Codable, Sendable {
            case input
            case output
            case error
            case notice
        }
        public var stream: Stream
        public var text: String
        public var timestamp: Date

        public init(stream: Stream, text: String, timestamp: Date = Date()) {
            self.stream = stream
            self.text = text
            self.timestamp = timestamp
        }
    }

    public init(
        id: UUID = UUID(),
        title: String = "Terminal",
        filesystem: ShellFileSystem,
        environment: [String: String] = [:],
        registry: CommandRegistry = .standard(),
        transcriptLimit: Int = 5_000,
        profileID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.filesystem = filesystem
        self.registry = registry
        self.transcriptLimit = transcriptLimit
        self.profileID = profileID
        self.createdAt = Date()

        var env = environment
        env["HOME"] = filesystem.home
        env["PWD"] = filesystem.currentDirectory
        env["SHELL"] = "/integrated/toish"
        env["TERM"] = env["TERM"] ?? "xterm-256color"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["PATH"] = env["PATH"] ?? "/integrated/bin"
        self.env = ShellEnvironment(env)
    }

    /// Dictionary view of the session environment.
    public var environment: [String: String] {
        env.values
    }

    /// The prompt string, e.g. `~/Documents $ `.
    public var prompt: String {
        let cwd = filesystem.currentDirectory
        let shown: String
        if cwd == filesystem.home {
            shown = "~"
        } else if cwd.hasPrefix(filesystem.home + "/") {
            shown = "~" + cwd.dropFirst(filesystem.home.count)
        } else {
            shown = cwd
        }
        return "\(shown) $ "
    }

    /// Runs one command line. Output is appended to the transcript and
    /// forwarded to `onOutput` so a terminal view can render it live.
    @discardableResult
    public func run(_ line: String, onOutput: ((TranscriptEntry) -> Void)? = nil) -> Int32 {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return lastExitCode }

        // A fresh line always starts uncancelled, whatever the previous one did.
        cancellation.reset()

        // A nested run (`source`, `eval`) must report to the same listener as
        // the run that opened it. `source` used to call `session.run(line)`
        // with no listener, so everything the sourced script printed reached
        // the transcript but never the terminal or the CLI: `source f.sh`
        // looked like it did nothing. Reusing the outer listener fixes that
        // and still appends each entry exactly once.
        let effectiveOutput = onOutput ?? activeOutput
        let previousOutput = activeOutput
        activeOutput = effectiveOutput ?? previousOutput
        defer { activeOutput = previousOutput }

        history.append(trimmed)
        append(.init(stream: .input, text: prompt + trimmed + "\n"), onOutput: effectiveOutput)

        if let transport = remoteTransport, let profile = remoteProfile {
            return runRemoteLine(trimmed, profile: profile, transport: transport, onOutput: effectiveOutput)
        }

        let script: ShellScript
        do {
            script = try ShellParser.parse(
                line: trimmed,
                environment: env.values,
                home: filesystem.home,
                lastExitCode: lastExitCode,
                commandSubstituter: { [weak self] inner in
                    self?.evaluateSubstitution(inner) ?? ""
                }
            )
        } catch {
            append(.init(stream: .error, text: "\(error)\n"), onOutput: effectiveOutput)
            lastExitCode = 2
            return 2
        }

        status = .running
        let io = ShellIO(
            stdout: { [weak self] text in self?.append(.init(stream: .output, text: text), onOutput: effectiveOutput) },
            stderr: { [weak self] text in self?.append(.init(stream: .error, text: text), onOutput: effectiveOutput) }
        )

        let context = ShellContext(
            filesystem: filesystem,
            environment: env,
            io: io,
            commandRegistry: registry,
            session: self
        )
        context.cancellation = cancellation
        context.jobTable = jobs

        let code = interpreter.execute(script, in: context)
        env["PWD"] = filesystem.currentDirectory
        lastExitCode = context.requestedExit ?? code
        if context.requestedExit != nil {
            exitRequested = true
        }
        status = .ready
        return lastExitCode
    }

    private func evaluateSubstitution(_ commandLine: String) -> String {
        guard substitutionDepth < 16 else { return "" }
        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        substitutionDepth += 1
        defer { substitutionDepth -= 1 }

        guard let script = try? ShellParser.parse(
            line: trimmed,
            environment: env.values,
            home: filesystem.home,
            lastExitCode: lastExitCode,
            commandSubstituter: { [weak self] inner in
                self?.evaluateSubstitution(inner) ?? ""
            }
        ) else {
            return ""
        }

        let collected = ShellIO.capturing()
        let context = ShellContext(
            filesystem: filesystem,
            environment: env,
            io: collected.io,
            commandRegistry: registry,
            session: self
        )
        context.cancellation = cancellation
        context.jobTable = jobs
        let code = interpreter.execute(script, in: context)
        env["PWD"] = filesystem.currentDirectory
        lastExitCode = context.requestedExit ?? code
        return collected.output()
    }

    private func runRemoteLine(
        _ line: String,
        profile: Profile,
        transport: RemoteTransport,
        onOutput: ((TranscriptEntry) -> Void)?
    ) -> Int32 {
        if line == "exit" || line == "quit" {
            exitRequested = true
            lastExitCode = 0
            return 0
        }

        status = .running
        defer { status = .ready }

        do {
            var request = try ProfileLauncher.remoteRequest(for: profile)
            request.command = line
            let result = try ProfileLauncher.runSync(request, on: transport, credential: remoteCredential)
            if !result.stdout.isEmpty {
                append(.init(stream: .output, text: result.stdout), onOutput: onOutput)
            }
            if !result.stderr.isEmpty {
                append(.init(stream: .error, text: result.stderr), onOutput: onOutput)
            }
            lastExitCode = result.exitCode
            return result.exitCode
        } catch {
            let redacted = redactor.redact(String(describing: error))
            append(.init(stream: .error, text: redacted + "\n"), onOutput: onOutput)
            lastExitCode = 1
            return 1
        }
    }

    /// Asks the command that is currently running to stop at its next
    /// checkpoint. Safe to call from any thread; a no-op when nothing runs.
    public func cancel() {
        cancellation.cancel()
    }

    /// Adds a line that did not come from a command (a notice, a badge).
    public func note(_ text: String, onOutput: ((TranscriptEntry) -> Void)? = nil) {
        append(.init(stream: .notice, text: text + "\n"), onOutput: onOutput)
    }

    // MARK: - Completion

    /// Tab completion for the terminal input.
    ///
    /// The first word completes command names; later words complete paths
    /// relative to the working directory. Returned strings are complete
    /// replacements for the current word, already carrying their directory
    /// prefix, so the caller only has to swap the last word in.
    public func completions(for input: String) -> [String] {
        let isCommandPosition = !input.contains(" ") || input.hasSuffix(" ")
        let words = input.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let fragment = words.last ?? ""

        if isCommandPosition {
            guard !fragment.isEmpty else { return [] }
            return registry.names()
                .filter { $0.hasPrefix(fragment) }
                .sorted()
        }

        guard !fragment.isEmpty else {
            return (try? filesystem.list(".").map(\.name)) ?? []
        }

        let directory: String
        let prefix: String
        if let slash = fragment.lastIndex(of: "/") {
            directory = String(fragment[fragment.startIndex...slash])
            prefix = String(fragment[fragment.index(after: slash)...])
        } else {
            directory = "."
            prefix = fragment
        }

        guard let entries = try? filesystem.list(directory) else { return [] }
        return entries
            .filter { $0.name.hasPrefix(prefix) }
            .map { entry in
                let suffix = entry.kind.isDirectory ? "/" : ""
                if directory == "." {
                    return entry.name + suffix
                }
                return directory + entry.name + suffix
            }
            .sorted()
    }

    private func append(_ entry: TranscriptEntry, onOutput: ((TranscriptEntry) -> Void)?) {
        var redacted = entry
        if !redactor.isEmpty {
            redacted.text = redactor.redact(entry.text)
        }
        transcript.append(redacted)
        if transcript.count > transcriptLimit {
            transcript.removeFirst(transcript.count - transcriptLimit)
        }
        onOutput?(redacted)
    }

    /// Everything written so far, as one string. Used for exports and tests.
    public func fullTranscript() -> String {
        transcript.map(\.text).joined()
    }

    public func snapshot() -> SessionSnapshot {
        SessionSnapshot(
            id: id,
            title: title,
            status: status,
            lastExitCode: lastExitCode,
            currentDirectory: filesystem.currentDirectory,
            environment: env.values,
            history: history,
            transcript: transcript,
            profileID: profileID,
            createdAt: createdAt,
            savedAt: Date()
        )
    }

    /// Rebuilds a session from a snapshot. The filesystem is re-created by the
    /// caller, since the snapshot never stores file contents.
    public static func restore(
        from snapshot: SessionSnapshot,
        filesystem: ShellFileSystem,
        registry: CommandRegistry = .standard()
    ) -> ShellSession {
        let session = ShellSession(
            id: snapshot.id,
            title: snapshot.title,
            filesystem: filesystem,
            environment: snapshot.environment,
            registry: registry,
            profileID: snapshot.profileID
        )
        session.history = snapshot.history
        session.transcript = snapshot.transcript
        session.lastExitCode = snapshot.lastExitCode
        session.status = .suspended
        if filesystem.exists(snapshot.currentDirectory) {
            try? filesystem.changeDirectory(to: snapshot.currentDirectory)
        }
        return session
    }
}

/// The on-disk form of a session.
public struct SessionSnapshot: Codable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var status: ShellSession.Status
    public var lastExitCode: Int32
    public var currentDirectory: String
    public var environment: [String: String]
    public var history: [String]
    public var transcript: [ShellSession.TranscriptEntry]
    public var profileID: UUID?
    public var createdAt: Date
    public var savedAt: Date

    public init(
        id: UUID,
        title: String,
        status: ShellSession.Status,
        lastExitCode: Int32,
        currentDirectory: String,
        environment: [String: String],
        history: [String],
        transcript: [ShellSession.TranscriptEntry],
        profileID: UUID?,
        createdAt: Date,
        savedAt: Date
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.lastExitCode = lastExitCode
        self.currentDirectory = currentDirectory
        self.environment = environment
        self.history = history
        self.transcript = transcript
        self.profileID = profileID
        self.createdAt = createdAt
        self.savedAt = savedAt
    }
}

/// Reads and writes sessions and profiles as JSON files.
///
/// Every write is atomic (temporary file then replace) so a suspension in the
/// middle of a save cannot corrupt the previous good state.
public final class SessionStore {

    public let directory: String
    private let fileManager = FileManager.default

    public init(directory: String) {
        // `expandTilde` rather than `NSString.expandingTildeInPath`: the latter
        // behaves differently on Apple and corelibs Foundation, and a store
        // that silently keeps a `~` in its path writes to the wrong place.
        self.directory = PathResolver.normalize(
            PathResolver.expandTilde(directory, home: NSHomeDirectory())
        )
        try? fileManager.createDirectory(atPath: self.directory, withIntermediateDirectories: true)
    }

    private var sessionsDirectory: String { PathResolver.join(directory, "sessions") }
    private var profilesFile: String { PathResolver.join(directory, "profiles.json") }

    public func save(_ snapshot: SessionSnapshot) throws {
        try fileManager.createDirectory(atPath: sessionsDirectory, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: PathResolver.join(sessionsDirectory, "\(snapshot.id.uuidString).json"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
    }

    public func loadAll() throws -> [SessionSnapshot] {
        guard fileManager.fileExists(atPath: sessionsDirectory) else { return [] }
        let names = try fileManager.contentsOfDirectory(atPath: sessionsDirectory)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return names
            .filter { $0.hasSuffix(".json") }
            .compactMap { name in
                let path = PathResolver.join(sessionsDirectory, name)
                guard let data = fileManager.contents(atPath: path) else { return nil }
                return try? decoder.decode(SessionSnapshot.self, from: data)
            }
            .sorted { $0.savedAt > $1.savedAt }
    }

    public func delete(_ id: UUID) throws {
        let path = PathResolver.join(sessionsDirectory, "\(id.uuidString).json")
        if fileManager.fileExists(atPath: path) {
            try fileManager.removeItem(atPath: path)
        }
    }

    public func saveProfiles(_ profiles: [Profile]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profiles)
        try data.write(to: URL(fileURLWithPath: profilesFile), options: .atomic)
    }

    public func loadProfiles() throws -> [Profile] {
        guard fileManager.fileExists(atPath: profilesFile) else { return [] }
        let data = try Data(contentsOf: URL(fileURLWithPath: profilesFile))
        return try JSONDecoder().decode([Profile].self, from: data)
    }

    /// Imports a profile from a standalone JSON document. Accepts either one
    /// object or an array.
    public func importProfiles(from data: Data) throws -> [Profile] {
        let decoder = JSONDecoder()
        if let list = try? decoder.decode([Profile].self, from: data) {
            return list
        }
        return [try decoder.decode(Profile.self, from: data)]
    }

    public func exportProfiles(_ profiles: [Profile]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(profiles)
    }
}
