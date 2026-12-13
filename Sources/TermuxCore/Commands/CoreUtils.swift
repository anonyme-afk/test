import Foundation

/// The everyday POSIX utilities that were still missing: the ones a script
/// reaches for constantly and that are cheap to implement honestly.
///
/// Everything here works on the in-memory filesystem exactly as on the
/// sandboxed one, because it all goes through `ShellFileSystem`.
public enum CoreUtils {

    public static var all: [AnyShellCommand] {
        // `seq`, `sleep`, `true`, `false` and `yes` already exist in
        // System.swift: keeping one definition is what stops the two from
        // drifting apart.
        [basename, dirname, rmdir, expr, cmp, comm, tac, fold, paste, shuf, mktemp, realpath, truncate]
    }

    // MARK: basename

    public static let basename = AnyShellCommand(
        name: "basename",
        summary: "Strip the directory from a path.",
        usage: "path [suffix]"
    ) { context, args in
        guard let path = args.first else {
            return Builtins.Helpers.usage(context, "basename", "path [suffix]")
        }
        var name = PathResolver.lastComponent(of: PathResolver.normalize(path))
        if args.count > 1, !name.isEmpty, let suffix = args.dropFirst().first,
           name.hasSuffix(suffix), name != suffix {
            name = String(name.dropLast(suffix.count))
        }
        context.io.stdout(name + "\n")
        return 0
    }

    // MARK: dirname

    public static let dirname = AnyShellCommand(
        name: "dirname",
        summary: "Strip the last component from a path.",
        usage: "path..."
    ) { context, args in
        guard !args.isEmpty else {
            return Builtins.Helpers.usage(context, "dirname", "path...")
        }
        for path in args {
            // `normalize` always returns an absolute path, so the relative
            // case is handled before it: `dirname plain` is `.`, not `/`.
            if !path.hasPrefix("/") && !path.contains("/") {
                context.io.stdout(".\n")
                continue
            }
            let normalized = PathResolver.normalize(path)
            guard let slash = normalized.lastIndex(of: "/"), slash != normalized.startIndex else {
                context.io.stdout(normalized.hasPrefix("/") ? "/\n" : ".\n")
                continue
            }
            let parent = String(normalized[normalized.startIndex..<slash])
            let wasRelative = !path.hasPrefix("/")
            context.io.stdout((wasRelative && parent.hasPrefix("/") ? String(parent.dropFirst()) : parent) + "\n")
        }
        return 0
    }

    // MARK: rmdir

    public static let rmdir = AnyShellCommand(
        name: "rmdir",
        summary: "Remove empty directories.",
        usage: "[-p] directory..."
    ) { context, args in
        let parents = args.contains("-p")
        let targets = args.filter { $0 != "-p" }
        guard !targets.isEmpty else {
            return Builtins.Helpers.usage(context, "rmdir", "[-p] directory...")
        }
        var status: Int32 = 0
        for target in targets {
            var current = target
            while true {
                guard context.filesystem.exists(current) else {
                    status = 1
                    context.io.stderr("rmdir: \(current): No such file or directory\n")
                    break
                }
                guard context.filesystem.isDirectory(current) else {
                    status = 1
                    context.io.stderr("rmdir: \(current): Not a directory\n")
                    break
                }
                do {
                    // `remove` refuses a non-empty directory, which is exactly
                    // the behaviour rmdir needs.
                    try context.filesystem.remove(current, recursive: false)
                } catch let error as ShellFileSystemError {
                    status = 1
                    context.io.stderr("rmdir: \(error.description)\n")
                    break
                } catch {
                    status = 1
                    context.io.stderr("rmdir: \(current): \(error)\n")
                    break
                }
                guard parents else { break }
                let parent = PathResolver.parent(of: current)
                if parent == current || parent.isEmpty { break }
                current = parent
            }
        }
        return status
    }

    // MARK: expr

