import Foundation

// URLSession lives in a separate module on Linux.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The filesystem side of `apt`: comparing versions, keeping the previous
/// install around for `rollback`, and remembering what is installed.
///
/// It is a separate file from the command so each piece stays small enough to
/// test on its own, and so the package manager's *policy* (which version wins,
/// what a rollback restores) can be read without the networking around it.
extension AptCommands {

    /// Compares two dotted versions, numerically where both parts are numbers.
    /// Returns a negative value when `lhs` is older, 0 when equal, positive
    /// when newer. `1.10` is newer than `1.9`, which string comparison gets
    /// wrong.
    static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let left = lhs.split(separator: ".").map(String.init)
        let right = rhs.split(separator: ".").map(String.init)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : "0"
            let b = index < right.count ? right[index] : "0"
            if let x = Int(a), let y = Int(b) {
                if x != y { return x < y ? -1 : 1 }
            } else if a != b {
                return a < b ? -1 : 1
            }
        }
        return 0
    }

    static func backupPath(_ context: ShellContext, _ name: String) -> String {
        PathResolver.join(PathResolver.join(packagesRoot, ".backup"), name)
    }

    static func manifestPath(_ context: ShellContext, _ name: String) -> String {
        PathResolver.join(PathResolver.join(packagesRoot, ".manifests"), name + ".json")
    }

    /// The manifest of what is installed, written at install time.
    ///
    /// Reading the *index* for it (as an earlier version did) is wrong: an
    /// `apt update` that drops or changes an entry would change what the app
    /// believes is installed.
    static func saveInstalledManifest(_ manifest: PackageManifest, context: ShellContext) {
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        let path = manifestPath(context, manifest.name)
        try? context.filesystem.createDirectory(parentPath(path))
        try? context.filesystem.write(path, data: data)
    }

    static func installedManifest(_ context: ShellContext, _ name: String) -> PackageManifest? {
        let path = manifestPath(context, name)
        guard context.filesystem.exists(path),
              let data = try? context.filesystem.read(path) else { return nil }
        return try? JSONDecoder().decode(PackageManifest.self, from: data)
    }

    static func forgetInstalledManifest(_ context: ShellContext, _ name: String) {
        let path = manifestPath(context, name)
        if context.filesystem.exists(path) {
            try? context.filesystem.remove(path, recursive: false)
        }
    }

    /// The directory that contains `path`, e.g. `/pkg` for `/pkg/tool/x.sh`.
    static func parentPath(_ path: String) -> String {
        let normalized = PathResolver.normalize(path)
        guard let slash = normalized.lastIndex(of: "/"), slash != normalized.startIndex else { return "/" }
        return String(normalized[normalized.startIndex..<slash])
    }

    /// Copies a package directory. The filesystem protocol has no rename, so
    /// a swap is a copy, which is why the caller removes the source only after
    /// the copy succeeded.
    static func copyDirectory(from source: String, to destination: String, filesystem: ShellFileSystem) throws {
        try filesystem.createDirectory(destination)
        for entry in try filesystem.list(source) {
            let target = PathResolver.join(destination, entry.name)
            if entry.kind.isDirectory {
                try copyDirectory(from: entry.path, to: target, filesystem: filesystem)
            } else {
                let data = try filesystem.read(entry.path)
                try filesystem.write(target, data: data)
            }
        }
    }
}
