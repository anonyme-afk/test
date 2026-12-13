import Foundation

/// Here-documents (`<<EOF`) and here-strings (`<<<word`).
///
/// A here-document is not a token on its line: the body starts on the *next*
/// line and ends at the delimiter. So the text is split first into the command
/// lines and the bodies they collect, and the tokenizer then receives the bodies
/// in the order the delimiters appeared.
///
/// POSIX details this keeps:
/// * `<<-` strips leading tabs from the body and from the delimiter line;
/// * a quoted delimiter (`<<'EOF'`, `<<"EOF"`, `<<\EOF`) disables expansion in
///   the body, an unquoted one enables `$…` and backticks;
/// * several here-documents on one line are read in the order they appear.
public enum HereDocument {

    /// One collected body.
    public struct Body: Equatable, Sendable {
        public var text: String
        /// True when the delimiter was quoted: the body is taken literally.
        public var quoted: Bool

        public init(text: String, quoted: Bool) {
            self.text = text
            self.quoted = quoted
        }
    }

    public struct Result: Equatable, Sendable {
        /// The text with every body line removed.
        public var commandText: String
        public var bodies: [Body]
        /// True when a delimiter was still awaited at the end of the text.
        public var incomplete: Bool

        public init(commandText: String, bodies: [Body], incomplete: Bool) {
            self.commandText = commandText
            self.bodies = bodies
            self.incomplete = incomplete
        }
    }

    /// Splits `text` into the part the shell still parses and the bodies.
    public static func split(_ text: String) -> Result {
        var commandLines: [String] = []
        var bodies: [Body] = []
        var pending: [(delimiter: String, stripTabs: Bool, quoted: Bool, lines: [String])] = []
        var incomplete = false

        var lines = text.components(separatedBy: "\n")
        // A text ending in "\n" has a trailing empty component that is not a
        // line of its own.
        let hadTrailingNewline = lines.last == ""
        if hadTrailingNewline { lines.removeLast() }

        var index = 0
        while index < lines.count {
            var line = lines[index]
            index += 1
            if line.hasSuffix("\r") { line.removeLast() }

            if !pending.isEmpty {
                let delimiter = pending[0].delimiter
                let candidate = pending[0].stripTabs
                    ? String(line.drop { $0 == "\t" })
                    : line
                if candidate == delimiter {
                    bodies.append(Body(
                        text: pending[0].lines.joined(separator: "\n"),
                        quoted: pending[0].quoted
                    ))
                    pending.removeFirst()
                } else {
                    pending[0].lines.append(line)
                }
                continue
            }

            commandLines.append(line)
            pending += scanDelimiters(in: line)
        }

        if !pending.isEmpty {
            incomplete = true
            // Rewind: the bodies collected so far belong to an unfinished
            // command, so nothing is run and the session asks for more input.
            for entry in pending {
                bodies.append(Body(text: entry.lines.joined(separator: "\n"), quoted: entry.quoted))
            }
        }

        var commandText = commandLines.joined(separator: "\n")
        if hadTrailingNewline && commandText.isEmpty == false { commandText += "\n" }
        return Result(commandText: commandText, bodies: bodies, incomplete: incomplete)
    }

