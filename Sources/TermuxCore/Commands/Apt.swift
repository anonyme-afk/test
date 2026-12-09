import Foundation

// URLSession lives in a separate module on Linux.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `apt`: a script package manager for the integrated shell.
///
/// It is deliberately **not** Debian's `apt`: iOS forbids executing downloaded
/// binaries (App Store 2.5.2) and the sandbox forbids executable bits in the
/// data container, so there is nothing to unpack a `.deb` into. What *is*
/// possible, and what this does, is Termux's other idea: a package is a set of
/// files fetched over HTTPS into a directory of the sandboxed filesystem and
/// put on the session's `PATH`.
///
/// A package is a JSON manifest fetched from an index URL:
///
/// ```json
/// { "name": "gitstatus", "version": "1.0", "entry": "gitstatus",
///   "files": { "gitstatus": "https://example.org/pkgs/gitstatus.sh" } }
/// ```
///
/// Script files and WebAssembly modules are supported. `.wasm` files are data
/// interpreted in-process; they are never marked executable. `apt install` writes them
/// under `/pkg/<name>/`, and creates an alias `<entry> -> sh /pkg/<name>/<file>`
/// and creates an alias for the script or WASI module. Native executables and
/// archives are rejected, and every package URL must use HTTPS.
///
/// The index itself is user-configured with `apt set-index <url>` and kept in
/// the environment, so there is no hard-coded third-party server.
public enum AptCommands {

    static let indexEnvironmentKey = "TOISH_APT_INDEX"
    static let packagesRoot = "/pkg"

    public static func install(into registry: CommandRegistry) {
        registry.register(AnyShellCommand(
            name: "apt",
            summary: "Install shell scripts and WASI modules from HTTPS package manifests.",
            usage: "apt update | list | install <name> | remove <name> | set-index <url> | index"
        ) { context, arguments in
            handle(context, arguments)
        })
    }

    // MARK: - Sub-commands

    static func handle(_ context: ShellContext, _ arguments: [String]) -> Int32 {
        guard let sub = arguments.first else {
            return Builtins.Helpers.usage(context, "apt", "update | list | install <name> | remove <name> | set-index <url> | index")
        }
        let rest = Array(arguments.dropFirst())
        switch sub {
        case "update": return updateIndex(context)
        case "list": return list(context, rest)
        case "install": return install(context, rest)
        case "remove", "uninstall": return remove(context, rest)
        case "set-index": return setIndex(context, rest)
        case "index": return showIndex(context)
        default:
            return Builtins.Helpers.fail(context, "apt: unknown sub-command '\(sub)'")
        }
    }

    static func updateIndex(_ context: ShellContext) -> Int32 {
        guard let indexURL = context.env[indexEnvironmentKey] else {
            return Builtins.Helpers.fail(context, "apt: no package index set; run: apt set-index <url>")
        }
        do {
            let response = try Network.HTTPClient().get(indexURL)
            guard (200..<300).contains(response.status) else {
                return Builtins.Helpers.fail(context, "apt: index returned HTTP \(response.status)")
            }
            guard let manifests = try? JSONDecoder().decode([PackageManifest].self, from: response.data) else {
                return Builtins.Helpers.fail(context, "apt: index is not a JSON array of package manifests")
            }
            try context.filesystem.write(cachePath(context, "index.json"), data: response.data)
            context.io.stdout("apt: \(manifests.count) packages in index\n")
            return 0
        } catch {
            return Builtins.Helpers.fail(context, "apt: \(error)")
        }
    }

    static func list(_ context: ShellContext, _ arguments: [String]) -> Int32 {
        guard let manifests = cachedIndex(context), !manifests.isEmpty else {
            context.io.stderr("apt: no cached index; run: apt update\n")
            return 1
        }
        for manifest in manifests.sorted(by: { $0.name < $1.name }) {
            let installed = isInstalled(context, manifest.name) ? " (installed)" : ""
            context.io.stdout("\(manifest.name) \(manifest.version)\(installed)\n")
            if !manifest.description.isEmpty {
                context.io.stdout("    \(manifest.description)\n")
            }
        }
        return 0
    }

