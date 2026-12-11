import Foundation

/// One `if`/`elif` branch: a condition and the body that runs when it succeeds.
public struct IfClause: Equatable, Sendable {
    public var condition: [ShellNode]
    public var body: [ShellNode]

    public init(condition: [ShellNode], body: [ShellNode]) {
        self.condition = condition
        self.body = body
    }
}

/// One `case` arm: the patterns that select it and its body.
public struct CaseArm: Equatable, Sendable {
    public var patterns: [String]
    public var body: [ShellNode]

    public init(patterns: [String], body: [ShellNode]) {
        self.patterns = patterns
        self.body = body
    }
}

/// A compound command.
///
/// Simple commands are kept as **raw shell text**, not as expanded words. That
/// is deliberate: a loop body must be expanded again on every iteration, and a
/// function body on every call, so the parser stores the source and the
/// interpreter re-parses it with the environment of that moment. Compound
/// commands nested inside a body are parsed into nodes, so `if` inside `for`
/// works as it does in a real shell.
public indirect enum ShellNode: Equatable, Sendable {
    /// A run of ordinary commands, as source text.
    case simple(String)
    case ifClause(clauses: [IfClause], elseBody: [ShellNode]?)
    case forLoop(variable: String, words: String?, body: [ShellNode])
    case whileLoop(condition: [ShellNode], body: [ShellNode], until: Bool)
    case caseClause(word: String, arms: [CaseArm])
    case functionDefinition(name: String, body: [ShellNode])
    case group([ShellNode])
    case subshell([ShellNode])
    case negate([ShellNode])
    /// A compound command feeding a pipeline, as in
    /// `for f in *; do echo $f; done | grep x`. The tail is raw text run with
    /// the head's output as its standard input.
    case piped(head: ShellNode, tail: String)
}

public enum ShellStructureError: Error, Equatable, CustomStringConvertible {
    /// The text ends in the middle of a construct: a quote, a `$(`, an `if`
    /// without `fi`. The caller should ask for another line.
    case incomplete
    case unexpected(String)

    public var description: String {
        switch self {
        case .incomplete: return "unexpected end of input"
        case .unexpected(let detail): return "syntax error: \(detail)"
        }
    }
}

/// A structural lexer.
///
/// It does **not** expand anything: each word is the raw source slice, quotes
/// and `$` included, so joining the tokens back with spaces reproduces a
/// command line with exactly the same meaning. It only understands enough to
/// find the boundaries that matter for control flow: `;`, `&`, `&&`, `||`, `|`,
/// `(`, `)` and `;;`, plus the quotes and substitutions that can hide them.
public enum ShellStructure {

    public enum Token: Equatable, Sendable {
        case word(String)
        case semicolon
        case background
        case andIf
        case orIf
        case pipe
        case doubleSemicolon
        case leftParen
        case rightParen
    }