    public static let expr = AnyShellCommand(
        name: "expr",
        summary: "Evaluate an expression: arithmetic, comparison, strings.",
        usage: "expression"
    ) { context, args in
        guard !args.isEmpty else {
            return Builtins.Helpers.usage(context, "expr", "expression")
        }

        func evaluate(_ tokens: [String]) -> (value: String, truth: Bool)? {
            guard tokens.count == 3 else { return nil }
            let lhs = tokens[0], op = tokens[1], rhs = tokens[2]
            let a = Int(lhs), b = Int(rhs)
            switch op {
            case "+": return a.flatMap { x in b.map { (String(x + $0), true) } }
            case "-": return a.flatMap { x in b.map { (String(x - $0), true) } }
            case "*": return a.flatMap { x in b.map { (String(x * $0), true) } }
            case "/":
                guard let x = a, let y = b, y != 0 else { return ("division by zero", false) }
                return (String(x / y), true)
            case "%":
                guard let x = a, let y = b, y != 0 else { return ("division by zero", false) }
                return (String(x % y), true)
            case "=", "==": return (lhs == rhs ? "1" : "0", lhs == rhs)
            case "!=": return (lhs != rhs ? "1" : "0", lhs != rhs)
            case "<": return (lhs < rhs ? "1" : "0", lhs < rhs)
            case ">": return (lhs > rhs ? "1" : "0", lhs > rhs)
            case "&":
                guard let x = a, let y = b else { return nil }
                return (x != 0 && y != 0 ? lhs : "0", x != 0 && y != 0)
            case "|":
                guard let x = a, let y = b else { return nil }
                return (x != 0 ? lhs : (y != 0 ? rhs : "0"), x != 0 || y != 0)
            default: return nil
            }
        }

        // `expr length s`, `expr substr s pos len`, `expr index s chars`.
        if args.count >= 2 {
            switch args[0] {
            case "length":
                context.io.stdout(String(args[1].count) + "\n")
                return 0
            case "index":
                guard let needles = args.dropFirst(2).first else { return 2 }
                for (offset, character) in args[1].enumerated() where needles.contains(character) {
                    context.io.stdout(String(offset + 1) + "\n")
                    return 0
                }
                context.io.stdout("0\n")
                return 0
            case "substr":
                guard args.count >= 4, let start = Int(args[2]), let length = Int(args[3]) else { return 2 }
                let characters = Array(args[1])
                let from = max(0, start - 1)
                guard from < characters.count else {
                    context.io.stdout("\n")
                    return 0
                }
                let to = min(characters.count, from + max(0, length))
                context.io.stdout(String(characters[from..<to]) + "\n")
                return 0
            default:
                break
            }
        }

        guard let result = evaluate(args) else {
            context.io.stderr("expr: syntax error\n")
            return 2
        }
        context.io.stdout(result.value + "\n")
        return result.truth ? 0 : 1
    }

    // MARK: cmp

    public static let cmp = AnyShellCommand(
        name: "cmp",
        summary: "Compare two files byte by byte.",
        usage: "file1 file2"
    ) { context, args in
        guard args.count == 2 else {
            return Builtins.Helpers.usage(context, "cmp", "file1 file2")
        }
        guard let left = try? context.filesystem.read(args[0]) else {
            return Builtins.Helpers.fail(context, "cmp: \(args[0]): No such file or directory")
        }
        guard let right = try? context.filesystem.read(args[1]) else {
            return Builtins.Helpers.fail(context, "cmp: \(args[1]): No such file or directory")
        }
        // `Data` is a collection of UInt8, so indexing is O(1) after the start.
        let a = [UInt8](left)
        let b = [UInt8](right)
        for index in 0..<min(a.count, b.count) where a[index] != b[index] {
            context.io.stdout("\(args[0]) \(args[1]) differ: byte \(index + 1)\n")
            return 1
        }
        if a.count != b.count {
            context.io.stdout("cmp: EOF on \(a.count < b.count ? args[0] : args[1])\n")
            return 1
        }
        return 0
    }

    // MARK: comm

