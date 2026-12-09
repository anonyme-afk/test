import Foundation

/// System and introspection commands.
public enum System {

    public static var all: [AnyShellCommand] {
        [uname, whoami, date, env, export, unset, history, clear, help, type, which, sleep, true_, false_, seq, yes]
    }

    // MARK: uname

    public static let uname = AnyShellCommand(
        name: "uname",
        summary: "Print system information.",
        usage: "[-a] [-m] [-s]"
    ) { context, args in
        let all = args.contains("-a") || args.isEmpty
        let machine = args.contains("-m")
        let sysname = args.contains("-s")

        if all {
            context.io.stdout("Toish 1.0 iOS arm64 Termux-iOS integrated-shell\n")
        } else if machine {
            context.io.stdout("arm64\n")
        } else if sysname {
            context.io.stdout("Toish\n")
        } else {
            context.io.stdout("Toish\n")
        }
        return 0
    }

    // MARK: whoami

    public static let whoami = AnyShellCommand(
        name: "whoami",
        summary: "Print the current user name."
    ) { context, _ in
        context.io.stdout((context.environment["USER"] ?? "mobile") + "\n")
        return 0
    }

    // MARK: date

    public static let date = AnyShellCommand(
        name: "date",
        summary: "Print the current date.",
        usage: "[format]"
    ) { context, args in
        let formatter = DateFormatter()
        if let format = args.first, !format.hasPrefix("-") {
            formatter.dateFormat = format
        } else if args.contains("-I") || args.contains("-u") {
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
        } else {
            formatter.dateFormat = "EEE MMM d HH:mm:ss zzz yyyy"
        }
        context.io.stdout(formatter.string(from: Date()) + "\n")
        return 0
    }

    // MARK: env

    public static let env = AnyShellCommand(
        name: "env",
        summary: "Print the environment."
    ) { context, _ in
        for key in context.environment.keys.sorted() {
            context.io.stdout("\(key)=\(context.environment[key] ?? "")\n")
        }
        return 0
    }

    // MARK: export