    public static func tokenize(_ line: String) throws -> [Token] {
        let chars = Array(line)
        var tokens: [Token] = []
        var buffer = ""
        var started = false
        var i = 0

        func flush() {
            if started {
                tokens.append(.word(buffer))
                buffer = ""
                started = false
            }
        }

        while i < chars.count {
            let c = chars[i]

            switch c {
            case " ", "\t":
                flush()
                i += 1

            case "\n":
                flush()
                // A newline separates commands like `;`, but a run of them must
                // not produce empty commands.
                if tokens.last != .semicolon { tokens.append(.semicolon) }
                i += 1

            case "#" where !started:
                while i < chars.count, chars[i] != "\n" { i += 1 }

            case ";":
                flush()
                if i + 1 < chars.count, chars[i + 1] == ";" {
                    tokens.append(.doubleSemicolon)
                    i += 2
                } else {
                    tokens.append(.semicolon)
                    i += 1
                }

            case "|":
                flush()
                if i + 1 < chars.count, chars[i + 1] == "|" {
                    tokens.append(.orIf)
                    i += 2
                } else {
                    tokens.append(.pipe)
                    i += 1
                }

            case "&":
                // `2>&1` and `&>file` contain an `&` that belongs to a
                // redirection, not to backgrounding.
                let previous = buffer.last
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                if previous == ">" || next == ">" {
                    buffer.append(c)
                    started = true
                    i += 1
                } else if next == "&" {
                    flush()
                    tokens.append(.andIf)
                    i += 2
                } else {
                    flush()
                    tokens.append(.background)
                    i += 1
                }

            case ">", "<":
                // Kept inside the word so `2>&1`, `&>`, `>>` and `>file` stay
                // together: the plain tokenizer is the one that decides what
                // they mean.
                buffer.append(c)
                started = true
                i += 1

            case "(":
                flush()
                tokens.append(.leftParen)
                i += 1

            case ")":
                flush()
                tokens.append(.rightParen)
                i += 1

            case "'":
                buffer.append(c)
                i += 1
                var closed = false
                while i < chars.count {
                    buffer.append(chars[i])
                    if chars[i] == "'" { closed = true; i += 1; break }
                    i += 1
                }
                guard closed else { throw ShellStructureError.incomplete }
                started = true

            case "\"":
                buffer.append(c)
                i += 1
                var closed = false
                while i < chars.count {
                    if chars[i] == "\\", i + 1 < chars.count {
                        buffer.append(chars[i])
                        buffer.append(chars[i + 1])
                        i += 2
                        continue
                    }
                    buffer.append(chars[i])
                    if chars[i] == "\"" { closed = true; i += 1; break }
                    i += 1
                }
                guard closed else { throw ShellStructureError.incomplete }
                started = true

            case "\\":
                guard i + 1 < chars.count else { throw ShellStructureError.incomplete }
                buffer.append(chars[i])
                buffer.append(chars[i + 1])
                started = true
                i += 2

            case "$" where i + 1 < chars.count && chars[i + 1] == "(":
                var depth = 0
                var j = i + 1
                var closed = false
                while j < chars.count {
                    if chars[j] == "(" { depth += 1 }
                    else if chars[j] == ")" {
                        depth -= 1
                        if depth == 0 { closed = true; j += 1; break }
                    }
                    j += 1
                }
                guard closed else { throw ShellStructureError.incomplete }
                buffer.append(contentsOf: chars[i..<j])
                started = true
                i = j

            case "`":
                buffer.append(c)
                i += 1
                var closed = false
                while i < chars.count {
                    if chars[i] == "\\", i + 1 < chars.count {
                        buffer.append(chars[i]); buffer.append(chars[i + 1]); i += 2
                        continue
                    }
                    buffer.append(chars[i])
                    if chars[i] == "`" { closed = true; i += 1; break }
                    i += 1
                }
                guard closed else { throw ShellStructureError.incomplete }
                started = true

            default:
                buffer.append(c)
                started = true
                i += 1
            }
        }

        flush()
        return tokens
    }
}

/// Parses control-flow constructs out of structural tokens.
///
/// The result keeps only the *shape* of the program: conditions and bodies are
/// node lists, and every ordinary command inside them is the raw text it was
/// written as. The interpreter runs that text again through the normal parser,
/// which is what makes `$x` inside a loop expand per iteration instead of once
/// when the line was read.
public enum ShellControlFlowParser {

    /// Words that open a compound command when they appear in command position.
    static let openers: Set<String> = ["if", "for", "while", "until", "case", "function", "{", "!", "("]

    /// Parses a line into nodes, returning nil when it holds no compound
    /// command (the caller then keeps the plain tokenizer/parser path).
    public static func structure(_ line: String) throws -> [ShellNode]? {
        let tokens = try ShellStructure.tokenize(line)
        guard isCompound(tokens) else { return nil }
        return try parse(tokens)
    }

    public static func isCompound(_ tokens: [ShellStructure.Token]) -> Bool {
        var atCommandStart = true
        for token in tokens {
            switch token {
            case .word(let text):
                if atCommandStart {
                    if openers.contains(text) { return true }
                    atCommandStart = false
                }
            case .leftParen:
                // Either a subshell or a function definition `name ()`.
                return true
            case .semicolon, .background, .andIf, .orIf, .pipe, .doubleSemicolon:
                atCommandStart = true
            case .rightParen:
                atCommandStart = true
            }
        }
        return false
    }

    /// Parses tokens that `isCompound` accepted. Throws `.incomplete` when the
    /// text ends inside an unclosed construct, so an interactive session can
    /// ask for the next line instead of reporting a syntax error.
    public static func parse(_ tokens: [ShellStructure.Token]) throws -> [ShellNode] {
        var parser = Parser(tokens: tokens)
        return try parser.parseList(stop: [])
    }

    public struct Parser {
        public let tokens: [ShellStructure.Token]
        public var index = 0

        public init(tokens: [ShellStructure.Token]) {
            self.tokens = tokens
        }

        var isAtEnd: Bool { index >= tokens.count }

        func peek() -> ShellStructure.Token? {
            index < tokens.count ? tokens[index] : nil
        }

        func peekWord() -> String? {
            if case .word(let text)? = peek() { return text }
            return nil
        }

        mutating func skipSeparators() {
            while index < tokens.count {
                if case .semicolon = tokens[index] { index += 1; continue }
                break
            }
        }

        mutating func expectWord(_ keyword: String) throws {
            skipSeparators()
            guard let word = peekWord(), word == keyword else {
                if isAtEnd { throw ShellStructureError.incomplete }
                throw ShellStructureError.unexpected("expected '\(keyword)'")
            }
            index += 1
        }

