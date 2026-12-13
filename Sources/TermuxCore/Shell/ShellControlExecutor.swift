import Foundation

/// What a `break`, `continue` or `return` asked for.
///
/// The integrated shell has no unwinding exception to throw, so a compound
/// command leaves a signal on the context and each enclosing construct decides
/// whether to consume it (the loop for `break`/`continue`, the function call for
/// `return`) or to pass it further up.
public enum ShellFlowSignal: Equatable, Sendable {
    case breakLoop(levels: Int)
    case continueLoop(levels: Int)
    case `return`(status: Int32)
}

extension ShellInterpreter {

    /// Runs a parsed control-flow program.
    ///
    /// Every node re-parses its raw text with the *current* environment, so a
    /// loop body sees the variables set by the previous iteration and `$i`
    /// inside `for i in …; do echo $i; done` changes on each pass.
    @discardableResult
    public func executeNodes(_ nodes: [ShellNode], in context: ShellContext) -> Int32 {
        var status: Int32 = 0
        for node in nodes {
            if context.isCancelled {
                context.io.stderr("^C\n")
                return 130
            }
            status = executeNode(node, in: context)
            if context.requestedExit != nil { return status }
            if context.flow != nil { return status }
        }
        return status
    }

    /// Runs one line command by command, expanding each command just before
    /// it runs.
    ///
    /// This is what a POSIX shell does and what `execute(_:)` alone cannot do:
    /// that one expands the whole line first, so `y=1; echo $y` printed
    /// nothing, and `$?` was the status of the *previous* line. The structure
    /// is parsed once (no expansion), then each node is executed with the
    /// environment of that moment, so assignments, loops and functions all see
    /// what the commands before them produced.
    @discardableResult
    public func executeLine(_ line: String, in context: ShellContext) -> Int32 {
        let tokens: [ShellStructure.Token]
        do {
            tokens = try ShellStructure.tokenize(line)
        } catch {
            // An unterminated quote or `$(` is reported by the plain parser,
            // which produces the message the CLI and tests expect.
            return runSimple(line, in: context)
        }

        var parser = ShellControlFlowParser.Parser(tokens: tokens)
        let nodes: [ShellNode]
        do {
            nodes = try parser.parseList(stop: [])
        } catch {
            return runSimple(line, in: context)
        }
        return executeNodes(nodes, in: context)
    }

    /// Parses and runs one piece of raw shell text in `context`.
    ///
    /// Compound commands nest (`if` inside a loop body, `for` inside a
    /// function), so this is the same dispatch as a typed line: structure
    /// first, plain parser otherwise.
    @discardableResult
    public func runText(_ text: String, in context: ShellContext) -> Int32 {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        if let nodes = try? ShellControlFlowParser.structure(trimmed) {
            return executeNodes(nodes, in: context)
        }
        return runSimple(trimmed, in: context)
    }

    @discardableResult
    public func runSimple(_ text: String, in context: ShellContext) -> Int32 {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        // Positional parameters are visible to expansion: `$1` inside a
        // function body is the argument of that call.
        var environment = context.environment
        for (key, value) in ShellEnvironment.positionalEnvironment(context.positional) {
            environment[key] = value
        }
        do {
            let script = try ShellParser.parse(
                line: trimmed,
                environment: environment,
                home: context.home,
                lastExitCode: context.session?.lastExitCode ?? 0,
                commandSubstituter: context.session.map { session in
                    { session.substitute($0) }
                },
                pathGlobber: { pattern in
                    PathGlob.expand(pattern, filesystem: context.filesystem, home: context.home)
                }
            )
            return execute(script, in: context)
        } catch {
            context.io.stderr("\(error)\n")
            return 2
        }
    }

    @discardableResult
    private func executeNode(_ node: ShellNode, in context: ShellContext) -> Int32 {
        switch node {
        case .simple(let text):
            return runSimple(text, in: context)

        case .negate(let body):
            let status = executeNodes(body, in: context)
            return status == 0 ? 1 : 0

        case .group(let body):
            return executeNodes(body, in: context)

        case .subshell(let body):
            // A subshell cannot fork, so it is emulated: the environment and the
            // working directory are snapshotted and restored, which is the part
            // of the semantics that matters for `(cd x; ls)`.
            let savedEnvironment = context.env.values
            let savedDirectory = context.filesystem.currentDirectory
            defer {
                context.env.values = savedEnvironment
                try? context.filesystem.changeDirectory(to: savedDirectory)
            }
            return executeNodes(body, in: context)

        case .ifClause(let clauses, let elseBody):
            for clause in clauses {
                let condition = executeNodes(clause.condition, in: context)
                if context.flow != nil { return condition }
                if condition == 0 {
                    return executeNodes(clause.body, in: context)
                }
            }
            if let elseBody {
                return executeNodes(elseBody, in: context)
            }
            return 0

        case .forLoop(let variable, let words, let body):
            let items: [String]
            if let words {
                items = expandWords(words, in: context)
            } else {
                items = context.positional
            }
            var status: Int32 = 0
            for item in items {
                if context.isCancelled {
                    context.io.stderr("^C\n")
                    return 130
                }
                context.env[variable] = item
                status = executeNodes(body, in: context)
                if context.requestedExit != nil { return status }
                if let signal = context.flow {
                    switch signal {
                    case .breakLoop(let levels):
                        context.flow = levels > 1 ? .breakLoop(levels: levels - 1) : nil
                        return status
                    case .continueLoop(let levels):
                        context.flow = levels > 1 ? .continueLoop(levels: levels - 1) : nil
                        continue
                    case .return:
                        return status
                    }
                }
            }
            return status

        case .whileLoop(let condition, let body, let until):
            var status: Int32 = 0
            while true {
                if context.isCancelled {
                    context.io.stderr("^C\n")
                    return 130
                }
                let result = executeNodes(condition, in: context)
                if context.flow != nil { return result }
                let keepGoing = until ? (result != 0) : (result == 0)
                if !keepGoing { break }
                status = executeNodes(body, in: context)
                if context.requestedExit != nil { return status }
                if let signal = context.flow {
                    switch signal {
                    case .breakLoop(let levels):
                        context.flow = levels > 1 ? .breakLoop(levels: levels - 1) : nil
                        return status
                    case .continueLoop(let levels):
                        context.flow = levels > 1 ? .continueLoop(levels: levels - 1) : nil
                        continue
                    case .return:
                        return status
                    }
                }
            }
            return status

        case .caseClause(let word, let arms):
            let subject = expandWords(word, in: context).first ?? ""
            for arm in arms {
                for pattern in arm.patterns {
                    let expanded = expandWords(pattern, in: context).first ?? pattern
                    if Glob.matches(subject, pattern: expanded) {
                        return executeNodes(arm.body, in: context)
                    }
                }
            }
            return 0

        case .functionDefinition(let name, let body):
            // The body is kept as nodes, so a function defined inside a loop
            // captures the shape of its definition, and its text is expanded
            // again on every call.
            context.commandRegistry.defineFunction(name, body: body)
            return 0

        case .piped(let head, let tail):
            // The head runs with its output captured, then the tail runs with
            // that text as its standard input: the same chaining `a | b` does
            // for two simple commands.
            let collected = ShellIO.capturing()
            let savedIO = context.io
            context.io = collected.io
            let status = executeNode(head, in: context)
            context.io = savedIO
            guard context.flow == nil, context.requestedExit == nil else { return status }
            let input = collected.output()
            return runSimpleWithInput(tail, input: input, in: context)
        }
    }

