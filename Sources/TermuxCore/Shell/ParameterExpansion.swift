import Foundation

/// The inside of `${…}`: defaults, trimming, substitution and slicing.
///
/// Kept out of `ShellTokenizer` so the lexer stays about tokens. This is a pure
/// function from the braced text plus an environment to a string; the caller
/// supplies `expandWord` so a default value like `${A:-$B}` is expanded with
/// exactly the same rules as the rest of the line.
///
/// Two POSIX forms are honestly partial:
/// * `${VAR:=word}` returns `word` when `VAR` is unset but does **not** assign
///   it: expansion happens against a snapshot of the environment, and a
///   dictionary copy is not the shell's variable table.
/// * `${VAR:offset:length}` counts characters (Swift `Character`), which is
///   what a user means by "the first three letters" even with an emoji inside.
public enum ParameterExpansion {

    /// A `${VAR:?message}` with an unset variable. The tokenizer turns it into
    /// a lexing error so the line fails loudly instead of expanding to "".
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let message: String

        public init(_ message: String) {
            self.message = message
        }

        public var description: String { message }
    }

    public static func expand(
        _ content: String,
        environment: [String: String],
        expandWord: (String) -> String
    ) throws -> String {
        let chars = Array(content)

        // `${#name}` is the length; `${#}` and `${#@}` are the special
        // parameter itself, so the `#` is only an operator when something
        // follows it.
        if chars.first == "#", chars.count > 1 {
            let inner = String(chars.dropFirst())
            if inner == "@" || inner == "*" {
                return environment["#"] ?? "0"
            }
            let value = try expand(inner, environment: environment, expandWord: expandWord)
            return String(value.count)
        }

        var i = 0
        var name = ""
        if i < chars.count, "@*#?$!-".contains(chars[i]) {
            name = String(chars[i])
            i += 1
        } else {
            while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" {
                name.append(chars[i])
                i += 1
            }
        }

        let isSet = environment[name] != nil
        let value = environment[name] ?? ""
        guard i < chars.count else { return value }

        let rest = String(chars[i...])

        func word(after count: Int) -> String {
            expandWord(String(rest.dropFirst(count)))
        }

        // `:-`, `:`, `:=`, `:+`, `:?` and their `:`-less forms.
        if rest.hasPrefix(":-") {
            return value.isEmpty ? word(after: 2) : value
        }
        if rest.hasPrefix("-") {
            return isSet ? value : word(after: 1)
        }
        if rest.hasPrefix(":=") {
            return value.isEmpty ? word(after: 2) : value
        }
        if rest.hasPrefix("=") {
            return isSet ? value : word(after: 1)
        }
        if rest.hasPrefix(":+") {
            return value.isEmpty ? "" : word(after: 2)
        }
        if rest.hasPrefix("+") {
            return isSet ? word(after: 1) : ""
        }
        if rest.hasPrefix(":?") {
            guard !value.isEmpty else {
                let message = word(after: 2)
                throw Failure(message.isEmpty ? "\(name): parameter null or not set" : message)
            }
            return value
        }
        if rest.hasPrefix("?") {
            guard isSet else {
                let message = word(after: 1)
                throw Failure(message.isEmpty ? "\(name): parameter not set" : message)
            }
            return value
        }

        // Prefix and suffix trimming, longest or shortest.
        if rest.hasPrefix("##") {
            return trimPrefix(value, pattern: word(after: 2), longest: true)
        }
        if rest.hasPrefix("#") {
            return trimPrefix(value, pattern: word(after: 1), longest: false)
        }
        if rest.hasPrefix("%%") {
            return trimSuffix(value, pattern: word(after: 2), longest: true)
        }
        if rest.hasPrefix("%") {
            return trimSuffix(value, pattern: word(after: 1), longest: false)
        }

        // Substitution `${VAR/old/new}` and `${VAR//old/new}`.
        if rest.hasPrefix("/") {
            var body = String(rest.dropFirst())
            let all = body.hasPrefix("/")
            if all { body = String(body.dropFirst()) }
            let parts = body.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let old = expandWord(parts.first ?? "")
            let new = expandWord(parts.count > 1 ? parts[1] : "")
            guard !old.isEmpty else { return value }
            if all {
                return value.replacingOccurrences(of: old, with: new)
            }
            guard let range = value.range(of: old) else { return value }
            return value.replacingCharacters(in: range, with: new)
        }

        // Slicing `${VAR:offset}` and `${VAR:offset:length}`.
        if rest.hasPrefix(":") {
            let numbers = rest.dropFirst().split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let characters = Array(value)
            guard let offset = Int(expandWord(numbers.first ?? "")) else { return value }
            let start = offset < 0 ? max(0, characters.count + offset) : min(offset, characters.count)
            guard numbers.count > 1, let length = Int(expandWord(numbers[1])) else {
                return String(characters[start...])
            }
            let end = length < 0 ? max(start, characters.count + length) : min(start + length, characters.count)
            return String(characters[start..<max(start, end)])
        }

        // An unknown operator: return the value rather than swallowing it, so
        // `${VAR@Q}` still prints the variable.
        return value + rest
    }

    /// `${VAR#pat}` / `${VAR##pat}`: removes a matching prefix, shortest or
    /// longest.
    static func trimPrefix(_ value: String, pattern: String, longest: Bool) -> String {
        let characters = Array(value)
        let lengths = longest ? Array((0...characters.count).reversed()) : Array(0...characters.count)
        for length in lengths {
            let prefix = String(characters[0..<length])
            if Glob.matches(prefix, pattern: pattern) {
                return String(characters[length...])
            }
        }
        return value
    }

    /// `${VAR%pat}` / `${VAR%%pat}`: removes a matching suffix.
    static func trimSuffix(_ value: String, pattern: String, longest: Bool) -> String {
        let characters = Array(value)
        let lengths = longest ? Array((0...characters.count).reversed()) : Array(0...characters.count)
        for length in lengths {
            let suffix = String(characters[(characters.count - length)...])
            if Glob.matches(suffix, pattern: pattern) {
                return String(characters[0..<(characters.count - length)])
            }
        }
        return value
    }
}