        /// Consumes commands until a stop word (in command position), a
        /// `;;`, a `)`, or the end of the tokens.
        public mutating func parseList(stop: Set<String>) throws -> [ShellNode] {
            var nodes: [ShellNode] = []
            var pending: [ShellStructure.Token] = []

            func flushPending() {
                defer { pending.removeAll() }
                // A body like `{ echo hi; }` keeps its trailing separator, which
                // the plain parser would read as an empty command.
                while case .semicolon? = pending.last { pending.removeLast() }
                while case .semicolon? = pending.first { pending.removeFirst() }
                guard !pending.isEmpty else { return }
                let text = ShellControlFlowParser.render(pending)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    nodes.append(.simple(text))
                }
            }

            /// A stop word only counts at the start of a command, so
            /// `echo fi` is not the end of an `if`.
            func atCommandStart() -> Bool {
                guard case .word? = peek() else { return false }
                guard let last = pending.last else { return true }
                switch last {
                case .semicolon, .background, .andIf, .orIf, .pipe, .doubleSemicolon, .leftParen:
                    return true
                default:
                    return false
                }
            }

            skipSeparators()
            while index < tokens.count {
                let token = tokens[index]
                switch token {
                case .word(let text):
                    if atCommandStart(), stop.contains(text) {
                        flushPending()
                        return nodes
                    }
                    if openers.contains(text) {
                        flushPending()
                        let command = try parseCommand()
                        nodes.append(try attachPipeline(to: command))
                        continue
                    }
                    pending.append(token)
                    index += 1
                case .leftParen:
                    // `name () { … }` is a function definition: the word just
                    // collected is its name, not a command.
                    if case .word(let name)? = pending.last,
                       index + 1 < tokens.count,
                       case .rightParen = tokens[index + 1] {
                        pending.removeLast()
                        flushPending()
                        index += 2
                        skipSeparators()
                        nodes.append(try parseFunctionBody(named: name))
                        continue
                    }
                    flushPending()
                    nodes.append(try attachPipeline(to: try parseCommand()))
                case .rightParen, .doubleSemicolon:
                    // Belongs to the enclosing construct.
                    flushPending()
                    return nodes
                case .semicolon:
                    // A `;` ends a command: each side is expanded when it runs,
                    // so `y=1; echo $y` prints. `&&`, `||` and `|` stay glued to
                    // the next command, because their meaning depends on it.
                    index += 1
                    flushPending()
                case .background:
                    pending.append(token)
                    index += 1
                    flushPending()
                case .andIf, .orIf, .pipe:
                    pending.append(token)
                    index += 1
                }
            }
            flushPending()
            return nodes
        }

        /// If a `|` follows the compound command just parsed, gathers the rest
        /// of that pipeline into a `.piped` node.
        ///
        /// Without this, `for … done | grep x` printed everything: the loop and
        /// the filter were two separate commands, so the pipe had nothing to
        /// connect.
        mutating func attachPipeline(to head: ShellNode) throws -> ShellNode {
            var collected: [ShellStructure.Token] = []
            while let token = peek(), token == .pipe {
                collected.append(token)
                index += 1
                while index < tokens.count {
                    if case .semicolon = tokens[index] { break }
                    collected.append(tokens[index])
                    index += 1
                }
            }
            guard !collected.isEmpty else { return head }
            // Drop the leading `|`: the tail is what runs after the head.
            let tail = ShellControlFlowParser.render(Array(collected.dropFirst()))
            return .piped(head: head, tail: tail)
        }

        mutating func parseCommand() throws -> ShellNode {
            guard let token = peek() else { throw ShellStructureError.incomplete }
            switch token {
            case .leftParen:
                index += 1
                let body = try parseList(stop: [")"])
                guard case .rightParen? = peek() else {
                    if isAtEnd { throw ShellStructureError.incomplete }
                    throw ShellStructureError.unexpected("expected ')'")
                }
                index += 1
                return .subshell(body)
            case .word(let word):
                switch word {
                case "if": return try parseIf()
                case "for": return try parseFor()
                case "while": return try parseWhile(until: false)
                case "until": return try parseWhile(until: true)
                case "case": return try parseCase()
                case "function":
                    index += 1
                    guard let name = peekWord() else {
                        throw isAtEnd ? ShellStructureError.incomplete : ShellStructureError.unexpected("expected a function name")
                    }
                    index += 1
                    if case .leftParen? = peek() {
                        index += 1
                        if case .rightParen? = peek() { index += 1 }
                    }
                    skipSeparators()
                    return try parseFunctionBody(named: name)
                case "{":
                    index += 1
                    let body = try parseList(stop: ["}"])
                    try expectWord("}")
                    return .group(body)
                case "!":
                    index += 1
                    let body = try parseList(stop: [])
                    return .negate(body)
                default:
                    throw ShellStructureError.unexpected("unexpected word '\(word)'")
                }
            default:
                throw ShellStructureError.unexpected("unexpected token")
            }
        }