    static func install(_ context: ShellContext, _ arguments: [String]) -> Int32 {
        guard let name = arguments.first else {
            return Builtins.Helpers.usage(context, "apt install", "<name>")
        }
        // Fetch or reuse the index to find the manifest.
        let manifests: [PackageManifest]
        if let cached = cachedIndex(context), !cached.isEmpty, !arguments.contains("--refresh") {
            manifests = cached
        } else {
            guard updateIndex(context) == 0 else { return 1 }
            manifests = cachedIndex(context) ?? []
        }
        guard let manifest = manifests.first(where: { $0.name == name }) else {
            return Builtins.Helpers.fail(context, "apt: \(name): not in index (run: apt update)")
        }
        guard isSafeName(manifest.name), !manifest.files.isEmpty,
              manifest.files.keys.allSatisfy(isInstallableFileName),
              manifest.entry.map({ isSafeName($0) && manifest.files[$0] != nil }) ?? true,
              manifest.files.values.allSatisfy({ URL(string: $0)?.scheme?.lowercased() == "https" }) else {
            return Builtins.Helpers.fail(context, "apt: \(name): invalid manifest (unsafe name/path, missing entry file, or non-HTTPS URL)")
        }
        if isInstalled(context, name) {
            context.io.stdout("apt: \(name) is already installed (\(manifest.version))\n")
            return 0
        }

        let client = Network.HTTPClient()
        let packageDir = packagePath(context, name)
        do {
            try context.filesystem.createDirectory(packageDir)
        } catch {
            return Builtins.Helpers.fail(context, "apt: cannot create package directory: \(error)")
        }
        var completed = false
        defer {
            if !completed { try? context.filesystem.remove(packageDir, recursive: true) }
        }

        for (fileName, urlString) in manifest.files.sorted(by: { $0.key < $1.key }) {
            guard isInstallableFileName(fileName) else {
                return Builtins.Helpers.fail(context, "apt: \(name): refuses '\(fileName)' (only text scripts and .wasm modules are installable)")
            }
            do {
                let response = try client.get(urlString)
                guard (200..<300).contains(response.status) else {
                    return Builtins.Helpers.fail(context, "apt: \(fileName): HTTP \(response.status)")
                }
                try context.filesystem.write(PathResolver.join(packageDir, fileName), data: response.data)
                context.io.stdout("apt: fetched \(fileName) (\(response.data.count) bytes)\n")
            } catch {
                return Builtins.Helpers.fail(context, "apt: \(fileName): \(error)")
            }
        }

        // Register the entry point as an alias so it runs like a command.
        // `source` runs a script file in the caller's context, which is the
        // closest the integrated shell has to executing a downloaded tool.
        if let entry = manifest.entry {
            let entryPath = PathResolver.join(packageDir, entry)
            let target = entry.hasSuffix(".wasm") ? "wasm \"\(entryPath)\"" : "source \"\(entryPath)\""
            context.commandRegistry.alias(entry, to: target)
            context.io.stdout("apt: installed \(name) \(manifest.version); run it with '\(entry)'\n")
        } else {
            context.io.stdout("apt: installed \(name) \(manifest.version)\n")
        }
        completed = true
        return 0
    }

    static func remove(_ context: ShellContext, _ arguments: [String]) -> Int32 {
        guard let name = arguments.first else {
            return Builtins.Helpers.usage(context, "apt remove", "<name>")
        }
        let dir = packagePath(context, name)
        guard context.filesystem.exists(dir) else {
            return Builtins.Helpers.fail(context, "apt: \(name): not installed")
        }
        // Drop the alias for every file the package could have registered.
        if let manifest = installedManifest(context, name), let entry = manifest.entry {
            context.commandRegistry.removeAlias(entry)
        }
        do {
            try context.filesystem.remove(dir, recursive: true)
            context.io.stdout("apt: removed \(name)\n")
            return 0
        } catch {
            return Builtins.Helpers.fail(context, "apt: \(name): \(error)")
        }
    }

    static func setIndex(_ context: ShellContext, _ arguments: [String]) -> Int32 {
        guard let url = arguments.first else {
            return Builtins.Helpers.usage(context, "apt set-index", "<url>")
        }
        guard let parsed = URL(string: url), parsed.scheme?.lowercased() == "https" else {
            return Builtins.Helpers.fail(context, "apt: the index URL must be https (it ships code that will run)")
        }
        context.env[indexEnvironmentKey] = url
        context.io.stdout("apt: package index set to \(url)\n")
        return 0
    }

    static func showIndex(_ context: ShellContext) -> Int32 {
        if let url = context.env[indexEnvironmentKey] {
            context.io.stdout("\(url)\n")
            return 0
        }
        context.io.stderr("apt: no package index set; run: apt set-index <https-url>\n")
        return 1
    }

    // MARK: - Helpers

    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil
    }

    /// Only simple relative file names are accepted; package manifests cannot
    /// escape their directory with `..`, absolute paths, or Windows separators.
    static func isInstallableFileName(_ name: String) -> Bool {
        guard isSafeName(name), !name.contains("..") else { return false }
        return name.hasSuffix(".sh") || name.hasSuffix(".txt") || name.hasSuffix(".wasm") || !name.contains(".")
    }

    static func cachePath(_ context: ShellContext, _ file: String) -> String {
        PathResolver.join(packagesRoot, file)
    }

    static func packagePath(_ context: ShellContext, _ name: String) -> String {
        PathResolver.join(packagesRoot, name)
    }

    static func isInstalled(_ context: ShellContext, _ name: String) -> Bool {
        context.filesystem.exists(packagePath(context, name))
    }

    static func cachedIndex(_ context: ShellContext) -> [PackageManifest]? {
        let path = cachePath(context, "index.json")
        guard context.filesystem.exists(path),
              let data = try? context.filesystem.read(path) else { return nil }
        return try? JSONDecoder().decode([PackageManifest].self, from: data)
    }

    static func installedManifest(_ context: ShellContext, _ name: String) -> PackageManifest? {
        cachedIndex(context)?.first { $0.name == name }
    }
}

/// One entry of an `apt` package index. Plain JSON over HTTPS.
public struct PackageManifest: Codable, Equatable, Sendable {
    public var name: String
    public var version: String
    public var description: String
    /// File name inside the package -> HTTPS URL of its text content.
    public var files: [String: String]
    /// Optional command name to alias to the package's script.
    public var entry: String?

    public init(name: String, version: String, description: String = "", files: [String: String], entry: String? = nil) {
        self.name = name
        self.version = version
        self.description = description
        self.files = files
        self.entry = entry
    }
}
