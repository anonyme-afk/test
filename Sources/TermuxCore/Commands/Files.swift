import Foundation

/// File-oriented commands. All of them go through `ShellFileSystem`, so they
/// behave identically against the in-memory filesystem and the sandbox.
public enum Files {

    public static var all: [AnyShellCommand] {
        [pwd, cd, ls, cat, mkdir, rm, cp, mv, touch, stat, find, du, tree]
    }

    // MARK: pwd

    public static let pwd = AnyShellCommand(
        name: "pwd",
        summary: "Print the current working directory."
    ) { context, _ in
        context.io.stdout(context.cwd + "\n")
        return 0
    }

    // MARK: cd

    public static let cd = AnyShellCommand(
        name: "cd",
        summary: "Change the working directory.",
        usage: "[directory]"
    ) { context, args in
        let target = args.first ?? context.home
        if target == "-" {
            let previous = context.environment["OLDPWD"] ?? context.home
            do {
                try context.filesystem.changeDirectory(to: previous)
                context.environment["OLDPWD"] = context.cwd
                context.environment["PWD"] = context.filesystem.currentDirectory
                context.io.stdout(context.cwd + "\n")
                return 0
            } catch let error as ShellFileSystemError {
                return Builtins.Helpers.fail(context, "cd: \(error.description)")
            } catch {
                return Builtins.Helpers.fail(context, "cd: \(target): \(error)")
            }
        }
        do {
            let previous = context.cwd
            try context.filesystem.changeDirectory(to: target)
            context.environment["OLDPWD"] = previous
            context.environment["PWD"] = context.filesystem.currentDirectory
            return 0
        } catch let error as ShellFileSystemError {
            return Builtins.Helpers.fail(context, "cd: \(error.description)")
        } catch {
            return Builtins.Helpers.fail(context, "cd: \(target): \(error)")
        }
    }

    // MARK: ls

    public static let ls = AnyShellCommand(
        name: "ls",
        summary: "List directory contents.",
        usage: "[-l] [-a] [-h] [path...]"
    ) { context, args in
        var showAll = false
        var long = false
        var human = false
        var paths: [String] = []

        for argument in args {
            if argument.hasPrefix("-") && argument.count > 1 {
                for flag in argument.dropFirst() {
                    switch flag {
                    case "a": showAll = true
                    case "l": long = true
                    case "h": human = true
                    default:
                        return Builtins.Helpers.usage(context, "ls", "[-l] [-a] [-h] [path...]")
                    }
                }
            } else {
                paths.append(argument)
            }
        }

        if paths.isEmpty { paths = ["."] }
        var status: Int32 = 0

        for (index, path) in paths.enumerated() {
            let isDirectory = context.filesystem.isDirectory(path)
            if paths.count > 1 {
                if index > 0 { context.io.stdout("\n") }
                context.io.stdout(path + ":\n")
            }
            if !isDirectory {
                context.io.stdout(PathResolver.lastComponent(of: context.resolve(path)) + "\n")
                continue
            }
            do {
                var entries = try context.filesystem.list(path)
                if !showAll {
                    entries = entries.filter { !PathResolver.isHidden($0.name) }
                }
                if entries.isEmpty && !long {
                    continue
                }
                for entry in entries {
                    if long {
                        context.io.stdout(formatLong(entry, human: human) + "\n")
                    } else {
                        var name = entry.name
                        if entry.kind.isDirectory { name += "/" }
                        context.io.stdout(name + "\n")
                    }
                }
            } catch let error as ShellFileSystemError {
                status = 1
                context.io.stderr("ls: \(error.description)\n")
            } catch {
                status = 1
                context.io.stderr("ls: \(path): \(error)\n")
            }
        }
        return status
    }

