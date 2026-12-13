import Foundation

/// A lexical unit produced by `ShellTokenizer`.
public enum ShellToken: Equatable, Sendable {
    case word(String)
    case pipe
    case andIf
    case orIf
    case semicolon
    case background
    case redirectOutput
    case redirectAppend
    case redirectInput
    case redirectError
    case redirectErrorAppend
    case redirectErrorToOutput
    case redirectAllOutput
}

/// Splits a command line into tokens the way a POSIX shell does for the
/// subset this project supports.
///
/// Supported syntax:
/// - whitespace separation, `;`, `&&`, `||`, `|`, `&`, `#` comments
/// - redirections `>`, `>>`, `<`, `2>`, `2>>`, `2>&1`, `&>`
/// - single quotes (literal), double quotes (with `\` escapes)
/// - backslash escapes outside quotes
/// - `$NAME`, `${NAME}`, `$?`, `$((expr))` arithmetic, `$(cmd)` and `` `cmd` `` substitution
/// - `~` expansion at the start of a word
public enum ShellTokenizer {

    public enum LexError: Error, Equatable, CustomStringConvertible {
        case unterminatedSingleQuote
        case unterminatedDoubleQuote
        case trailingBackslash
        case unterminatedVariable
        case unterminatedCommandSubstitution
        /// `${VAR:?message}`: the variable is unset or null.
        case badParameter(String)

        public var description: String {
            switch self {
            case .unterminatedSingleQuote: return "unterminated single quote"
            case .unterminatedDoubleQuote: return "unterminated double quote"
            case .trailingBackslash: return "trailing backslash"
            case .unterminatedVariable: return "unterminated ${...}"
            case .unterminatedCommandSubstitution: return "unterminated command substitution"
            case .badParameter(let message): return message
            }
        }
    }

    public static func tokenize(
        _ line: String,
        environment: [String: String] = [:],
        home: String? = nil,
        lastExitCode: Int32 = 0,
        commandSubstituter: ((String) -> String)? = nil,
        pathGlobber: ((String) -> [String]?)? = nil
    ) throws -> [ShellToken] {
        let chars = Array(line)
        var tokens: [ShellToken] = []
        var buffer = ""
        var bufferStarted = false
        // True when the current word contains an unquoted wildcard, so the
        // glob is only tried on words that could actually be one.
        var bufferHasMeta = false
        var i = 0

        func flush() {
            if bufferStarted {
                if bufferHasMeta, let pathGlobber, let expanded = pathGlobber(buffer), !expanded.isEmpty {
                    for name in expanded { tokens.append(.word(name)) }
                } else {
                    tokens.append(.word(buffer))
                }
                buffer = ""
                bufferStarted = false
                bufferHasMeta = false
            }
        }

        while i < chars.count {
            let c = chars[i]

            switch c {
            case " ", "\t":
                flush()
                i += 1

            case "#" where !bufferStarted:
                while i < chars.count, chars[i] != "\n" {
                    i += 1
                }

            case "\n", ";":
                flush()
                tokens.append(.semicolon)
                i += 1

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
                flush()
                if i + 1 < chars.count, chars[i + 1] == "&" {
                    tokens.append(.andIf)
                    i += 2
                } else if i + 1 < chars.count, chars[i + 1] == ">" {
                    tokens.append(.redirectAllOutput)
                    i += 2
                } else {
                    tokens.append(.background)
                    i += 1
                }

            case "2" where !bufferStarted && i + 1 < chars.count && chars[i + 1] == ">":
                flush()
                if i + 3 < chars.count, chars[i + 2] == "&", chars[i + 3] == "1" {
                    tokens.append(.redirectErrorToOutput)
                    i += 4
                } else if i + 2 < chars.count, chars[i + 2] == ">" {
                    tokens.append(.redirectErrorAppend)
                    i += 3
                } else {
                    tokens.append(.redirectError)
                    i += 2
                }

            case ">":
                flush()
                if i + 1 < chars.count, chars[i + 1] == ">" {
                    tokens.append(.redirectAppend)
                    i += 2
                } else {
                    tokens.append(.redirectOutput)
                    i += 1
                }

            case "<":
                flush()
                tokens.append(.redirectInput)
                i += 1

            case "'":
                i += 1
                var literal = ""
                var closed = false
                while i < chars.count {
                    if chars[i] == "'" {
                        closed = true
                        i += 1
                        break
                    }
                    literal.append(chars[i])
                    i += 1
                }
                guard closed else { throw LexError.unterminatedSingleQuote }
                buffer += literal
                bufferStarted = true

            case "\"":
                i += 1
                var literal = ""
                var closed = false
                while i < chars.count {
                    let d = chars[i]
                    if d == "\"" {
                        closed = true
                        i += 1
                        break
                    }
                    if d == "\\", i + 1 < chars.count {
                        switch chars[i + 1] {
                        case "\"", "\\", "$", "`": literal.append(chars[i + 1]); i += 2
                        case "n": literal.append("\n"); i += 2
                        case "t": literal.append("\t"); i += 2
                        default: literal.append(d); i += 1
                        }
                        continue
                    }
                    if d == "$" {
                        let (value, next) = try expandDollar(
                            chars, from: i,
                            environment: environment,
                            lastExitCode: lastExitCode,
                            commandSubstituter: commandSubstituter
                        )
                        literal += value
                        i = next
                        continue
                    }
                    if d == "`" {
                        let (value, next) = try expandBacktick(
                            chars, from: i,
                            commandSubstituter: commandSubstituter
                        )
                        literal += value
                        i = next
                        continue
                    }
                    literal.append(d)
                    i += 1
                }
                guard closed else { throw LexError.unterminatedDoubleQuote }
                buffer += literal
                bufferStarted = true

            case "`":
                let (value, next) = try expandBacktick(
                    chars, from: i,
                    commandSubstituter: commandSubstituter
                )
                buffer += value
                bufferStarted = true
                i = next

            case "\\":
                guard i + 1 < chars.count else { throw LexError.trailingBackslash }
                buffer.append(chars[i + 1])
                bufferStarted = true
                i += 2

            case "$":
                let (value, next) = try expandDollar(
                    chars, from: i,
                    environment: environment,
                    lastExitCode: lastExitCode,
                    commandSubstituter: commandSubstituter
                )
                buffer += value
                bufferStarted = true
                i = next

            case "~" where !bufferStarted && (i + 1 >= chars.count || chars[i + 1] == "/" || chars[i + 1] == " "):
                buffer += home ?? environment["HOME"] ?? "~"
                bufferStarted = true
                i += 1

            default:
                if c == "*" || c == "?" || c == "[" { bufferHasMeta = true }
                buffer.append(c)
                bufferStarted = true
                i += 1
            }
        }

        flush()
        return tokens
    }