        mutating func parseFunctionBody(named name: String) throws -> ShellNode {
            guard let next = peek() else { throw ShellStructureError.incomplete }
            switch next {
            case .word("{"):
                index += 1
                let body = try parseList(stop: ["}"])
                try expectWord("}")
                return .functionDefinition(name: name, body: body)
            case .leftParen:
                index += 1
                let body = try parseList(stop: [")"])
                guard case .rightParen? = peek() else { throw ShellStructureError.incomplete }
                index += 1
                return .functionDefinition(name: name, body: body)
            default:
                throw ShellStructureError.unexpected("expected a function body")
            }
        }

        mutating func parseIf() throws -> ShellNode {
            index += 1 // if
            var clauses: [IfClause] = []
            var condition = try parseList(stop: ["then"])
            try expectWord("then")
            var body = try parseList(stop: ["elif", "else", "fi"])
            clauses.append(IfClause(condition: condition, body: body))

            while let word = peekWord(), word == "elif" {
                index += 1
                condition = try parseList(stop: ["then"])
                try expectWord("then")
                body = try parseList(stop: ["elif", "else", "fi"])
                clauses.append(IfClause(condition: condition, body: body))
            }

            var elseBody: [ShellNode]?
            if let word = peekWord(), word == "else" {
                index += 1
                elseBody = try parseList(stop: ["fi"])
            }
            try expectWord("fi")
            return .ifClause(clauses: clauses, elseBody: elseBody)
        }

        mutating func parseFor() throws -> ShellNode {
            index += 1 // for
            guard let name = peekWord(), !name.isEmpty else {
                throw isAtEnd ? ShellStructureError.incomplete : ShellStructureError.unexpected("expected a loop variable")
            }
            index += 1
            var words: String?
            if let word = peekWord(), word == "in" {
                index += 1
                var collected: [ShellStructure.Token] = []
                while index < tokens.count {
                    if case .semicolon = tokens[index] { break }
                    collected.append(tokens[index])
                    index += 1
                }
                words = ShellControlFlowParser.render(collected)
            }
            skipSeparators()
            try expectWord("do")
            let body = try parseList(stop: ["done"])
            try expectWord("done")
            return .forLoop(variable: name, words: words, body: body)
        }

        mutating func parseWhile(until: Bool) throws -> ShellNode {
            index += 1
            let condition = try parseList(stop: ["do"])
            try expectWord("do")
            let body = try parseList(stop: ["done"])
            try expectWord("done")
            return .whileLoop(condition: condition, body: body, until: until)
        }

        mutating func parseCase() throws -> ShellNode {
            index += 1 // case
            var subjectTokens: [ShellStructure.Token] = []
            while let token = peek() {
                if case .word("in") = token { break }
                if case .semicolon = token { break }
                subjectTokens.append(token)
                index += 1
            }
            let subject = ShellControlFlowParser.render(subjectTokens)
            try expectWord("in")
            var arms: [CaseArm] = []

            skipSeparators()
            while index < tokens.count {
                if let word = peekWord(), word == "esac" { break }
                var patterns: [String] = []
                var current: [ShellStructure.Token] = []
                var closed = false
                while index < tokens.count {
                    let token = tokens[index]
                    if case .rightParen = token { closed = true; index += 1; break }
                    if case .pipe = token {
                        patterns.append(ShellControlFlowParser.render(current))
                        current.removeAll()
                        index += 1
                        continue
                    }
                    current.append(token)
                    index += 1
                }
                guard closed else { throw ShellStructureError.incomplete }
                patterns.append(ShellControlFlowParser.render(current))
                let body = try parseList(stop: ["esac"])
                arms.append(CaseArm(patterns: patterns.filter { !$0.isEmpty }, body: body))
                if case .doubleSemicolon? = peek() { index += 1 }
                skipSeparators()
            }
            try expectWord("esac")
            return .caseClause(word: subject, arms: arms)
        }
    }

    /// Joins tokens back into source text. Words keep their original quoting,
    /// so the result means exactly what the user typed.
    static func render(_ tokens: [ShellStructure.Token]) -> String {
        var parts: [String] = []
        for token in tokens {
            switch token {
            case .word(let text): parts.append(text)
            case .semicolon: parts.append(";")
            case .background: parts.append("&")
            case .andIf: parts.append("&&")
            case .orIf: parts.append("||")
            case .pipe: parts.append("|")
            case .doubleSemicolon: parts.append(";;")
            case .leftParen: parts.append("(")
            case .rightParen: parts.append(")")
            }
        }
        return parts.joined(separator: " ")
    }
}