    /// Finds the `<<` delimiters of one command line, ignoring quoted text,
    /// `<<<` (a here-string has no body) and `2<<` style numbers.
    static func scanDelimiters(in line: String) -> [(delimiter: String, stripTabs: Bool, quoted: Bool, lines: [String])] {
        let chars = Array(line)
        var found: [(delimiter: String, stripTabs: Bool, quoted: Bool, lines: [String])] = []
        var i = 0
        var inSingle = false
        var inDouble = false

        while i < chars.count {
            let c = chars[i]
            if c == "\\" && !inSingle {
                i += 2
                continue
            }
            if c == "'" && !inDouble {
                inSingle.toggle()
                i += 1
                continue
            }
            if c == "\"" && !inSingle {
                inDouble.toggle()
                i += 1
                continue
            }
            if inSingle || inDouble {
                i += 1
                continue
            }
            guard c == "<", i + 1 < chars.count, chars[i + 1] == "<" else {
                i += 1
                continue
            }
            var j = i + 2
            // `<<<` is a here-string: the word stays on the line.
            if j < chars.count, chars[j] == "<" {
                i = j + 1
                continue
            }
            var stripTabs = false
            if j < chars.count, chars[j] == "-" {
                stripTabs = true
                j += 1
            }
            while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }

            var delimiter = ""
            var quoted = false
            while j < chars.count {
                let d = chars[j]
                if d == "'" {
                    quoted = true
                    j += 1
                    while j < chars.count, chars[j] != "'" {
                        delimiter.append(chars[j])
                        j += 1
                    }
                    if j < chars.count { j += 1 }
                    continue
                }
                if d == "\"" {
                    quoted = true
                    j += 1
                    while j < chars.count, chars[j] != "\"" {
                        if chars[j] == "\\", j + 1 < chars.count {
                            delimiter.append(chars[j + 1])
                            j += 2
                            continue
                        }
                        delimiter.append(chars[j])
                        j += 1
                    }
                    if j < chars.count { j += 1 }
                    continue
                }
                if d == "\\" {
                    quoted = true
                    if j + 1 < chars.count {
                        delimiter.append(chars[j + 1])
                        j += 2
                    } else {
                        j += 1
                    }
                    continue
                }
                if d == " " || d == "\t" || d == ";" || d == "|" || d == "&" || d == "<" || d == ">" || d == "(" || d == ")" {
                    break
                }
                delimiter.append(d)
                j += 1
            }
            if !delimiter.isEmpty {
                found.append((delimiter, stripTabs, quoted, []))
            }
            i = j
        }
        return found
    }

    /// Rewrites `<<DELIM` and `<<<word` into a single `< key` redirect, where
    /// `key` is an entry of the returned body table.
    ///
    /// Keeping the bodies out of the filesystem is what makes this work
    /// identically on the in-memory and the sandboxed filesystem, and it means
    /// a here-document never leaves a temporary file behind.
    public static func rewrite(
        _ text: String,
        environment: [String: String],
        home: String?,
        lastExitCode: Int32,
        commandSubstituter: ((String) -> String)? = nil
    ) -> (text: String, bodies: [String: String], incomplete: Bool) {
        let split = HereDocument.split(text)
        var bodies: [String: String] = [:]
        var counter = 0

        var result = ""
        var remaining = Array(split.bodies[...])
        let chars = Array(split.commandText)
        var i = 0
        var inSingle = false
        var inDouble = false

        while i < chars.count {
            let c = chars[i]
            if c == "\\" && !inSingle {
                result.append(c)
                if i + 1 < chars.count { result.append(chars[i + 1]) }
                i += 2
                continue
            }
            if c == "'" && !inDouble { inSingle.toggle() }
            if c == "\"" && !inSingle { inDouble.toggle() }
            guard !inSingle, !inDouble, c == "<", i + 1 < chars.count, chars[i + 1] == "<" else {
                result.append(c)
                i += 1
                continue
            }

            var j = i + 2
            let hereString = j < chars.count && chars[j] == "<"
            if hereString { j += 1 }
            var stripTabs = false
            if !hereString, j < chars.count, chars[j] == "-" {
                stripTabs = true
                j += 1
            }
            while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }

            if hereString {
                var word = ""
                var k = j
                while k < chars.count, !" \t;|&<>()\n".contains(chars[k]) {
                    word.append(chars[k])
                    k += 1
                }
                let expanded = expandWord(
                    word,
                    environment: environment,
                    home: home,
                    lastExitCode: lastExitCode,
                    commandSubstituter: commandSubstituter
                )
                let key = "__toish_here_" + String(counter)
                counter += 1
                bodies[key] = expanded + "\n"
                result += "< " + key
                i = k
                continue
            }

            var k = j
            while k < chars.count {
                let d = chars[k]
                if d == "'" {
                    k += 1
                    while k < chars.count, chars[k] != "'" { k += 1 }
                    if k < chars.count { k += 1 }
                    continue
                }
                if d == "\"" {
                    k += 1
                    while k < chars.count, chars[k] != "\"" { k += 1 }
                    if k < chars.count { k += 1 }
                    continue
                }
                if d == " " || d == "\t" || d == ";" || d == "|" || d == "&" || d == "<" || d == ">" || d == "\n" || d == "(" || d == ")" {
                    break
                }
                k += 1
            }

            if let body = remaining.first {
                remaining.removeFirst()
                let key = "__toish_here_" + String(counter)
                counter += 1
                var content = body.text
                if stripTabs {
                    content = content
                        .components(separatedBy: "\n")
                        .map { String($0.drop { $0 == "\t" }) }
                        .joined(separator: "\n")
                }
                if !body.quoted {
                    content = expandBody(
                        content,
                        environment: environment,
                        home: home,
                        lastExitCode: lastExitCode,
                        commandSubstituter: commandSubstituter
                    )
                }
                bodies[key] = content
                result += "< " + key
            }
            i = k
        }

        return (result, bodies, split.incomplete)
    }

    /// `$…` and backtick expansion inside an unquoted here-document body.
    /// Quote characters are literal there, which is what POSIX says; the body is
    /// therefore wrapped in double quotes for the tokenizer, with its own `"`
    /// replaced by a sentinel so the wrapper stays balanced.
    static func expandBody(
        _ body: String,
        environment: [String: String],
        home: String?,
        lastExitCode: Int32,
        commandSubstituter: ((String) -> String)?
    ) -> String {
        let sentinel = "\u{0}"
        let escaped = body.replacingOccurrences(of: "\"", with: sentinel)
        guard let tokens = try? ShellTokenizer.tokenize(
            "\"" + escaped + "\"",
            environment: environment,
            home: home,
            lastExitCode: lastExitCode,
            commandSubstituter: commandSubstituter
        ) else {
            return body
        }
        let expanded = tokens.compactMap { token -> String? in
            if case .word(let text) = token { return text }
            return nil
        }.joined()
        return expanded.replacingOccurrences(of: sentinel, with: "\"")
    }

    /// Expands one word with the shell's rules (quotes, `$…`, `~`).
    private static func expandWord(
        _ word: String,
        environment: [String: String],
        home: String?,
        lastExitCode: Int32,
        commandSubstituter: ((String) -> String)?
    ) -> String {
        guard let tokens = try? ShellTokenizer.tokenize(
            word,
            environment: environment,
            home: home,
            lastExitCode: lastExitCode,
            commandSubstituter: commandSubstituter
        ) else {
            return word
        }
        return tokens.compactMap { token -> String? in
            if case .word(let text) = token { return text }
            return nil
        }.joined(separator: " ")
    }
}