    private static func formatLong(_ entry: FileEntry, human: Bool) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d HH:mm"
        let date = Date(timeIntervalSince1970: entry.modified)
        let mode: String
        switch entry.kind {
        case .directory: mode = "drwxr-xr-x"
        case .file: mode = "-rw-r--r--"
        case .symlink: mode = "lrwxr-xr-x"
        case .other: mode = "----------"
        }
        let size = human ? ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file) : "\(entry.size)"
        // String(format:) with %@ on a Swift String is not portable to
        // swift-corelibs-foundation, so the columns are built by hand.
        let paddedSize = String(repeating: " ", count: max(1, 8 - size.count)) + size
        return "\(mode) \(paddedSize) \(formatter.string(from: date)) \(entry.name)"
    }

    // MARK: cat

    public static let cat = AnyShellCommand(
        name: "cat",
        summary: "Print files, or stdin when no file is given.",
        usage: "[-n] [file...]"
    ) { context, args in
        var numbered = false
        var files: [String] = []
        for argument in args {
            if argument == "-n" { numbered = true } else { files.append(argument) }
        }

        var status: Int32 = 0
        var lineNumber = 1

        func emit(_ text: String) {
            if numbered {
                for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                    if line.isEmpty && text.hasSuffix("\n") { continue }
                    context.io.stdout("\(lineNumber)\t\(line)\n")
                    lineNumber += 1
                }
            } else {
                context.io.stdout(text)
            }
        }

        if files.isEmpty {
            emit(Builtins.Helpers.readAllStdin(context))
            return 0
        }

        for file in files {
            do {
                let data = try context.filesystem.read(file)
                emit(String(decoding: data, as: UTF8.self))
            } catch let error as ShellFileSystemError {
                status = 1
                context.io.stderr("cat: \(error.description)\n")
            } catch {
                status = 1
                context.io.stderr("cat: \(file): \(error)\n")
            }
        }
        return status
    }

    // MARK: mkdir

    public static let mkdir = AnyShellCommand(
        name: "mkdir",
        summary: "Create directories.",
        usage: "[-p] directory..."
    ) { context, args in
        let recursive = args.contains("-p")
        let targets = args.filter { $0 != "-p" }
        guard !targets.isEmpty else {
            return Builtins.Helpers.usage(context, "mkdir", "[-p] directory...")
        }
        var status: Int32 = 0
        for target in targets {
            do {
                if context.filesystem.exists(target) && !recursive {
                    status = 1
                    context.io.stderr("mkdir: \(target): File exists\n")
                    continue
                }
                try context.filesystem.createDirectory(target)
            } catch let error as ShellFileSystemError {
                status = 1
                context.io.stderr("mkdir: \(error.description)\n")
            } catch {
                status = 1
                context.io.stderr("mkdir: \(target): \(error)\n")
            }
        }
        return status
    }

    // MARK: rm

    public static let rm = AnyShellCommand(
        name: "rm",
        summary: "Remove files or directories.",
        usage: "[-r] [-f] path..."
    ) { context, args in
        let recursive = args.contains("-r") || args.contains("-rf") || args.contains("-fr") || args.contains("-R")
        let force = args.contains("-f") || args.contains("-rf") || args.contains("-fr")
        let targets = args.filter { !$0.hasPrefix("-") }

        guard !targets.isEmpty else {
            if force { return 0 }
            return Builtins.Helpers.usage(context, "rm", "[-r] [-f] path...")
        }

        var status: Int32 = 0
        for target in targets {
            do {
                try context.filesystem.remove(target, recursive: recursive)
            } catch ShellFileSystemError.notFound(let path) {
                if !force {
                    status = 1
                    context.io.stderr("rm: \(path): No such file or directory\n")
                }
            } catch let error as ShellFileSystemError {
                status = 1
                context.io.stderr("rm: \(error.description)\n")
            } catch {
                status = 1
                context.io.stderr("rm: \(target): \(error)\n")
            }
        }
        return status
    }

    // MARK: cp

    public static let cp = AnyShellCommand(
        name: "cp",
        summary: "Copy a file.",
        usage: "source destination"
    ) { context, args in
        guard args.count == 2 else {
            return Builtins.Helpers.usage(context, "cp", "source destination")
        }
        do {
            try context.filesystem.copyFile(args[0], to: args[1])
            return 0
        } catch let error as ShellFileSystemError {
            return Builtins.Helpers.fail(context, "cp: \(error.description)")
        } catch {
            return Builtins.Helpers.fail(context, "cp: \(args[0]): \(error)")
        }
    }

    // MARK: mv

    public static let mv = AnyShellCommand(
        name: "mv",
        summary: "Move or rename a file.",
        usage: "source destination"
    ) { context, args in
        guard args.count == 2 else {
            return Builtins.Helpers.usage(context, "mv", "source destination")
        }
        do {
            try context.filesystem.move(args[0], to: args[1])
            return 0
        } catch let error as ShellFileSystemError {
            return Builtins.Helpers.fail(context, "mv: \(error.description)")
        } catch {
            return Builtins.Helpers.fail(context, "mv: \(args[0]): \(error)")
        }
    }

    // MARK: touch

    public static let touch = AnyShellCommand(
        name: "touch",
        summary: "Create empty files.",
        usage: "file..."
    ) { context, args in
        guard !args.isEmpty else {
            return Builtins.Helpers.usage(context, "touch", "file...")
        }
        var status: Int32 = 0
        for target in args {
            do {
                if !context.filesystem.exists(target) {
                    try context.filesystem.createFile(target)
                } else {
                    // Rewriting the same content refreshes the timestamp on
                    // both filesystem implementations.
                    let data = try context.filesystem.read(target)
                    try context.filesystem.write(target, data: data)
                }
            } catch let error as ShellFileSystemError {
                status = 1
                context.io.stderr("touch: \(error.description)\n")
            } catch {
                status = 1
                context.io.stderr("touch: \(target): \(error)\n")
            }
        }
        return status
    }

    // MARK: stat

    public static let stat = AnyShellCommand(
        name: "stat",
        summary: "Show file metadata.",
        usage: "path..."
    ) { context, args in
        guard !args.isEmpty else {
            return Builtins.Helpers.usage(context, "stat", "path...")
        }
        var status: Int32 = 0
        for target in args {
            do {
                let entry = try context.filesystem.stat(target)
                let kind: String
                switch entry.kind {
                case .file: kind = "regular file"
                case .directory: kind = "directory"
                case .symlink: kind = "symbolic link"
                case .other: kind = "other"
                }
                let date = Date(timeIntervalSince1970: entry.modified)
                let formatter = ISO8601DateFormatter()
                context.io.stdout("""
                File: \(entry.path)
                Type: \(kind)
                Size: \(entry.size) bytes
                Modified: \(formatter.string(from: date))

                """)
            } catch let error as ShellFileSystemError {
                status = 1
                context.io.stderr("stat: \(error.description)\n")
            } catch {
                status = 1
                context.io.stderr("stat: \(target): \(error)\n")
            }
        }
        return status
    }

    // MARK: find

    public static let find = AnyShellCommand(
        name: "find",
        summary: "Walk a directory tree and print matching paths.",
        usage: "[path] [-name pattern] [-type f|d]"
    ) { context, args in
        var root = "."
        var namePattern: String?
        var typeFilter: Character?

        var index = 0
        while index < args.count {
            switch args[index] {
            case "-name":
                index += 1
                if index < args.count { namePattern = args[index] }
            case "-type":
                index += 1
                if index < args.count { typeFilter = args[index].first }
            default:
                if !args[index].hasPrefix("-") { root = args[index] }
            }
            index += 1
        }

        var status: Int32 = 0

        func matches(_ entry: FileEntry) -> Bool {
            if let pattern = namePattern, !glob(pattern, entry.name) { return false }
            if let filter = typeFilter {
                switch filter {
                case "f" where !entry.kind.isDirectory: break
                case "d" where entry.kind.isDirectory: break
                default: return false
                }
            }
            return true
        }

        func walk(_ path: String, depth: Int) {
            do {
                let entry = try context.filesystem.stat(path)
                if matches(entry) {
                    context.io.stdout(context.resolve(path) + "\n")
                }
                guard entry.kind.isDirectory, depth < 32 else { return }
                for child in try context.filesystem.list(path) {
                    walk(child.path, depth: depth + 1)
                }
            } catch {
                status = 1
            }
        }

        walk(root, depth: 0)
        return status
    }

    /// Minimal glob supporting `*` and `?`.
    static func glob(_ pattern: String, _ candidate: String) -> Bool {
        let p = Array(pattern)
        let c = Array(candidate)

        var memo: [String: Bool] = [:]
        func match(_ pi: Int, _ ci: Int) -> Bool {
            let key = "\(pi):\(ci)"
            if let cached = memo[key] { return cached }
            var result: Bool
            if pi == p.count {
                result = ci == c.count
            } else if p[pi] == "*" {
                result = match(pi + 1, ci) || (ci < c.count && match(pi, ci + 1))
            } else if ci < c.count && (p[pi] == "?" || p[pi] == c[ci]) {
                result = match(pi + 1, ci + 1)
            } else {
                result = false
            }
            memo[key] = result
            return result
        }

        return match(0, 0)
    }

    // MARK: du

    public static let du = AnyShellCommand(
        name: "du",
        summary: "Summarise disk usage.",
        usage: "[-h] [path]"
    ) { context, args in
        let human = args.contains("-h")
        let targets = args.filter { !$0.hasPrefix("-") }
        let root = targets.first ?? "."

        func total(of path: String, depth: Int) -> Int {
            guard depth < 32 else { return 0 }
            if let entry = try? context.filesystem.stat(path), !entry.kind.isDirectory {
                return entry.size
            }
            guard let children = try? context.filesystem.list(path) else { return 0 }
            return children.reduce(0) { $0 + total(of: $1.path, depth: depth + 1) }
        }

        let size = total(of: root, depth: 0)
        let shown = human ? ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) : "\(size)"
        context.io.stdout("\(shown)\t\(root)\n")
        return 0
    }

    // MARK: tree

    public static let tree = AnyShellCommand(
        name: "tree",
        summary: "Print a directory tree.",
        usage: "[-L depth] [path]"
    ) { context, args in
        var maxDepth = 4
        var root = "."
        var index = 0
        while index < args.count {
            if args[index] == "-L", index + 1 < args.count {
                maxDepth = Int(args[index + 1]) ?? 4
                index += 2
                continue
            }
            if !args[index].hasPrefix("-") { root = args[index] }
            index += 1
        }

        var fileCount = 0
        var directoryCount = 0

        func walk(_ path: String, prefix: String, depth: Int) {
            guard depth <= maxDepth else { return }
            guard let children = try? context.filesystem.list(path) else { return }
            for (offset, child) in children.enumerated() {
                let isLast = offset == children.count - 1
                context.io.stdout(prefix + (isLast ? "└── " : "├── ") + child.name + "\n")
                if child.kind.isDirectory {
                    directoryCount += 1
                    walk(child.path, prefix: prefix + (isLast ? "    " : "│   "), depth: depth + 1)
                } else {
                    fileCount += 1
                }
            }
        }

        context.io.stdout(root + "\n")
        walk(root, prefix: "", depth: 1)
        context.io.stdout("\n\(directoryCount) directories, \(fileCount) files\n")
        return 0
    }
}
