import Foundation

/// Errors every shell filesystem raises, so builtins can map them to the
/// usual messages without caring which implementation is in use.
public enum ShellFileSystemError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case notADirectory(String)
    case isADirectory(String)
    case alreadyExists(String)
    case directoryNotEmpty(String)
    case permissionDenied(String)
    case outsideSandbox(String)
    case io(String)

    public var description: String {
        switch self {
        case .notFound(let p): return "\(p): no such file or directory"
        case .notADirectory(let p): return "\(p): not a directory"
        case .isADirectory(let p): return "\(p): is a directory"
        case .alreadyExists(let p): return "\(p): file exists"
        case .directoryNotEmpty(let p): return "\(p): directory not empty"
        case .permissionDenied(let p): return "\(p): permission denied"
        case .outsideSandbox(let p): return "\(p): outside the sandbox"
        case .io(let message): return message
        }
    }
}

public struct FileEntry: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case file
        case directory
        case symlink
        case other

        public var isDirectory: Bool {
            if case .directory = self { return true }
            return false
        }
    }

    public var name: String
    public var path: String

    /// SwiftUI's `.sheet(item:)` needs an identity. The absolute path is the
    /// only stable one: two entries in different folders can share a name.
    public var id: String { path }
    public var kind: Kind
    public var size: Int
    /// Seconds since the Unix epoch.
    public var modified: TimeInterval

    public init(name: String, path: String, kind: Kind, size: Int = 0, modified: TimeInterval = 0) {
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
    }
}

/// The filesystem surface the shell needs. Implementations decide whether
/// "files" are real (the app sandbox) or virtual (in-memory, tests, a future
/// remote backend).
public protocol ShellFileSystem: AnyObject {
    /// The top of the tree this filesystem may touch. The UI uses it to stop
    /// navigation at the boundary instead of relying on an error.
    var root: String { get }
    var home: String { get }
    var currentDirectory: String { get }

    func changeDirectory(to path: String) throws
    func list(_ path: String) throws -> [FileEntry]
    func read(_ path: String) throws -> Data
    func write(_ path: String, data: Data) throws
    func append(_ path: String, data: Data) throws
    func createDirectory(_ path: String) throws
    func remove(_ path: String, recursive: Bool) throws
    func exists(_ path: String) -> Bool
    func isDirectory(_ path: String) -> Bool
    func stat(_ path: String) throws -> FileEntry
    func move(_ source: String, to destination: String) throws
    func copyFile(_ source: String, to destination: String) throws
    func createFile(_ path: String) throws
}

// MARK: - In-memory implementation

/// A complete filesystem held in memory. Used by the unit tests and by the
/// "vanilla" demo profile, so the terminal is useful before the user grants
/// access to any real folder.
public final class InMemoryFileSystem: ShellFileSystem {

    private enum Node {
        case file(Data, modified: TimeInterval)
        case directory(modified: TimeInterval)
    }

    private var nodes: [String: Node] = [:]
    public let root = "/"
    public let home: String
    public private(set) var currentDirectory: String

    public init(home: String = "/home/user") {
        self.home = home
        self.currentDirectory = home
        nodes["/"] = .directory(modified: Date().timeIntervalSince1970)
        nodes[home] = .directory(modified: Date().timeIntervalSince1970)
        try? createDirectory("\(home)/Documents")
    }

    private func resolve(_ path: String) throws -> String {
        let absolute = PathResolver.absolute(path, cwd: currentDirectory, home: home)
        guard PathResolver.isInside(absolute, root: "/") else {
            throw ShellFileSystemError.outsideSandbox(path)
        }
        return absolute
    }

    private func requireNode(_ path: String) throws -> Node {
        guard let node = nodes[path] else { throw ShellFileSystemError.notFound(path) }
        return node
    }