    public static let export = AnyShellCommand(
        name: "export",
        summary: "Set an environment variable.",
        usage: "NAME=value ..."
    ) { context, args in
        guard !args.isEmpty else {
            return try env.run(context, [])
        }
        for argument in args {
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                return Builtins.Helpers.fail(context, "export: \(argument): not NAME=value")
            }
            context.environment[String(parts[0])] = String(parts[1])
        }
        return 0
    }

    // MARK: unset

    public static let unset = AnyShellCommand(
        name: "unset",
        summary: "Remove an environment variable.",
        usage: "NAME..."
    ) { context, args in
        for name in args { context.environment.removeValue(forKey: name) }
        return 0
    }

    // MARK: history

    public static let history = AnyShellCommand(
        name: "history",
        summary: "Print the command history."
    ) { context, _ in
        guard let session = context.session else { return 0 }
        for (index, line) in session.history.enumerated() {
            let number = String(index + 1)
            let padded = String(repeating: " ", count: max(0, 5 - number.count)) + number
            context.io.stdout("\(padded)  \(line)\n")
        }
        return 0
    }

    // MARK: clear

    public static let clear = AnyShellCommand(
        name: "clear",
        summary: "Clear the terminal."
    ) { context, _ in
        context.io.stdout("\u{1B}[2J\u{1B}[H")
        return 0
    }

    // MARK: help

    public static let help = AnyShellCommand(
        name: "help",
        summary: "List available commands.",
        usage: "[command]"
    ) { context, args in
        let commands = context.commandRegistry.all
        if let name = args.first {
            guard let command = context.commandRegistry.command(named: name) else {
                return Builtins.Helpers.fail(context, "help: \(name): no such command")
            }
            context.io.stdout("\(command.name): \(command.summary)\n")
            if let usage = command.usage {
                context.io.stdout("usage: \(command.name) \(usage)\n")
            }
            return 0
        }

        let grouped = Dictionary(grouping: commands) { command -> String in
            command.name
        }
        context.io.stdout("Integrated shell commands (\(grouped.count)):\n\n")
        var line = ""
        for command in commands.sorted(by: { $0.name < $1.name }) {
            let entry = command.name + String(repeating: " ", count: max(1, 12 - command.name.count))
            if line.count + entry.count > 76 {
                context.io.stdout(line.trimmingCharacters(in: .whitespaces) + "\n")
                line = ""
            }
            line += entry
        }
        if !line.trimmingCharacters(in: .whitespaces).isEmpty {
            context.io.stdout(line.trimmingCharacters(in: .whitespaces) + "\n")
        }
        context.io.stdout("\nRun `help <command>` for details.\n")
        return 0
    }

    // MARK: type / which

    public static let type = AnyShellCommand(
        name: "type",
        summary: "Describe how a name would be interpreted."
    ) { context, args in
        guard let name = args.first else {
            return Builtins.Helpers.usage(context, "type", "name")
        }
        if let target = context.commandRegistry.aliases[name] {
            context.io.stdout("\(name) is an alias for \(target)\n")
            return 0
        }
        if context.commandRegistry.command(named: name) != nil {
            context.io.stdout("\(name) is an integrated command\n")
            return 0
        }
        context.io.stderr("type: \(name): not found\n")
        return 1
    }

    public static let which = AnyShellCommand(
        name: "which",
        summary: "Locate a command."
    ) { context, args in
        guard let name = args.first else {
            return Builtins.Helpers.usage(context, "which", "name")
        }
        if context.commandRegistry.command(named: name) != nil {
            context.io.stdout("/integrated/\(name)\n")
            return 0
        }
        context.io.stderr("which: no \(name) in the integrated shell\n")
        return 1
    }

    // MARK: sleep

    /// Real sleeping would freeze the UI thread inside the integrated shell,
    /// so `sleep` reports what it can honestly do instead of blocking. The
    /// remote backend runs a real `sleep`.
    public static let sleep = AnyShellCommand(
        name: "sleep",
        summary: "Pause execution (supported with a real backend only).",
        usage: "seconds"
    ) { context, args in
        guard let raw = args.first, let seconds = Double(raw) else {
            return Builtins.Helpers.usage(context, "sleep", "seconds")
        }
        if seconds <= 0 { return 0 }
        if seconds > 5 {
            context.io.stderr("sleep: the integrated shell does not block; use a remote profile for long waits\n")
            return 1
        }
        Thread.sleep(forTimeInterval: seconds)
        return 0
    }

    // MARK: true / false

    public static let true_ = AnyShellCommand(
        name: "true",
        summary: "Do nothing, successfully."
    ) { _, _ in 0 }

    public static let false_ = AnyShellCommand(
        name: "false",
        summary: "Do nothing, unsuccessfully."
    ) { _, _ in 1 }

    // MARK: seq

    public static let seq = AnyShellCommand(
        name: "seq",
        summary: "Print a sequence of numbers.",
        usage: "[first [step]] last"
    ) { context, args in
        let numbers = args.compactMap { Double($0) }
        guard let last = numbers.last else {
            return Builtins.Helpers.usage(context, "seq", "[first [step]] last")
        }
        let first = numbers.count >= 2 ? numbers[0] : 1
        let step = numbers.count >= 3 ? numbers[1] : 1
        guard step != 0 else { return Builtins.Helpers.fail(context, "seq: step must not be zero") }

        var value = first
        var guardCounter = 0
        while (step > 0 && value <= last + 1e-9) || (step < 0 && value >= last - 1e-9) {
            if value == value.rounded() {
                context.io.stdout("\(Int(value))\n")
            } else {
                context.io.stdout("\(value)\n")
            }
            value += step
            guardCounter += 1
            if guardCounter > 1_000_000 { break }
        }
        return 0
    }

    // MARK: yes

    public static let yes = AnyShellCommand(
        name: "yes",
        summary: "Print a string repeatedly (bounded).",
        usage: "[string]"
    ) { context, args in
        let text = args.isEmpty ? "y" : args.joined(separator: " ")
        for _ in 0..<1_000 {
            context.io.stdout(text + "\n")
        }
        context.io.stderr("yes: stopped after 1000 lines\n")
        return 0
    }
}
