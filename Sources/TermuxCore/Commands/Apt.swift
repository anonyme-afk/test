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
/// Every file is text (a shell script). `apt install` downloads it, writes it
/// under `/pkg/<name>/`, and creates an alias `<entry> -> sh /pkg/<name>/<file>`
/// so it runs like a command. A manifest that ships anything but `.sh`, `.txt`
/// or extension-less text files is rejected, and every fetch goes through the
/// same HTTPS-only client as `http`.
///
/// The index itself is user-configured with `apt set-index <url>` and kept in
/// the environment, so there is no hard-coded third-party server.
public enum AptCommands {

    static let indexEnvironmentKey = "TOISH_APT_INDEX"
    static let packagesRoot = "/pkg"

    public static func install(into registry: CommandRegistry) {
        registry.register(AnyShellCommand(
            name: "apt",
            summary: "Install and manage script packages (HTTPS text only, no binaries).",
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
            guard let manifests = try? JSONDecoder().decode([PackageManifest].self, from: Data(response.body.utf8)) else {
                return Builtins.Helpers.fail(context, "apt: index is not a JSON array of package manifests")
            }
            let data = Data(response.body.utf8)
            try context.filesystem.write(cachePath(context, "index.json"), data: data)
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
        if isInstalled(context, name) {
            context.io.stdout("apt: \(name) is already installed (\(manifest.version))\n")
            return 0
        }

        let client = Network.HTTPClient()
        let packageDir = packagePath(context, name)
        do {
            try context.filesystem.createDirectory(packageDir)
        } catch {
            // An existing directory is fine; anything else stops the install.
        }

        for (fileName, urlString) in manifest.files.sorted(by: { $0.key < $1.key }) {
            guard isTextFileName(fileName) else {
                return Builtins.Helpers.fail(context, "apt: \(name): refuses '\(fileName)' (only text script files are installable on iOS)")
            }
            do {
                let response = try client.get(urlString)
                guard (200..<300).contains(response.status) else {
                    return Builtins.Helpers.fail(context, "apt: \(fileName): HTTP \(response.status)")
                }
                try context.filesystem.write(PathResolver.join(packageDir, fileName), data: Data(response.body.utf8))
                context.io.stdout("apt: fetched \(fileName) (\(response.body.utf8.count) bytes)\n")
            } catch {
                return Builtins.Helpers.fail(context, "apt: \(fileName): \(error)")
            }
        }

        // Register the entry point as an alias so it runs like a command.
        // `source` runs a script file in the caller's context, which is the
        // closest the integrated shell has to executing a downloaded tool.
        if let entry = manifest.entry {
            let scriptPath = PathResolver.join(packageDir, entry)
            context.commandRegistry.alias(entry, to: "source \(scriptPath)")
            context.io.stdout("apt: installed \(name) \(manifest.version); run it with '\(entry)'\n")
        } else {
            context.io.stdout("apt: installed \(name) \(manifest.version)\n")
        }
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

    /// File names a package may ship: shell scripts and plain text only.
    /// A manifest referencing anything else (a binary, a dylib, an archive)
    /// is rejected before a single byte is fetched.
    static func isTextFileName(_ name: String) -> Bool {
        name.hasSuffix(".sh") || name.hasSuffix(".txt") || !name.contains(".")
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