    public func changeDirectory(to path: String) throws {
        let target = try resolve(path)
        switch try requireNode(target) {
        case .directory:
            currentDirectory = target
        case .file:
            throw ShellFileSystemError.notADirectory(path)
        }
    }

    public func list(_ path: String) throws -> [FileEntry] {
        let target = try resolve(path)
        guard case .directory = try requireNode(target) else {
            throw ShellFileSystemError.notADirectory(path)
        }
        let prefix = target == "/" ? "/" : target + "/"
        var entries: [FileEntry] = []
        for (nodePath, node) in nodes where nodePath != target && nodePath.hasPrefix(prefix) {
            let remainder = String(nodePath.dropFirst(prefix.count))
            guard !remainder.contains("/"), !remainder.isEmpty else { continue }
            switch node {
            case .file(let data, let modified):
                entries.append(FileEntry(name: remainder, path: nodePath, kind: .file, size: data.count, modified: modified))
            case .directory(let modified):
                entries.append(FileEntry(name: remainder, path: nodePath, kind: .directory, size: 0, modified: modified))
            }
        }
        return entries.sorted { $0.name < $1.name }
    }

    public func read(_ path: String) throws -> Data {
        let target = try resolve(path)
        switch try requireNode(target) {
        case .file(let data, _): return data
        case .directory: throw ShellFileSystemError.isADirectory(path)
        }
    }

    public func write(_ path: String, data: Data) throws {
        let target = try resolve(path)
        let parent = PathResolver.parent(of: target)
        guard case .directory = try requireNode(parent) else {
            throw ShellFileSystemError.notADirectory(parent)
        }
        nodes[target] = .file(data, modified: Date().timeIntervalSince1970)
    }

    public func append(_ path: String, data: Data) throws {
        let target = try resolve(path)
        if case .file(let existing, _) = try? requireNode(target) {
            nodes[target] = .file(existing + data, modified: Date().timeIntervalSince1970)
        } else {
            try write(path, data: data)
        }
    }

    public func createDirectory(_ path: String) throws {
        let target = try resolve(path)
        var ancestors: [String] = []
        var cursor = target
        while cursor != "/" && nodes[cursor] == nil {
            ancestors.append(cursor)
            cursor = PathResolver.parent(of: cursor)
        }
        if let existing = nodes[cursor], case .file = existing {
            throw ShellFileSystemError.notADirectory(cursor)
        }
        for directory in ancestors.reversed() {
            nodes[directory] = .directory(modified: Date().timeIntervalSince1970)
        }
    }

    public func remove(_ path: String, recursive: Bool) throws {
        let target = try resolve(path)
        guard target != "/" && target != home else {
            throw ShellFileSystemError.permissionDenied(path)
        }
        switch try requireNode(target) {
        case .directory:
            let prefix = target + "/"
            let children = nodes.keys.filter { $0.hasPrefix(prefix) }
            if !children.isEmpty && !recursive {
                throw ShellFileSystemError.directoryNotEmpty(path)
            }
            for child in children { nodes.removeValue(forKey: child) }
            nodes.removeValue(forKey: target)
        case .file:
            nodes.removeValue(forKey: target)
        }
        if currentDirectory == target || currentDirectory.hasPrefix(target + "/") {
            currentDirectory = home
        }
    }

    public func exists(_ path: String) -> Bool {
        guard let target = try? resolve(path) else { return false }
        return nodes[target] != nil
    }

    public func isDirectory(_ path: String) -> Bool {
        guard let target = try? resolve(path), let node = nodes[target] else { return false }
        if case .directory = node { return true }
        return false
    }

    public func stat(_ path: String) throws -> FileEntry {
        let target = try resolve(path)
        let node = try requireNode(target)
        let name = PathResolver.lastComponent(of: target)
        switch node {
        case .file(let data, let modified):
            return FileEntry(name: name, path: target, kind: .file, size: data.count, modified: modified)
        case .directory(let modified):
            return FileEntry(name: name, path: target, kind: .directory, size: 0, modified: modified)
        }
    }

