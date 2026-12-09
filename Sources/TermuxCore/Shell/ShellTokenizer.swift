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
}

/// Splits a command line into tokens the way a POSIX shell does for the
/// subset this project supports.
///
/// Supported syntax:
/// - whitespace separation, `;`, `&&`, `||`, `|`, `&`
/// - single quotes (literal), double quotes (with `\` escapes)
/// - backslash escapes outside quotes
/// - `$NAME` and `${NAME}` expansion, plus `$?`
/// - `~` expansion at the start of a word
///
/// Deliberately unsupported (documented, not silently wrong): command
/// substitution `$(...)`, arithmetic `$((...))`, here-documents, brace
/// expansion, and globbing (globbing is done by the builtins that accept
/// patterns). A profile that needs those should use a real shell through the
/// `external` backend.
public enum ShellTokenizer {

    public enum LexError: Error, Equatable, CustomStringConvertible {
        case unterminatedSingleQuote
        case unterminatedDoubleQuote
        case trailingBackslash
        case unterminatedVariable

        public var description: String {
            switch self {
            case .unterminatedSingleQuote: return "unterminated single quote"
            case .unterminatedDoubleQuote: return "unterminated double quote"
            case .trailingBackslash: return "trailing backslash"
            case .unterminatedVariable: return "unterminated ${...}"
            }
        }
    }

    public static func tokenize(
        _ line: String,
        environment: [String: String] = [:],
        home: String? = nil,
        lastExitCode: Int32 = 0
    ) throws -> [ShellToken] {
        let chars = Array(line)
        var tokens: [ShellToken] = []
        var buffer = ""
        var bufferStarted = false
        var i = 0

        func flush() {
            if bufferStarted {
                tokens.append(.word(buffer))
                buffer = ""
                bufferStarted = false
            }
        }

        while i < chars.count {
            let c = chars[i]

            switch c {
            case " ", "\t":
                flush()
                i += 1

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
                } else {
                    tokens.append(.background)
                    i += 1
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
                        let (value, next) = expandVariable(
                            chars, from: i,
                            environment: environment,
                            lastExitCode: lastExitCode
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

            case "\\":
                guard i + 1 < chars.count else { throw LexError.trailingBackslash }
                buffer.append(chars[i + 1])
                bufferStarted = true
                i += 2

            case "$":
                let (value, next) = expandVariable(
                    chars, from: i,
                    environment: environment,
                    lastExitCode: lastExitCode
                )
                buffer += value
                bufferStarted = true
                i = next

            case "~" where !bufferStarted && (i + 1 >= chars.count || chars[i + 1] == "/" || chars[i + 1] == " "):
                buffer += home ?? environment["HOME"] ?? "~"
                bufferStarted = true
                i += 1

            default:
                buffer.append(c)
                bufferStarted = true
                i += 1
            }
        }

        flush()
        return tokens
    }

    /// Reads a `$`-introduced variable starting at `from` and returns its value
    /// plus the index just past the reference.
    private static func expandVariable(
        _ chars: [Character],
        from start: Int,
        environment: [String: String],
        lastExitCode: Int32
    ) -> (String, Int) {
        let after = start + 1
        guard after < chars.count else { return ("$", start + 1) }

        if chars[after] == "?" {
            return (String(lastExitCode), after + 1)
        }

        if chars[after] == "$" {
            return ("$", after + 1)
        }

        if chars[after] == "{" {
            var j = after + 1
            var name = ""
            while j < chars.count, chars[j] != "}" {
                name.append(chars[j])
                j += 1
            }
            guard j < chars.count else { return ("${" + name, j) }
            return (environment[name] ?? "", j + 1)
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
}
