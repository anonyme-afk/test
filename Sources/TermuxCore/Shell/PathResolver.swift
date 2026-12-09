import Foundation

/// POSIX-like path arithmetic, kept pure so it can be tested without a
/// filesystem and reused identically on iOS, macOS and Windows.
public enum PathResolver {

    /// Expands a leading `~` without relying on `NSString`, which behaves
    /// inconsistently across Apple and corelibs Foundation.
    public static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst(1)) }
        return path
    }

    /// Expands `~` and makes `path` absolute relative to `cwd`, then
    /// normalises `.` and `..`. The result never escapes `/`.
    public static func absolute(_ path: String, cwd: String, home: String) -> String {
        let expanded = expandTilde(path, home: home)

        let base: String
        if expanded.hasPrefix("/") {
            base = expanded
        } else if expanded.isEmpty {
            return normalize(cwd)
        } else {
            base = cwd + "/" + expanded
        }
        return normalize(base)
    }

    /// Collapses repeated slashes, `.` and `..`.
    public static func normalize(_ path: String) -> String {
        var stack: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".":
                continue
            case "..":
                if !stack.isEmpty { stack.removeLast() }
            default:
                stack.append(String(component))
            }
        }
        return "/" + stack.joined(separator: "/")
    }

    public static func parent(of path: String) -> String {
        let normalized = normalize(path)
        guard normalized != "/" else { return "/" }
        var components = normalized.split(separator: "/").map(String.init)
        components.removeLast()
        return "/" + components.joined(separator: "/")
    }

    public static func lastComponent(of path: String) -> String {
        normalize(path).split(separator: "/").last.map(String.init) ?? "/"
    }

    public static func components(of path: String) -> [String] {
        normalize(path).split(separator: "/").map(String.init)
    }

    public static func join(_ base: String, _ child: String) -> String {
        normalize(base + "/" + child)
    }

    /// True when `path` is `root` or lives underneath it. Used by the local
    /// filesystem to keep shell commands inside the app sandbox.
    public static func isInside(_ path: String, root: String) -> Bool {
        let p = normalize(path)
        let r = normalize(root)
        if r == "/" { return true }
        return p == r || p.hasPrefix(r + "/")
    }

    /// A compact, shell-friendly relative path from `base` to `path`.
    public static func relativePath(from base: String, to path: String) -> String {
        let baseComponents = components(of: base)
        let pathComponents = components(of: path)

        var shared = 0
        while shared < baseComponents.count,
              shared < pathComponents.count,
              baseComponents[shared] == pathComponents[shared] {
            shared += 1
        }

        var result: [String] = Array(repeating: "..", count: baseComponents.count - shared)
        result.append(contentsOf: pathComponents[shared...])
        let joined = result.joined(separator: "/")
        return joined.isEmpty ? "." : joined
    }

    public static func isHidden(_ name: String) -> Bool {
        name.hasPrefix(".") && name != "." && name != ".."
    }
}