    public func move(_ source: String, to destination: String) throws {
        let from = try resolve(source)
        var to = try resolve(destination)
        if isDirectory(to) {
            to = PathResolver.join(to, PathResolver.lastComponent(of: from))
        }
        guard case .file(let data, let modified) = try requireNode(from) else {
            throw ShellFileSystemError.isADirectory(source)
        }
        nodes.removeValue(forKey: from)
        nodes[to] = .file(data, modified: modified)
    }

    public func copyFile(_ source: String, to destination: String) throws {
        let from = try resolve(source)
        var to = try resolve(destination)
        guard case .file(let data, _) = try requireNode(from) else {
            throw ShellFileSystemError.isADirectory(source)
        }
        if isDirectory(to) {
            to = PathResolver.join(to, PathResolver.lastComponent(of: from))
        }
        nodes[to] = .file(data, modified: Date().timeIntervalSince1970)
    }

    public func createFile(_ path: String) throws {
        let target = try resolve(path)
        if nodes[target] == nil {
            nodes[target] = .file(Data(), modified: Date().timeIntervalSince1970)
        }
    }
}

// MARK: - Sandboxed local implementation

/// A real filesystem, restricted to `root`. On iOS the root is the app's
/// Documents directory; on macOS the CLI points it at the user's home. Every
/// path is checked with `PathResolver.isInside` so a command can never reach
/// outside the sandbox, which mirrors the constraint iOS actually imposes.
public final class LocalFileSystem: ShellFileSystem {

    private let fileManager = FileManager.default
    public let root: String
    public let home: String
    public private(set) var currentDirectory: String

    public init(root: String, home: String? = nil) {
        let normalizedRoot = PathResolver.normalize(
            PathResolver.expandTilde(root, home: NSHomeDirectory())
        )
        let resolvedHome = PathResolver.normalize(home ?? normalizedRoot)
        let finalHome = PathResolver.isInside(resolvedHome, root: normalizedRoot) ? resolvedHome : normalizedRoot
        self.root = normalizedRoot
        self.home = finalHome
        self.currentDirectory = finalHome
        try? fileManager.createDirectory(atPath: normalizedRoot, withIntermediateDirectories: true)
    }

    private func resolve(_ path: String) throws -> String {
        let absolute = PathResolver.absolute(path, cwd: currentDirectory, home: home)
        guard PathResolver.isInside(absolute, root: root) else {
            throw ShellFileSystemError.outsideSandbox(path)
        }
        return absolute
    }

    public func changeDirectory(to path: String) throws {
        let target = try resolve(path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: target, isDirectory: &isDirectory) else {
            throw ShellFileSystemError.notFound(path)
        }
        guard isDirectory.boolValue else {
            throw ShellFileSystemError.notADirectory(path)
        }
        currentDirectory = target
    }

    public func list(_ path: String) throws -> [FileEntry] {
        let target = try resolve(path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: target, isDirectory: &isDirectory) else {
            throw ShellFileSystemError.notFound(path)
        }
        guard isDirectory.boolValue else {
            throw ShellFileSystemError.notADirectory(path)
        }
        let names = try fileManager.contentsOfDirectory(atPath: target)
        return try names.map { name in
            try stat(PathResolver.join(target, name))
        }.sorted { $0.name < $1.name }
    }

    public func read(_ path: String) throws -> Data {
        let target = try resolve(path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: target, isDirectory: &isDirectory) else {
            throw ShellFileSystemError.notFound(path)
        }
        guard !isDirectory.boolValue else {
            throw ShellFileSystemError.isADirectory(path)
        }
        do {
            return try Data(contentsOf: URL(fileURLWithPath: target))
        } catch {
            throw ShellFileSystemError.io("\(path): \(error.localizedDescription)")
        }
    }

