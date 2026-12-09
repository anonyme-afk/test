import Foundation

/// Text-processing commands. Implemented directly rather than by bundling a
/// POSIX toolchain: this is the part that works identically on iOS.
public enum Text {

    public static var all: [AnyShellCommand] {
        [echo, printf, wc, head, tail, grep, sed, sort, uniq, cut, tr, rev, tee, nl, base64, diff, xargs, jsonCommand]
    }

    // MARK: echo

    public static let echo = AnyShellCommand(
        name: "echo",
        summary: "Write arguments to standard output.",
        usage: "[-n] [text...]"
    ) { context, args in
        var arguments = args
        var trailingNewline = true
        if arguments.first == "-n" {
            trailingNewline = false
            arguments.removeFirst()
        }
        var text = arguments.joined(separator: " ")
        if arguments.contains("-e") {
            text = unescape(text.replacingOccurrences(of: "-e", with: ""))
        }
        context.io.stdout(trailingNewline ? text + "\n" : text)
        return 0
    }

    private static func unescape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "\t")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    // MARK: printf

    public static let printf = AnyShellCommand(
        name: "printf",
        summary: "Format and print data.",
        usage: "format [arguments...]"
    ) { context, args in
        guard let format = args.first else {
            return Builtins.Helpers.usage(context, "printf", "format [arguments...]")
        }
        var values = Array(args.dropFirst())
        var output = ""
        var index = 0
        let characters = Array(format)

        while index < characters.count {
            let c = characters[index]
            if c == "\\" && index + 1 < characters.count {
                switch characters[index + 1] {
                case "n": output.append("\n"); index += 2
                case "t": output.append("\t"); index += 2
                case "\\": output.append("\\"); index += 2
                default: output.append(c); index += 1
                }
                continue
            }
            if c == "%" && index + 1 < characters.count {
                let specifier = characters[index + 1]
                let value = values.isEmpty ? "" : values.removeFirst()
                switch specifier {
                case "s": output += value
                case "d", "i": output += String(Int(value) ?? 0)
                case "f": output += String(Double(value) ?? 0)
                case "%": output += "%"
                default: output += "%" + String(specifier)
                }
                index += 2
                continue
            }
            output.append(c)
            index += 1
        }

        context.io.stdout(output)
        return 0
    }

    // MARK: wc

    public static let wc = AnyShellCommand(
        name: "wc",
        summary: "Count lines, words and bytes.",
        usage: "[-l] [-w] [-c] [file...]"
    ) { context, args in
        var showLines = false, showWords = false, showBytes = false
        var files: [String] = []
        var explicitFlags = false
        for argument in args {
            if argument.hasPrefix("-") {
                explicitFlags = true
                for flag in argument.dropFirst() {
                    switch flag {
                    case "l": showLines = true
                    case "w": showWords = true
                    case "c": showBytes = true
                    default: break
                    }
                }
            } else {
                files.append(argument)
            }
        }
        if !explicitFlags { showLines = true; showWords = true; showBytes = true }

        func count(_ text: String, label: String?) {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count - (text.hasSuffix("\n") ? 1 : 0)
            let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).count
            let bytes = text.utf8.count
            var parts: [String] = []
            if showLines { parts.append(String(lines)) }
            if showWords { parts.append(String(words)) }
            if showBytes { parts.append(String(bytes)) }
            if let label { parts.append(label) }
            context.io.stdout(parts.joined(separator: " ") + "\n")
        }

        if files.isEmpty {
            count(Builtins.Helpers.readAllStdin(context), label: nil)
            return 0
        }

        var status: Int32 = 0
        for file in files {
            do {
                let data = try context.filesystem.read(file)
                count(String(decoding: data, as: UTF8.self), label: file)
            } catch {
                status = 1
                context.io.stderr("wc: \(file): No such file or directory\n")
            }
        }
        return status
    }

    // MARK: head / tail

    public static let head = AnyShellCommand(
        name: "head",
        summary: "Print the first lines of input.",
        usage: "[-n count] [file...]"
    ) { context, args in
        let (count, files) = parseCountAndFiles(context, args, defaultCount: 10)
        return emitLines(context, files: files, count: count, fromEnd: false)
    }

    public static let tail = AnyShellCommand(
        name: "tail",
        summary: "Print the last lines of input.",
        usage: "[-n count] [file...]"
    ) { context, args in
        let (count, files) = parseCountAndFiles(context, args, defaultCount: 10)
        return emitLines(context, files: files, count: count, fromEnd: true)
    }

    private static func parseCountAndFiles(_ context: ShellContext, _ args: [String], defaultCount: Int) -> (Int, [String]) {
        var count = defaultCount
        var files: [String] = []
        var index = 0
        while index < args.count {
            if args[index] == "-n", index + 1 < args.count {
                count = Int(args[index + 1]) ?? defaultCount
                index += 2
                continue
            }
            if args[index].hasPrefix("-"), let parsed = Int(args[index].dropFirst()) {
                count = parsed
            } else {
                files.append(args[index])
            }
            index += 1
        }
        return (count, files)
    }

    private static func emitLines(_ context: ShellContext, files: [String], count: Int, fromEnd: Bool) -> Int32 {
        var texts: [String] = []
        if files.isEmpty {
            texts.append(Builtins.Helpers.readAllStdin(context))
        } else {
            for file in files {
                do {
                    texts.append(String(decoding: try context.filesystem.read(file), as: UTF8.self))
                } catch {
                    context.io.stderr("\((fromEnd ? "tail" : "head")): \(file): No such file or directory\n")
                }
            }
        }
        for text in texts {
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.last == "" { lines.removeLast() }
            let selected = fromEnd ? Array(lines.suffix(count)) : Array(lines.prefix(count))
            for line in selected { context.io.stdout(line + "\n") }
        }
        return 0
    }

    // MARK: grep

    public static let grep = AnyShellCommand(
        name: "grep",
        summary: "Search input for a pattern.",
        usage: "[-i] [-v] [-n] [-c] pattern [file...]"
    ) { context, args in
        var ignoreCase = false, invert = false, lineNumbers = false, countOnly = false
        var positional: [String] = []
        for argument in args {
            if argument.hasPrefix("-") && argument.count > 1 {
                for flag in argument.dropFirst() {
                    switch flag {
                    case "i": ignoreCase = true
                    case "v": invert = true
                    case "n": lineNumbers = true
                    case "c": countOnly = true
                    default: break
                    }
                }
            } else {
                positional.append(argument)
            }
        }

        guard let pattern = positional.first else {
            return Builtins.Helpers.usage(context, "grep", "[-i] [-v] [-n] pattern [file...]")
        }
        let files = Array(positional.dropFirst())

        var sources: [(name: String?, text: String)] = []
        if files.isEmpty {
            sources.append((nil, Builtins.Helpers.readAllStdin(context)))
        } else {
            for file in files {
                do {
                    sources.append((file, String(decoding: try context.filesystem.read(file), as: UTF8.self)))
                } catch {
                    context.io.stderr("grep: \(file): No such file or directory\n")
                }
            }
        }

        let options: String.CompareOptions = ignoreCase ? [.caseInsensitive] : []
        var matchedAny = false

        for source in sources {
            var lines = source.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.last == "" { lines.removeLast() }
            var matchCount = 0
            for (index, line) in lines.enumerated() {
                let isMatch = line.range(of: pattern, options: options) != nil
                if isMatch != invert {
                    matchCount += 1
                    matchedAny = true
                    if countOnly { continue }
                    var prefix = ""
                    if files.count > 1, let name = source.name { prefix += name + ":" }
                    if lineNumbers { prefix += "\(index + 1):" }
                    context.io.stdout(prefix + line + "\n")
                }
            }
            if countOnly {
                if files.count > 1, let name = source.name {
                    context.io.stdout("\(name):\(matchCount)\n")
                } else {
                    context.io.stdout("\(matchCount)\n")
                }
            }
        }

        return matchedAny ? 0 : 1
    }

    // MARK: sed

    public static let sed = AnyShellCommand(
        name: "sed",
        summary: "Stream edit: substitution and line selection.",
        usage: "[-n] 's/pattern/replacement/[g]' [file...]"
    ) { context, args in
        var quiet = false
        var script: String?
        var files: [String] = []
        for argument in args {
            if argument == "-n" { quiet = true }
            else if script == nil { script = argument }
            else { files.append(argument) }
        }
        guard let script else {
            return Builtins.Helpers.usage(context, "sed", "[-n] 's/pattern/replacement/[g]' [file...]")
        }

        var text: String
        if files.isEmpty {
            text = Builtins.Helpers.readAllStdin(context)
        } else {
            var parts: [String] = []
            for file in files {
                do { parts.append(String(decoding: try context.filesystem.read(file), as: UTF8.self)) }
                catch { context.io.stderr("sed: \(file): No such file or directory\n") }
            }
            text = parts.joined()
        }

        if script.hasPrefix("s/") || script.hasPrefix("s|") {
            let delimiter = script[script.index(script.startIndex, offsetBy: 1)]
            let body = script.dropFirst(2)
            let pieces = body.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
            guard pieces.count >= 2 else {
                return Builtins.Helpers.fail(context, "sed: bad substitution pattern")
            }
            let pattern = pieces[0]
            let replacement = pieces[1]
            let global = pieces.count > 2 && pieces[2].contains("g")
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.last == "" { lines.removeLast() }
            for line in lines {
                context.io.stdout(replace(line, pattern: pattern, with: replacement, global: global) + "\n")
            }
            return 0
        }

        if let number = Int(script) {
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.last == "" { lines.removeLast() }
            if !quiet {
                for (index, line) in lines.enumerated() {
                    if index + 1 == number { context.io.stdout(line + "\n") }
                }
            }
            return 0
        }

        if !quiet { context.io.stdout(text) }
        return 0
    }

    /// Literal (not regex) replacement, honouring the `g` flag.
    private static func replace(_ line: String, pattern: String, with replacement: String, global: Bool) -> String {
        guard !pattern.isEmpty else { return line }
        if global {
            return line.replacingOccurrences(of: pattern, with: replacement)
        }
        guard let range = line.range(of: pattern) else { return line }
        return line.replacingCharacters(in: range, with: replacement)
    }

    // MARK: sort

    public static let sort = AnyShellCommand(
        name: "sort",
        summary: "Sort lines of input.",
        usage: "[-r] [-n] [-u] [file...]"
    ) { context, args in
        var reverse = false, numeric = false, unique = false
        var files: [String] = []
        for argument in args {
            if argument.hasPrefix("-") {
                for flag in argument.dropFirst() {
                    switch flag {
                    case "r": reverse = true
                    case "n": numeric = true
                    case "u": unique = true
                    default: break
                    }
                }
            } else {
                files.append(argument)
            }
        }

        var text = files.isEmpty ? Builtins.Helpers.readAllStdin(context) : ""
        for file in files {
            if let data = try? context.filesystem.read(file) { text += String(decoding: data, as: UTF8.self) }
        }

        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }

        if numeric {
            lines.sort { (Double($0) ?? 0) < (Double($1) ?? 0) }
        } else {
            lines.sort()
        }
        if reverse { lines.reverse() }
        if unique {
            var seen = Set<String>()
            lines = lines.filter { seen.insert($0).inserted }
        }
        for line in lines { context.io.stdout(line + "\n") }
        return 0
    }

    // MARK: uniq

    public static let uniq = AnyShellCommand(
        name: "uniq",
        summary: "Collapse adjacent duplicate lines.",
        usage: "[-c] [file]"
    ) { context, args in
        let showCounts = args.contains("-c")
        let files = args.filter { !$0.hasPrefix("-") }
        var text = Builtins.Helpers.readAllStdin(context)
        if let file = files.first, let data = try? context.filesystem.read(file) {
            text = String(decoding: data, as: UTF8.self)
        }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }

        var previous: String?
        var count = 0
        func flush() {
            guard let previous else { return }
            if showCounts {
                let number = String(count)
                context.io.stdout(String(repeating: " ", count: max(0, 7 - number.count)) + number + " " + previous + "\n")
            } else {
                context.io.stdout(previous + "\n")
            }
        }
        for line in lines {
            if line == previous {
                count += 1
            } else {
                flush()
                previous = line
                count = 1
            }
        }
        flush()
        return 0
    }

    // MARK: cut

    public static let cut = AnyShellCommand(
        name: "cut",
        summary: "Select fields from each line.",
        usage: "-d delimiter -f field[,field...] [file]"
    ) { context, args in
        var delimiter = "\t"
        var selected: [Int] = []
        var files: [String] = []
        var index = 0

        // Accepts both spellings a real `cut` accepts: `-d,` and `-d ,`,
        // `-f2` and `-f 2`, plus a comma list such as `-f1,3`.
        while index < args.count {
            let argument = args[index]
            if argument == "-d" || argument == "-f" {
                let isDelimiter = argument == "-d"
                index += 1
                guard index < args.count else { break }
                let value = args[index]
                if isDelimiter {
                    delimiter = value
                } else {
                    selected = value.split(separator: ",").compactMap { Int($0) }
                }
            } else if argument.hasPrefix("-d") && argument.count > 2 {
                delimiter = String(argument.dropFirst(2))
            } else if argument.hasPrefix("-f") && argument.count > 2 {
                selected = argument.dropFirst(2).split(separator: ",").compactMap { Int($0) }
            } else {
                files.append(argument)
            }
            index += 1
        }

        if selected.isEmpty { selected = [1] }

        var text = Builtins.Helpers.readAllStdin(context)
        if let file = files.first, let data = try? context.filesystem.read(file) {
            text = String(decoding: data, as: UTF8.self)
        }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        for line in lines {
            let fields = line.components(separatedBy: delimiter)
            let picked = selected.compactMap { field -> String? in
                field >= 1 && field <= fields.count ? fields[field - 1] : nil
            }
            context.io.stdout(picked.joined(separator: delimiter) + "\n")
        }
        return 0
    }

    // MARK: tr

    public static let tr = AnyShellCommand(
        name: "tr",
        summary: "Translate or delete characters.",
        usage: "[-d] set1 [set2]"
    ) { context, args in
        let delete = args.first == "-d"
        let sets = delete ? Array(args.dropFirst()) : args
        guard !sets.isEmpty else {
            return Builtins.Helpers.usage(context, "tr", "[-d] set1 [set2]")
        }
        let from = expandSet(sets[0])
        let to = sets.count > 1 ? expandSet(sets[1]) : []

        var text = Builtins.Helpers.readAllStdin(context)
        if delete {
            let set = Set(from)
            text = String(text.filter { !set.contains($0) })
        } else {
            var mapping: [Character: Character] = [:]
            for (index, character) in from.enumerated() where index < to.count {
                mapping[character] = to[index]
            }
            text = String(text.map { mapping[$0] ?? $0 })
        }
        context.io.stdout(text)
        return 0
    }

    /// Expands `a-z` ranges the way `tr` does, so `tr 'A-C' 'a-c'` maps
    /// A, B and C individually instead of treating the dash as a character.
    private static func expandSet(_ pattern: String) -> [Character] {
        let characters = Array(pattern)
        var expanded: [Character] = []
        var index = 0
        while index < characters.count {
            if index + 2 < characters.count, characters[index + 1] == "-" {
                let lower = characters[index]
                let upper = characters[index + 2]
                if lower.asciiValue != nil, upper.asciiValue != nil, lower <= upper {
                    var value = lower
                    while value <= upper {
                        expanded.append(value)
                        if let next = UnicodeScalar(value.unicodeScalars.first!.value + 1) {
                            value = Character(next)
                        } else {
                            break
                        }
                    }
                    index += 3
                    continue
                }
            }
            expanded.append(characters[index])
            index += 1
        }
        return expanded
    }

    // MARK: rev

    public static let rev = AnyShellCommand(
        name: "rev",
        summary: "Reverse each line.",
        usage: "[file]"
    ) { context, args in
        var text = Builtins.Helpers.readAllStdin(context)
        if let file = args.first, let data = try? context.filesystem.read(file) {
            text = String(decoding: data, as: UTF8.self)
        }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        for line in lines { context.io.stdout(String(line.reversed()) + "\n") }
        return 0
    }

    // MARK: tee

    public static let tee = AnyShellCommand(
        name: "tee",
        summary: "Write input to a file and to output.",
        usage: "[-a] file..."
    ) { context, args in
        let append = args.contains("-a")
        let files = args.filter { !$0.hasPrefix("-") }
        let input = Builtins.Helpers.readAllStdin(context)
        context.io.stdout(input)
        for file in files {
            do {
                let data = Data(input.utf8)
                if append { try context.filesystem.append(file, data: data) }
                else { try context.filesystem.write(file, data: data) }
            } catch {
                context.io.stderr("tee: \(file): \(error)\n")
            }
        }
        return 0
    }

    // MARK: nl

    public static let nl = AnyShellCommand(
        name: "nl",
        summary: "Number lines.",
        usage: "[file]"
    ) { context, args in
        var text = Builtins.Helpers.readAllStdin(context)
        if let file = args.first, let data = try? context.filesystem.read(file) {
            text = String(decoding: data, as: UTF8.self)
        }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        for (index, line) in lines.enumerated() {
            let number = String(index + 1)
            let padded = String(repeating: " ", count: max(0, 6 - number.count)) + number
            context.io.stdout("\(padded)\t\(line)\n")
        }
        return 0
    }

    // MARK: base64

    public static let base64 = AnyShellCommand(
        name: "base64",
        summary: "Encode or decode base64.",
        usage: "[-d] [file]"
    ) { context, args in
        let decode = args.contains("-d")
        let files = args.filter { !$0.hasPrefix("-") }
        var text = Builtins.Helpers.readAllStdin(context)
        if let file = files.first, let data = try? context.filesystem.read(file) {
            text = String(decoding: data, as: UTF8.self)
        }
        if decode {
            guard let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return Builtins.Helpers.fail(context, "base64: invalid input")
            }
            context.io.stdout(String(decoding: data, as: UTF8.self))
        } else {
            context.io.stdout(Data(text.utf8).base64EncodedString() + "\n")
        }
        return 0
    }

    // MARK: diff

    public static let diff = AnyShellCommand(
        name: "diff",
        summary: "Compare two files line by line.",
        usage: "[-u] file1 file2"
    ) { context, args in
        let unified = args.contains("-u")
        let files = args.filter { $0 != "-u" }
        guard files.count == 2 else {
            return Builtins.Helpers.usage(context, "diff", "[-u] file1 file2")
        }
        let leftData: Data
        let rightData: Data
        do {
            leftData = try context.filesystem.read(files[0])
        } catch {
            context.io.stderr("diff: \(files[0]): No such file or directory\n")
            return 2
        }
        do {
            rightData = try context.filesystem.read(files[1])
        } catch {
            context.io.stderr("diff: \(files[1]): No such file or directory\n")
            return 2
        }
        let leftText = String(decoding: leftData, as: UTF8.self)
        let rightText = String(decoding: rightData, as: UTF8.self)
        if leftText == rightText { return 0 }

        var leftLines = leftText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var rightLines = rightText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if leftLines.last == "" { leftLines.removeLast() }
        if rightLines.last == "" { rightLines.removeLast() }

        if unified {
            context.io.stdout("--- \(files[0])\n")
            context.io.stdout("+++ \(files[1])\n")
        }
        for op in lcsDiff(leftLines, rightLines) {
            switch op {
            case .equal(let line):
                if unified { context.io.stdout(" \(line)\n") }
            case .remove(let line):
                context.io.stdout("-\(line)\n")
            case .insert(let line):
                context.io.stdout("+\(line)\n")
            }
        }
        return 1
    }

    private enum DiffOp {
        case equal(String)
        case remove(String)
        case insert(String)
    }

    private static func lcsDiff(_ a: [String], _ b: [String]) -> [DiffOp] {
        let m = a.count
        let n = b.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if a[i] == b[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }
        var ops: [DiffOp] = []
        var i = 0
        var j = 0
        while i < m && j < n {
            if a[i] == b[j] {
                ops.append(.equal(a[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                ops.append(.remove(a[i]))
                i += 1
            } else {
                ops.append(.insert(b[j]))
                j += 1
            }
        }
        while i < m { ops.append(.remove(a[i])); i += 1 }
        while j < n { ops.append(.insert(b[j])); j += 1 }
        return ops
    }

    // MARK: xargs

    public static let xargs = AnyShellCommand(
        name: "xargs",
        summary: "Build and execute command lines from standard input.",
        usage: "[-n count] [command [initial-args...]]"
    ) { context, args in
        var batchSize: Int?
        var commandWords: [String] = []
        var index = 0
        while index < args.count {
            if args[index] == "-n", index + 1 < args.count, let n = Int(args[index + 1]), n > 0 {
                batchSize = n
                index += 2
                continue
            }
            commandWords = Array(args[index...])
            break
        }
        if commandWords.isEmpty { commandWords = ["echo"] }

        let raw = Builtins.Helpers.readAllStdin(context)
        let items = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if items.isEmpty { return 0 }

        let interpreter = ShellInterpreter()
        let chunk = batchSize ?? items.count
        var status: Int32 = 0
        var offset = 0
        while offset < items.count {
            let end = min(offset + chunk, items.count)
            let batch = Array(items[offset..<end])
            let pipeline = ShellPipeline(commands: [ShellCommand(words: commandWords + batch)])
            status = interpreter.runPipeline(pipeline, in: context)
            offset = end
        }
        return status
    }

    // MARK: json

    public static let jsonCommand = AnyShellCommand(
        name: "json",
        summary: "Inspect and format JSON from a file or stdin.",
        usage: "pretty [file] | keys [file] | get <dot.path> [file]"
    ) { context, args in
        guard let sub = args.first else {
            return Builtins.Helpers.usage(context, "json", "pretty [file] | keys [file] | get <dot.path> [file]")
        }
        let rest = Array(args.dropFirst())
        let queryPath: String?
        let fileArg: String?
        switch sub {
        case "pretty", "keys":
            queryPath = nil
            fileArg = rest.first
        case "get":
            guard let path = rest.first else {
                return Builtins.Helpers.usage(context, "json", "get <dot.path> [file]")
            }
            queryPath = path
            fileArg = rest.dropFirst().first
        default:
            return Builtins.Helpers.fail(context, "json: unknown sub-command '\(sub)'")
        }

        let rawData: Data
        if let fileArg {
            do {
                rawData = try context.filesystem.read(fileArg)
            } catch {
                return Builtins.Helpers.fail(context, "json: \(fileArg): No such file or directory")
            }
        } else {
            rawData = Data(Builtins.Helpers.readAllStdin(context).utf8)
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: rawData, options: [.fragmentsAllowed])
        } catch {
            return Builtins.Helpers.fail(context, "json: invalid JSON (\(error.localizedDescription))")
        }

        switch sub {
        case "pretty":
            if let formatted = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) {
                context.io.stdout(String(decoding: formatted, as: UTF8.self) + "\n")
            } else {
                context.io.stdout("\(object)\n")
            }
            return 0
        case "keys":
            if let dict = object as? [String: Any] {
                for key in dict.keys.sorted() {
                    context.io.stdout(key + "\n")
                }
                return 0
            }
            if let array = object as? [Any] {
                for index in array.indices {
                    context.io.stdout("\(index)\n")
                }
                return 0
            }
            return Builtins.Helpers.fail(context, "json: root value has no keys")
        case "get":
            guard let queryPath else { return 1 }
            var current: Any = object
            for segment in queryPath.split(separator: ".").map(String.init) {
                if let dict = current as? [String: Any], let next = dict[segment] {
                    current = next
                } else if let array = current as? [Any], let idx = Int(segment), array.indices.contains(idx) {
                    current = array[idx]
                } else {
                    return Builtins.Helpers.fail(context, "json: path '\(queryPath)' not found")
                }
            }
            if let str = current as? String {
                context.io.stdout(str + "\n")
            } else if current is NSNull {
                context.io.stdout("null\n")
            } else if let encoded = try? JSONSerialization.data(
                withJSONObject: current,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
            ) {
                context.io.stdout(String(decoding: encoded, as: UTF8.self) + "\n")
            } else {
                context.io.stdout("\(current)\n")
            }
            return 0
        default:
            return 1
        }
    }
}