    public static let comm = AnyShellCommand(
        name: "comm",
        summary: "Compare two sorted files line by line.",
        usage: "[-1] [-2] [-3] file1 file2"
    ) { context, args in
        let suppress = Set(args.filter { $0.hasPrefix("-") && $0.count > 1 }.flatMap { $0.dropFirst() })
        let files = args.filter { !$0.hasPrefix("-") }
        guard files.count == 2 else {
            return Builtins.Helpers.usage(context, "comm", "[-1] [-2] [-3] file1 file2")
        }
        guard let leftData = try? context.filesystem.read(files[0]) else {
            return Builtins.Helpers.fail(context, "comm: \(files[0]): No such file or directory")
        }
        guard let rightData = try? context.filesystem.read(files[1]) else {
            return Builtins.Helpers.fail(context, "comm: \(files[1]): No such file or directory")
        }
        let left = lines(of: String(decoding: leftData, as: UTF8.self))
        let right = lines(of: String(decoding: rightData, as: UTF8.self))

        var i = 0, j = 0
        while i < left.count || j < right.count {
            if i < left.count, j < right.count, left[i] == right[j] {
                if !suppress.contains("3") { context.io.stdout(left[i] + "\n") }
                i += 1
                j += 1
            } else if j >= right.count || (i < left.count && left[i] < right[j]) {
                if !suppress.contains("1") { context.io.stdout(left[i] + "\n") }
                i += 1
            } else {
                if !suppress.contains("2") { context.io.stdout("\t" + right[j] + "\n") }
                j += 1
            }
        }
        return 0
    }

    private static func lines(of text: String) -> [String] {
        var result = text.components(separatedBy: "\n")
        if result.last == "" { result.removeLast() }
        return result
    }

    // MARK: tac

    public static let tac = AnyShellCommand(
        name: "tac",
        summary: "Print lines in reverse order.",
        usage: "[file...]"
    ) { context, args in
        var text = ""
        if args.isEmpty {
            text = Builtins.Helpers.readAllStdin(context)
        } else {
            for file in args {
                guard let data = try? context.filesystem.read(file) else {
                    context.io.stderr("tac: \(file): No such file or directory\n")
                    continue
                }
                text += String(decoding: data, as: UTF8.self)
            }
        }
        for line in lines(of: text).reversed() {
            context.io.stdout(line + "\n")
        }
        return 0
    }

    // MARK: fold

    public static let fold = AnyShellCommand(
        name: "fold",
        summary: "Wrap long lines.",
        usage: "[-w width] [file...]"
    ) { context, args in
        var width = 80
        var files: [String] = []
        var index = 0
        while index < args.count {
            if args[index] == "-w", index + 1 < args.count {
                width = Int(args[index + 1]) ?? width
                index += 2
                continue
            }
            if args[index].hasPrefix("-w"), let value = Int(args[index].dropFirst(2)) {
                width = value
                index += 1
                continue
            }
            files.append(args[index])
            index += 1
        }
        guard width > 0 else { return Builtins.Helpers.usage(context, "fold", "[-w width] [file...]") }

        var text = files.isEmpty ? Builtins.Helpers.readAllStdin(context) : ""
        for file in files {
            guard let data = try? context.filesystem.read(file) else {
                context.io.stderr("fold: \(file): No such file or directory\n")
                continue
            }
            text += String(decoding: data, as: UTF8.self)
        }

        for line in lines(of: text) {
            var remaining = Substring(line)
            while remaining.count > width {
                let cut = remaining.index(remaining.startIndex, offsetBy: width)
                context.io.stdout(String(remaining[remaining.startIndex..<cut]) + "\n")
                remaining = remaining[cut...]
            }
            context.io.stdout(String(remaining) + "\n")
        }
        return 0
    }

    // MARK: paste

    public static let paste = AnyShellCommand(
        name: "paste",
        summary: "Merge lines of files side by side.",
        usage: "[-d delimiter] file1 file2..."
    ) { context, args in
        var delimiter = "\t"
        var files: [String] = []
        var index = 0
        while index < args.count {
            if args[index] == "-d", index + 1 < args.count {
                delimiter = args[index + 1]
                index += 2
                continue
            }
            files.append(args[index])
            index += 1
        }
        guard !files.isEmpty else {
            return Builtins.Helpers.usage(context, "paste", "[-d delimiter] file1 file2...")
        }
        var columns: [[String]] = []
        var maxLines = 0
        for file in files {
            guard let data = try? context.filesystem.read(file) else {
                return Builtins.Helpers.fail(context, "paste: \(file): No such file or directory")
            }
            let content = lines(of: String(decoding: data, as: UTF8.self))
            columns.append(content)
            maxLines = max(maxLines, content.count)
        }
        for row in 0..<maxLines {
            var cells: [String] = []
            for column in columns {
                cells.append(row < column.count ? column[row] : "")
            }
            context.io.stdout(cells.joined(separator: delimiter) + "\n")
        }
        return 0
    }

