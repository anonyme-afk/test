import Foundation

/// Commands that control the shell itself.
public enum ShellControl {

    public static var all: [AnyShellCommand] {
        [exit, aliasCommand, unalias, source, evalCommand, setVar]
    }

    // MARK: exit

    public static let exit = AnyShellCommand(
        name: "exit",
        summary: "Leave the session.",
        usage: "[code]"
    ) { context, args in
        let code = args.first.flatMap { Int32($0) } ?? context.session?.lastExitCode ?? 0
        context.requestedExit = code
        return code
    }

    // MARK: alias

    public static let aliasCommand = AnyShellCommand(
        name: "alias",
        summary: "Define a command alias.",
        usage: "[name=value]"
    ) { context, args in
        if args.isEmpty {
            for (name, value) in context.commandRegistry.aliases.sorted(by: { $0.key < $1.key }) {
                context.io.stdout("alias \(name)='\(value)'\n")
            }
            return 0
        }
        var status: Int32 = 0
        for argument in args {
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                if let target = context.commandRegistry.aliases[argument] {
                    context.io.stdout("alias \(argument)='\(target)'\n")
                } else {
                    status = 1
                    context.io.stderr("alias: \(argument): not found\n")
                }
                continue
            }
            context.commandRegistry.alias(String(parts[0]), to: String(parts[1]))
        }
        return status
    }

    public static let unalias = AnyShellCommand(
        name: "unalias",
        summary: "Remove an alias.",
        usage: "[-a] name..."
    ) { context, args in
        guard let first = args.first else {
            return Builtins.Helpers.usage(context, "unalias", "[-a] name...")
        }
        // `unalias -a` clears every alias, as POSIX specifies.
        if first == "-a" {
            // Snapshot the keys first: mutating the dictionary while walking
            // its live `keys` view is undefined behaviour.
            for name in Array(context.commandRegistry.aliases.keys) {
                context.commandRegistry.removeAlias(name)
            }
            return 0
        }
        var status: Int32 = 0
        for name in args where name != "-a" {
            if context.commandRegistry.aliases[name] == nil {
                context.io.stderr("unalias: \(name): not found\n")
                status = 1
            } else {
                context.commandRegistry.removeAlias(name)
            }
        }
        return status
    }

    // MARK: source

    /// Runs a script file in the current context.
    public static let source = AnyShellCommand(
        name: "source",
        summary: "Run a script file in the current session.",
        usage: "file"
    ) { context, args in
        guard let file = args.first else {
            return Builtins.Helpers.usage(context, "source", "file")
        }
        guard let session = context.session else { return 1 }
        let data: Data
        do {
            data = try context.filesystem.read(file)
        } catch {
            return Builtins.Helpers.fail(context, "source: \(file): No such file or directory")
        }
        let text = String(decoding: data, as: UTF8.self)
        // The whole file runs through the live session so `cd` and `export`
        // inside it affect the caller, as in a POSIX shell.
        //
        // A failing command does not end a sourced file: without `set -e`, a
        // POSIX shell keeps going and only the last status is returned. Only
        // `exit` stops it, which is what `exitRequested` marks.
        var status: Int32 = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            status = session.run(trimmed)
            if session.exitRequested { break }
        }
        return status
    }

    // MARK: eval

    public static let evalCommand = AnyShellCommand(
        name: "eval",
        summary: "Re-parse and run the given text.",
        usage: "text..."
    ) { context, args in
        guard let session = context.session else { return 1 }
        return session.run(args.joined(separator: " "))
    }

    // MARK: set / variable assignment

    /// `NAME=value` without `export`: visible to the session only.
    public static let setVar = AnyShellCommand(
        name: "set",
        summary: "Set a shell variable.",
        usage: "NAME=value"
    ) { context, args in
        for argument in args {
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            context.environment[String(parts[0])] = String(parts[1])
        }
        return 0
    }
}
