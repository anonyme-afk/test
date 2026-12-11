import Foundation

/// File-oriented commands. All of them go through `ShellFileSystem`, so they
/// behave identically against the in-memory filesystem and the sandbox.
public enum Files {

    public static var all: [AnyShellCommand] {
        [pwd, cd, ls, cat, mkdir, rm, cp, mv, touch, stat, find, du, tree, sha256sum]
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

    // MARK: sha256sum

    public static let sha256sum = AnyShellCommand(
        name: "sha256sum",
        summary: "Compute SHA-256 digests.",
        usage: "[file...]"
    ) { context, args in
        if args.isEmpty {
            let text = Builtins.Helpers.readAllStdin(context)
            context.io.stdout("\(sha256Hex(Data(text.utf8)))  -\n")
            return 0
        }
        var status: Int32 = 0
        for file in args {
            do {
                let data = try context.filesystem.read(file)
                context.io.stdout("\(sha256Hex(data))  \(file)\n")
            } catch {
                status = 1
                context.io.stderr("sha256sum: \(file): No such file or directory\n")
            }
        }
        return status
    }

    /// SHA-256 of `data`, hex encoded.
    ///
    /// Internal rather than private: `apt` verifies package checksums with the
    /// same implementation, so there is one hash in the codebase and not two
    /// that could disagree.
    static func sha256Hex(_ data: Data) -> String {
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ]
        var bytes = [UInt8](data)
        let bitLength = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 { bytes.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLength >> shift) & 0xff))
        }

        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

        for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let b = chunkStart + i * 4
                w[i] = (UInt32(bytes[b]) << 24) | (UInt32(bytes[b + 1]) << 16)
                    | (UInt32(bytes[b + 2]) << 8) | UInt32(bytes[b + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = hh &+ S1 &+ ch &+ k[i] &+ w[i]
                let S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = S0 &+ maj
                hh = g; g = f; f = e; e = d &+ temp1
                d = c; c = b; b = a; a = temp1 &+ temp2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }

        return h.map { String(format: "%08x", $0) }.joined()
    }
}
