import Foundation

/// Pathname expansion: turning an unquoted `*.swift` into the names that
/// actually exist.
///
/// The tokenizer does not know about files, so it takes this as an injected
/// closure, exactly like command substitution. `ShellControlExecutor` supplies
/// one backed by the session's filesystem.
///
/// Two rules are kept because they are the ones users notice:
/// * a pattern that matches nothing is left **unchanged** (`rm *.nomatch`
///   passes the literal word, as POSIX requires);
/// * a wildcard never matches a leading dot, so `*` does not list `.git`.
public enum PathGlob {

    /// Expands `pattern` against `filesystem`, or returns nil when nothing
    /// matched (the caller then keeps the original word).
    public static func expand(
        _ pattern: String,
        filesystem: ShellFileSystem,
        home: String
    ) -> [String]? {
        guard pattern.contains("*") || pattern.contains("?") || pattern.contains("[") else {
            return nil
        }

        let resolved: String
        if pattern.hasPrefix("~") {
            resolved = home + String(pattern.dropFirst())
        } else {
            resolved = pattern
        }

        let absolute = resolved.hasPrefix("/")
        let wantsDirectory = resolved.hasSuffix("/") && resolved.count > 1
        let components = resolved.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty else { return nil }

        let base = absolute ? "/" : filesystem.currentDirectory
        var matches = walk(components, base: base, filesystem: filesystem)
        if wantsDirectory {
            matches = matches.filter { filesystem.isDirectory($0) }
        }
        guard !matches.isEmpty else { return nil }

        matches.sort()
        if absolute { return matches }

        // A relative pattern produces relative names: `ls *.swift`, not
        // `ls /home/user/*.swift`.
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return matches.map { match in
            match.hasPrefix(prefix) ? String(match.dropFirst(prefix.count)) : match
        }
    }

    private static func walk(_ components: [String], base: String, filesystem: ShellFileSystem) -> [String] {
        guard let head = components.first else { return [base] }
        let rest = Array(components.dropFirst())
        let isLast = rest.isEmpty
        let hasMeta = head.contains("*") || head.contains("?") || head.contains("[")

        func join(_ name: String) -> String {
            base.hasSuffix("/") ? base + name : base + "/" + name
        }

        if !hasMeta {
            let next = head == "." ? base : join(head)
            if isLast { return filesystem.exists(next) ? [next] : [] }
            guard filesystem.isDirectory(next) else { return [] }
            return walk(rest, base: next, filesystem: filesystem)
        }

        guard let entries = try? filesystem.list(base) else { return [] }
        var results: [String] = []
        for entry in entries {
            // A wildcard does not match a hidden file; `.` in the pattern does.
            if !head.hasPrefix(".") && entry.name.hasPrefix(".") { continue }
            guard Glob.matches(entry.name, pattern: head) else { continue }
            let next = join(entry.name)
            if isLast {
                results.append(next)
            } else if entry.kind.isDirectory {
                results += walk(rest, base: next, filesystem: filesystem)
            }
        }
        return results
    }
}