    /// Reads a `$`-introduced expansion starting at `from` and returns its value
    /// plus the index just past the reference.
    private static func expandDollar(
        _ chars: [Character],
        from start: Int,
        environment: [String: String],
        lastExitCode: Int32,
        commandSubstituter: ((String) -> String)?
    ) throws -> (String, Int) {
        let after = start + 1
        guard after < chars.count else { return ("$", start + 1) }

        if chars[after] == "?" {
            return (String(lastExitCode), after + 1)
        }

        if chars[after] == "$" {
            return ("$", after + 1)
        }

        // Positional and special parameters: $1…$9, $#, $@, $*, $0, $!.
        if chars[after].isNumber {
            var j = after
            var name = ""
            while j < chars.count, chars[j].isNumber {
                name.append(chars[j])
                j += 1
            }
            return (environment[name] ?? "", j)
        }

        if chars[after] == "#" || chars[after] == "@" || chars[after] == "*" || chars[after] == "!" {
            return (environment[String(chars[after])] ?? "", after + 1)
        }

        // Arithmetic expansion `$((expr))`.
        if after + 1 < chars.count, chars[after] == "(", chars[after + 1] == "(" {
            var j = after + 2
            var depth = 2
            var expr = ""
            while j < chars.count {
                if chars[j] == "(" {
                    depth += 1
                } else if chars[j] == ")" {
                    depth -= 1
                    if depth == 1, j + 1 < chars.count, chars[j + 1] == ")" {
                        let value = evaluateArithmetic(expr, environment: environment)
                        return (String(value), j + 2)
                    }
                }
                expr.append(chars[j])
                j += 1
            }
            throw LexError.unterminatedCommandSubstitution
        }

        // Command substitution `$(cmd)`.
        if chars[after] == "(" {
            var j = after + 1
            var depth = 1
            var inSingle = false
            var inDouble = false
            var inner = ""
            while j < chars.count {
                let c = chars[j]
                if c == "\\", !inSingle, j + 1 < chars.count {
                    inner.append(c)
                    inner.append(chars[j + 1])
                    j += 2
                    continue
                }
                if c == "'", !inDouble { inSingle.toggle() }
                else if c == "\"", !inSingle { inDouble.toggle() }
                else if !inSingle, !inDouble {
                    if c == "(" { depth += 1 }
                    else if c == ")" {
                        depth -= 1
                        if depth == 0 {
                            let raw = commandSubstituter?(inner) ?? ""
                            return (trimTrailingNewlines(raw), j + 1)
                        }
                    }
                }
                inner.append(c)
                j += 1
            }
            throw LexError.unterminatedCommandSubstitution
        }

        if chars[after] == "{" {
            var j = after + 1
            var depth = 1
            var content = ""
            var inSingle = false
            while j < chars.count {
                let c = chars[j]
                // `${X:-${Y}}` nests, so the closing brace is the matching one.
                if c == "{" && !inSingle { depth += 1 }
                if c == "}" && !inSingle {
                    depth -= 1
                    if depth == 0 { break }
                }
                if c == "'" { inSingle.toggle() }
                content.append(c)
                j += 1
            }
            guard j < chars.count else { throw LexError.unterminatedVariable }
            do {
                let value = try ParameterExpansion.expand(
                    content,
                    environment: environment,
                    expandWord: { word in
                        // A default value is a word like any other: it keeps
                        // quotes, expansions and escapes.
                        let tokens = (try? ShellTokenizer.tokenize(
                            word,
                            environment: environment,
                            lastExitCode: lastExitCode,
                            commandSubstituter: commandSubstituter
                        )) ?? []
                        return tokens.compactMap {
                            if case .word(let text) = $0 { return text }
                            return nil
                        }.joined(separator: " ")
                    }
                )
                return (value, j + 1)
            } catch let failure as ParameterExpansion.Failure {
                throw LexError.badParameter(failure.message)
            }
        }

        var j = after
        var name = ""
        while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" {
            name.append(chars[j])
            j += 1
        }