    // MARK: shuf

    public static let shuf = AnyShellCommand(
        name: "shuf",
        summary: "Shuffle lines.",
        usage: "[-n count] [file]"
    ) { context, args in
        var count: Int?
        var file: String?
        var index = 0
        while index < args.count {
            if args[index] == "-n", index + 1 < args.count {
                count = Int(args[index + 1])
                index += 2
                continue
            }
            file = args[index]
            index += 1
        }
        let text: String
        if let file {
            guard let data = try? context.filesystem.read(file) else {
                return Builtins.Helpers.fail(context, "shuf: \(file): No such file or directory")
            }
            text = String(decoding: data, as: UTF8.self)
        } else {
            text = Builtins.Helpers.readAllStdin(context)
        }
        var lines = lines(of: text)
        // A real shuffle, seeded by the system RNG: deterministic output would
        // be a lie about what the command does.
        lines.shuffle()
        let limit = min(count ?? lines.count, lines.count)
        for line in lines.prefix(limit) {
            context.io.stdout(line + "\n")
        }
        return 0
    }

    // MARK: mktemp

    public static let mktemp = AnyShellCommand(
        name: "mktemp",
        summary: "Create a temporary file or directory and print its name.",
        usage: "[-d] [-t template]"
    ) { context, args in
        let directory = args.contains("-d")
        var template: String?
        if let flag = args.firstIndex(of: "-t"), flag + 1 < args.count {
            template = args[flag + 1]
        } else if let candidate = args.first(where: { !$0.hasPrefix("-") }) {
            template = candidate
        }

        let base = template ?? "tmp.XXXXXX"
        let directoryPart = (base as NSString).deletingLastPathComponent
        let namePart = (base as NSString).lastPathComponent
        let parent = directoryPart.isEmpty ? "/tmp" : directoryPart
        if !context.filesystem.exists(parent) {
            try? context.filesystem.createDirectory(parent)
        }

        for _ in 0..<32 {
            var name = ""
            for character in namePart {
                if character == "X" {
                    name.append("abcdefghijklmnopqrstuvwxyz0123456789".randomElement() ?? "x")
                } else {
                    name.append(character)
                }
            }
            let path = PathResolver.join(parent, name)
            if context.filesystem.exists(path) { continue }
            do {
                if directory {
                    try context.filesystem.createDirectory(path)
                } else {
                    try context.filesystem.createFile(path)
                }
            } catch {
                return Builtins.Helpers.fail(context, "mktemp: \(path): \(error)")
            }
            context.io.stdout(context.resolve(path) + "\n")
            return 0
        }
        return Builtins.Helpers.fail(context, "mktemp: could not create a unique name")
    }

    // MARK: realpath

    public static let realpath = AnyShellCommand(
        name: "realpath",
        summary: "Print the absolute, normalised path.",
        usage: "path..."
    ) { context, args in
        guard !args.isEmpty else {
            return Builtins.Helpers.usage(context, "realpath", "path...")
        }
        for path in args {
            context.io.stdout(context.resolve(path) + "\n")
        }
        return 0
    }

    // MARK: truncate

    public static let truncate = AnyShellCommand(
        name: "truncate",
        summary: "Resize a file.",
        usage: "-s size file..."
    ) { context, args in
        guard let flag = args.firstIndex(of: "-s"), flag + 1 < args.count,
              let size = Int(args[flag + 1]) else {
            return Builtins.Helpers.usage(context, "truncate", "-s size file...")
        }
        let files = args.enumerated()
            .filter { $0.offset != flag && $0.offset != flag + 1 }
            .map(\.element)
        guard !files.isEmpty else {
            return Builtins.Helpers.usage(context, "truncate", "-s size file...")
        }
        var status: Int32 = 0
        for file in files {
            var data = (try? context.filesystem.read(file)) ?? Data()
            if size < data.count {
                data = data.prefix(size)
            } else if size > data.count {
                data.append(Data(repeating: 0, count: size - data.count))
            }
            do {
                if context.filesystem.exists(file) {
                    try context.filesystem.write(file, data: data)
                } else {
                    try context.filesystem.createFile(file)
                    try context.filesystem.write(file, data: data)
                }
            } catch {
                status = 1
                context.io.stderr("truncate: \(file): \(error)\n")
            }
        }
        return status
    }
}