    public func write(_ path: String, data: Data) throws {
        let target = try resolve(path)
        do {
            try data.write(to: URL(fileURLWithPath: target), options: .atomic)
        } catch {
            throw ShellFileSystemError.io("\(path): \(error.localizedDescription)")
        }
    }

    public func append(_ path: String, data: Data) throws {
        let target = try resolve(path)
        if fileManager.fileExists(atPath: target) {
            guard let handle = FileHandle(forWritingAtPath: target) else {
                throw ShellFileSystemError.io("\(path): cannot open for writing")
            }
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(data)
        } else {
            try write(path, data: data)
        }
    }

    public func createDirectory(_ path: String) throws {
        let target = try resolve(path)
        do {
            try fileManager.createDirectory(atPath: target, withIntermediateDirectories: true)
        } catch {
            throw ShellFileSystemError.io("\(path): \(error.localizedDescription)")
        }
    }

    public func remove(_ path: String, recursive: Bool) throws {
        let target = try resolve(path)
        guard target != root && target != "/" else {
            throw ShellFileSystemError.permissionDenied(path)
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: target, isDirectory: &isDirectory) else {
            throw ShellFileSystemError.notFound(path)
        }
        if isDirectory.boolValue && !recursive {
            let children = try fileManager.contentsOfDirectory(atPath: target)
            if !children.isEmpty {
                throw ShellFileSystemError.directoryNotEmpty(path)
            }
        }
        do {
            try fileManager.removeItem(atPath: target)
        } catch {
            throw ShellFileSystemError.io("\(path): \(error.localizedDescription)")
        }
        if currentDirectory == target || currentDirectory.hasPrefix(target + "/") {
            currentDirectory = home
        }
    }

    public func exists(_ path: String) -> Bool {
        guard let target = try? resolve(path) else { return false }
        return fileManager.fileExists(atPath: target)
    }

    public func isDirectory(_ path: String) -> Bool {
        guard let target = try? resolve(path) else { return false }
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: target, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public func stat(_ path: String) throws -> FileEntry {
        let target = try resolve(path)
        guard fileManager.fileExists(atPath: target) else {
            throw ShellFileSystemError.notFound(path)
        }
        let attributes = try fileManager.attributesOfItem(atPath: target)
        let type = attributes[.type] as? FileAttributeType
        let kind: FileEntry.Kind
        switch type {
        case .typeDirectory: kind = .directory
        case .typeSymbolicLink: kind = .symlink
        case .typeRegular: kind = .file
        default: kind = .other
        }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return FileEntry(
            name: PathResolver.lastComponent(of: target),
            path: target,
            kind: kind,
            size: size,
            modified: modified
        )
    }

    public func move(_ source: String, to destination: String) throws {
        let from = try resolve(source)
        var to = try resolve(destination)
        guard fileManager.fileExists(atPath: from) else { throw ShellFileSystemError.notFound(source) }
        if isDirectory(to) {
            to = PathResolver.join(to, PathResolver.lastComponent(of: from))
        }
        do {
            try fileManager.moveItem(atPath: from, toPath: to)
        } catch {
            throw ShellFileSystemError.io("\(source): \(error.localizedDescription)")
        }
    }

    public func copyFile(_ source: String, to destination: String) throws {
        let from = try resolve(source)
        var to = try resolve(destination)
        guard fileManager.fileExists(atPath: from) else { throw ShellFileSystemError.notFound(source) }
        if isDirectory(to) {
            to = PathResolver.join(to, PathResolver.lastComponent(of: from))
        }
        do {
            try fileManager.copyItem(atPath: from, toPath: to)
        } catch {
            throw ShellFileSystemError.io("\(source): \(error.localizedDescription)")
        }
    }

    public func createFile(_ path: String) throws {
        let target = try resolve(path)
        guard !fileManager.fileExists(atPath: target) else { return }
        fileManager.createFile(atPath: target, contents: Data())
    }
}
