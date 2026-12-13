import Foundation

/// Classification of an in-process tool.
public enum BuiltinCategory: String, Sendable, CaseIterable {
    case shell
    case files
    case text
    case system
    case network
    case package

    public var displayName: String {
        switch self {
        case .shell: return "Shell"
        case .files: return "Files"
        case .text: return "Text"
        case .system: return "System"
        case .network: return "Network"
        case .package: return "Packages"
        }
    }
}

/// Entry point that installs the integrated command set.
///
/// Every command here works with no network, no external binary and no
/// entitlement. They are the commands that actually exist on a stock iPhone,
/// so the app never has to pretend that `apt`, `gcc` or `git` are available
/// when they are not.
public enum Builtins {

    public static func install(into registry: CommandRegistry) {
        for command in Files.all { registry.register(command) }
        for command in Text.all { registry.register(command) }
        for command in System.all { registry.register(command) }
        for command in CoreUtils.all { registry.register(command) }
        for command in ShellControl.all { registry.register(command) }
        for command in Network.all { registry.register(command) }
        AptCommands.install(into: registry)
        registry.register(WasmCommand.command)
        registry.alias("dir", to: "ls")
        registry.alias("ll", to: "ls -l")
        registry.alias("la", to: "ls -a")
        registry.alias("copy", to: "cp")
        registry.alias("del", to: "rm")
        registry.alias("md", to: "mkdir")
        registry.alias("move", to: "mv")
        registry.alias("ren", to: "mv")
        registry.alias("cls", to: "clear")
        registry.alias("where", to: "which")
        registry.alias("printenv", to: "env")
        registry.alias("curl", to: "http")
        registry.alias("bash", to: "sh")
        // No `type` alias: `type` is itself a command (it describes a name),
        // and a registered command always wins over an alias, so aliasing it
        // to `cat` would be dead code that misleads a reader.
    }

    // MARK: - Shared helpers

    enum Helpers {
        static func fail(_ context: ShellContext, _ message: String) -> Int32 {
            context.io.stderr(message.hasSuffix("\n") ? message : message + "\n")
            return 1
        }

        static func usage(_ context: ShellContext, _ command: String, _ usage: String) -> Int32 {
            context.io.stderr("usage: \(command) \(usage)\n")
            return 2
        }

        /// Reads stdin fully. Returns an empty string when there is none.
        static func readAllStdin(_ context: ShellContext) -> String {
            var buffer = ""
            while let chunk = context.io.stdin() {
                if chunk.isEmpty { break }
                buffer += chunk
                break
            }
            return buffer
        }
    }
}