        guard !name.isEmpty else { return ("$", after) }
        return (environment[name] ?? "", j)
    }

    private static func expandBacktick(
        _ chars: [Character],
        from start: Int,
        commandSubstituter: ((String) -> String)?
    ) throws -> (String, Int) {
        var j = start + 1
        var inner = ""
        while j < chars.count {
            if chars[j] == "\\", j + 1 < chars.count, chars[j + 1] == "`" {
                inner.append("`")
                j += 2
                continue
            }
            if chars[j] == "`" {
                let raw = commandSubstituter?(inner) ?? ""
                return (trimTrailingNewlines(raw), j + 1)
            }
            inner.append(chars[j])
            j += 1
        }
        throw LexError.unterminatedCommandSubstitution
    }

    private static func trimTrailingNewlines(_ text: String) -> String {
        var result = text
        while result.hasSuffix("\n") || result.hasSuffix("\r") {
            result.removeLast()
        }
        return result
    }

    /// Evaluates simple integer arithmetic (`+`, `-`, `*`, `/`, `%`, parentheses,
    /// and variable names). Keeps `$((...))` safe and deterministic.
    private static func evaluateArithmetic(_ expr: String, environment: [String: String]) -> Int {
        let chars = Array(expr)
        var pos = 0

        func skipSpaces() {
            while pos < chars.count, chars[pos].isWhitespace { pos += 1 }
        }

        func parseExpression() -> Int {
            var value = parseTerm()
            while true {
                skipSpaces()
                guard pos < chars.count else { break }
                if chars[pos] == "+" {
                    pos += 1
                    value &+= parseTerm()
                } else if chars[pos] == "-" {
                    pos += 1
                    value &-= parseTerm()
                } else {
                    break
                }
            }
            return value
        }

        func parseTerm() -> Int {
            var value = parseFactor()
            while true {
                skipSpaces()
                guard pos < chars.count else { break }
                let op = chars[pos]
                if op == "*" {
                    pos += 1
                    value &*= parseFactor()
                } else if op == "/" {
                    pos += 1
                    let rhs = parseFactor()
                    value = rhs == 0 ? 0 : value / rhs
                } else if op == "%" {
                    pos += 1
                    let rhs = parseFactor()
                    value = rhs == 0 ? 0 : value % rhs
                } else {
                    break
                }
            }
            return value
        }

        func parseFactor() -> Int {
            skipSpaces()
            guard pos < chars.count else { return 0 }
            if chars[pos] == "+" {
                pos += 1
                return parseFactor()
            }
            if chars[pos] == "-" {
                pos += 1
                return -parseFactor()
            }
            if chars[pos] == "(" {
                pos += 1
                let val = parseExpression()
                skipSpaces()
                if pos < chars.count, chars[pos] == ")" { pos += 1 }
                return val
            }
            if chars[pos].isNumber {
                var num = ""
                while pos < chars.count, chars[pos].isNumber {
                    num.append(chars[pos])
                    pos += 1
                }
                return Int(num) ?? 0
            }
            if chars[pos] == "$" { pos += 1 }
            // A name may start with a digit: in `$(($1 + 2))` the parameter is
            // `1`, and reading only letters turned every positional parameter
            // into 0.
            if pos < chars.count, chars[pos].isLetter || chars[pos].isNumber || chars[pos] == "_" {
                var name = ""
                while pos < chars.count, chars[pos].isLetter || chars[pos].isNumber || chars[pos] == "_" {
                    name.append(chars[pos])
                    pos += 1
                }
                return Int(environment[name] ?? "") ?? 0
            }
            return 0
        }

        return parseExpression()
    }
}