    /// Runs `text` with `input` as its standard input, so a pipeline tail sees
    /// what the head produced.
    @discardableResult
    func runSimpleWithInput(_ text: String, input: String, in context: ShellContext) -> Int32 {
        let savedStdin = context.io.stdin
        let savedIO = context.io
        var io = context.io
        io.stdin = { input }
        context.io = io
        defer { context.io = savedIO; _ = savedStdin }
        return runText(text, in: context)
    }

    /// Expands a word list the way the tokenizer would, without running
    /// anything: used for `for … in a b $c`, case subjects and patterns.
    public func expandWords(_ text: String, in context: ShellContext) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let tokens = try? ShellTokenizer.tokenize(
            trimmed,
            environment: context.environment,
            home: context.home,
            lastExitCode: context.session?.lastExitCode ?? 0,
            pathGlobber: { pattern in
                PathGlob.expand(pattern, filesystem: context.filesystem, home: context.home)
            }
        ) else {
            return trimmed.split(separator: " ").map(String.init)
        }
        return tokens.compactMap {
            if case .word(let value) = $0 { return value }
            return nil
        }
    }
}

/// Shell-style pattern matching for `case`, with `*`, `?` and `[abc]`.
///
/// Implemented here rather than through a platform regex so it behaves the same
/// on every build: a POSIX glob is not a POSIX regular expression, and
/// `fnmatch` is not available on all targets.
public enum Glob {

    public static func matches(_ text: String, pattern: String) -> Bool {
        matches(Array(text), Array(pattern))
    }

    private static func matches(_ text: [Character], _ pattern: [Character]) -> Bool {
        var t = 0
        var p = 0
        var starIndex: Int?
        var starText = 0

        while t < text.count {
            if p < pattern.count, pattern[p] == "*" {
                starIndex = p
                starText = t
                p += 1
                continue
            }
            if p < pattern.count, matchesOne(text[t], at: p, pattern: pattern) {
                t += 1
                p = consume(text[t - 1], at: p, pattern: pattern) ?? p + 1
                continue
            }
            if let star = starIndex {
                p = star + 1
                starText += 1
                t = starText
                continue
            }
            return false
        }
        while p < pattern.count, pattern[p] == "*" { p += 1 }
        return p == pattern.count
    }

    private static func matchesOne(_ character: Character, at index: Int, pattern: [Character]) -> Bool {
        guard index < pattern.count else { return false }
        switch pattern[index] {
        case "?": return true
        case "[": return characterClass(character, at: index, pattern: pattern) != nil
        default: return pattern[index] == character
        }
    }

    private static func consume(_ character: Character, at index: Int, pattern: [Character]) -> Int? {
        if pattern[index] == "[" {
            guard let end = characterClass(character, at: index, pattern: pattern) else { return nil }
            return end
        }
        return nil
    }

    /// Matches `character` against the class starting at `index` (`[`), returning
    /// the index just past the closing `]`, or nil when it does not match.
    private static func characterClass(_ character: Character, at index: Int, pattern: [Character]) -> Int? {
        var i = index + 1
        var negated = false
        if i < pattern.count, pattern[i] == "!" || pattern[i] == "^" {
            negated = true
            i += 1
        }
        var matched = false
        var first = true
        while i < pattern.count, pattern[i] != "]" || first {
            first = false
            if i + 2 < pattern.count, pattern[i + 1] == "-", pattern[i + 2] != "]" {
                if character >= pattern[i], character <= pattern[i + 2] { matched = true }
                i += 3
            } else {
                if character == pattern[i] { matched = true }
                i += 1
            }
        }
        guard i < pattern.count, pattern[i] == "]" else { return nil }
        let result = negated ? !matched : matched
        return result ? i + 1 : nil
    }
}
