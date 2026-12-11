import Foundation

/// Commands typed but not yet run, kept across a suspension.
///
/// iOS freezes the app whenever it leaves the foreground, often with a queue of
/// lines still waiting behind the running command. A terminal that forgets them
/// loses the user's input silently, so the queue is written to disk next to the
/// session and restored on relaunch.
///
/// It is a plain JSON file, written atomically like every other persisted
/// state in this project: a suspension in the middle of a save must leave the
/// previous good queue, never a truncated one.
public struct CommandQueue: Codable, Equatable, Sendable {

    /// The lines, oldest first. The first one is what runs next.
    public var lines: [String]
    /// When the queue was last written, so a stale file can be recognised.
    public var savedAt: Date

    public init(lines: [String] = [], savedAt: Date = Date()) {
        self.lines = lines
        self.savedAt = savedAt
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// Adds a line, ignoring blank input the way the shell does.
    public mutating func push(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lines.append(trimmed)
    }

    /// Takes the next line to run.
    public mutating func pop() -> String? {
        guard !lines.isEmpty else { return nil }
        return lines.removeFirst()
    }

    /// Drops everything not yet started, for a Stop that the user asked for.
    public mutating func clear() {
        lines.removeAll()
    }

    /// Drops the running line only: a Stop while one command executes must
    /// not throw away the lines queued behind it unless the user says so.
    public mutating func dropFirst() {
        if !lines.isEmpty { lines.removeFirst() }
    }
}

/// Where a session's pending commands live between launches.
public final class CommandQueueStore {

    public let directory: String
    private let fileManager = FileManager.default

    public init(directory: String) {
        self.directory = PathResolver.normalize(
            PathResolver.expandTilde(directory, home: NSHomeDirectory())
        )
        try? fileManager.createDirectory(atPath: self.directory, withIntermediateDirectories: true)
    }

    private func path(for sessionID: UUID) -> String {
        PathResolver.join(directory, "\(sessionID.uuidString).queue.json")
    }

    public func save(_ queue: CommandQueue, for sessionID: UUID) {
        guard let data = try? JSONEncoder().encode(queue) else { return }
        // `.atomic` writes a temporary file and replaces: a kill mid-write
        // leaves the previous queue intact.
        try? data.write(to: URL(fileURLWithPath: path(for: sessionID)), options: .atomic)
    }

    public func load(for sessionID: UUID) -> CommandQueue? {
        guard let data = fileManager.contents(atPath: path(for: sessionID)) else { return nil }
        return try? JSONDecoder().decode(CommandQueue.self, from: data)
    }

    public func delete(for sessionID: UUID) {
        try? fileManager.removeItem(atPath: path(for: sessionID))
    }
}
