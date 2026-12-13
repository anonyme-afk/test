import Foundation

/// Commands that control the shell itself.
public enum ShellControl {

    public static var all: [AnyShellCommand] {
        [exit, aliasCommand, unalias, source, evalCommand, setVar, shCommand, testCommand, bracketCommand, sshCommand,
         sshForgetHost, breakCommand, continueCommand, returnCommand, shiftCommand, localCommand, readCommand]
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

    // MARK: sh

    public static let shCommand = AnyShellCommand(
        name: "sh",
        summary: "Run a command string or script file.",
        usage: "[-c command | file]"
    ) { context, args in
        guard let session = context.session else { return 1 }
        guard let first = args.first else {
            return Builtins.Helpers.usage(context, "sh", "[-c command | file]")
        }
        if first == "-c" {
            let line = args.dropFirst().joined(separator: " ")
            guard !line.isEmpty else {
                return Builtins.Helpers.usage(context, "sh", "-c command")
            }
            return session.run(line)
        }
        return try source.run(context, [first])
    }

    // MARK: test / [

    public static let testCommand = AnyShellCommand(
        name: "test",
        summary: "Evaluate conditional expressions.",
        usage: "expression"
    ) { context, args in
        evaluateTest(context, args: args, name: "test")
    }

    public static let bracketCommand = AnyShellCommand(
        name: "[",
        summary: "Evaluate conditional expressions.",
        usage: "expression ]"
    ) { context, args in
        guard args.last == "]" else {
            context.io.stderr("[: missing ']'\n")
            return 2
        }
        return evaluateTest(context, args: Array(args.dropLast()), name: "[")
    }

    private static func evaluateTest(_ context: ShellContext, args: [String], name: String) -> Int32 {
        var expr = args
        var negated = false
        while expr.first == "!" {
            negated.toggle()
            expr.removeFirst()
        }

        let result: Bool
        switch expr.count {
        case 0:
            result = false
        case 1:
            result = !expr[0].isEmpty
        case 2:
            let op = expr[0]
            let operand = expr[1]
            switch op {
            case "-e":
                result = context.filesystem.exists(operand)
            case "-f":
                result = (try? context.filesystem.stat(operand))?.kind == .file
            case "-d":
                result = context.filesystem.isDirectory(operand)
            case "-s":
                result = ((try? context.filesystem.stat(operand))?.size ?? 0) > 0
            case "-z":
                result = operand.isEmpty
            case "-n":
                result = !operand.isEmpty
            default:
                context.io.stderr("\(name): unknown unary operator '\(op)'\n")
                return 2
            }
        case 3:
            let lhs = expr[0]
            let op = expr[1]
            let rhs = expr[2]
            switch op {
            case "=", "==":
                result = lhs == rhs
            case "!=":
                result = lhs != rhs
            case "-eq":
                guard let a = Int(lhs), let b = Int(rhs) else { return testIntError(context, name, lhs, rhs) }
                result = a == b
            case "-ne":
                guard let a = Int(lhs), let b = Int(rhs) else { return testIntError(context, name, lhs, rhs) }
                result = a != b
            case "-lt":
                guard let a = Int(lhs), let b = Int(rhs) else { return testIntError(context, name, lhs, rhs) }
                result = a < b
            case "-le":
                guard let a = Int(lhs), let b = Int(rhs) else { return testIntError(context, name, lhs, rhs) }
                result = a <= b
            case "-gt":
                guard let a = Int(lhs), let b = Int(rhs) else { return testIntError(context, name, lhs, rhs) }
                result = a > b
            case "-ge":
                guard let a = Int(lhs), let b = Int(rhs) else { return testIntError(context, name, lhs, rhs) }
                result = a >= b
            default:
                context.io.stderr("\(name): unknown binary operator '\(op)'\n")
                return 2
            }
        default:
            context.io.stderr("\(name): too many arguments\n")
            return 2
        }

        let finalValue = negated ? !result : result
        return finalValue ? 0 : 1
    }

    private static func testIntError(_ context: ShellContext, _ name: String, _ lhs: String, _ rhs: String) -> Int32 {
        context.io.stderr("\(name): integer expression expected (\(lhs), \(rhs))\n")
        return 2
    }

    // MARK: ssh

    public static let sshCommand = AnyShellCommand(
        name: "ssh",
        summary: "Run a command on a remote SSH host via the registered transport.",
        usage: "[-p port] [user@]host [command...]"
    ) { context, args in
        var port = 22
        var positional: [String] = []
        var index = 0
        while index < args.count {
            if args[index] == "-p", index + 1 < args.count, let parsed = Int(args[index + 1]) {
                port = parsed
                index += 2
                continue
            }
            positional.append(args[index])
            index += 1
        }
        guard let target = positional.first else {
            return Builtins.Helpers.usage(context, "ssh", "[-p port] [user@]host [command...]")
        }
        guard let transport = context.session?.remoteTransport else {
            return Builtins.Helpers.fail(context, "ssh: no remote transport is wired in this build (see README, SSH backend section)")
        }

        let user: String
        let host: String
        if let at = target.firstIndex(of: "@") {
            user = String(target[target.startIndex..<at])
            host = String(target[target.index(after: at)...])
        } else {
            user = context.environment["USER"] ?? "root"
            host = target
        }

        let remoteCmd = positional.dropFirst().joined(separator: " ")
        let request = RemoteRequest(host: host, port: port, user: user, auth: .agent, command: remoteCmd)
        do {
            try request.validate()
            let result = try ProfileLauncher.runSync(request, on: transport, credential: context.session?.remoteCredential)
            let redactor = context.session?.redactor ?? .empty
            if !result.stdout.isEmpty { context.io.stdout(redactor.redact(result.stdout)) }
            if !result.stderr.isEmpty { context.io.stderr(redactor.redact(result.stderr)) }
            return result.exitCode
        } catch {
            let redactor = context.session?.redactor ?? .empty
            return Builtins.Helpers.fail(context, "ssh: \(redactor.redact(String(describing: error)))")
        }
    }

    // MARK: ssh-known-hosts

    /// `ssh-forget-host [host:port]`: removes a remembered host key.
    ///
    /// After a legitimate server key rotation, the stored key must be dropped
    /// deliberately, and this is that act. It never happens automatically, so
    /// a man-in-the-middle cannot make the app forget what it knew.
    public static let sshForgetHost = AnyShellCommand(
        name: "ssh-forget-host",
        summary: "Forget a remembered SSH host key (use after a legitimate key rotation).",
        usage: "[host:port]"
    ) { context, args in
        let path = KnownHosts.defaultPath
        var store = KnownHosts.load(from: path, filesystem: context.filesystem)
        guard let host = args.first else {
            guard !store.entries.isEmpty else {
                context.io.stdout("no known host\n")
                return 0
            }
            for entry in store.entries {
                context.io.stdout("\(entry.host)  \(entry.fingerprint)\n")
            }
            return 0
        }
        store.forget(host: host)
        store.save(to: path, filesystem: context.filesystem)
        context.io.stdout("forgot \(host)\n")
        return 0
    }

    // MARK: break / continue / return

    public static let breakCommand = AnyShellCommand(
        name: "break",
        summary: "Leave the enclosing loop.",
        usage: "[levels]"
    ) { context, args in
        let levels = max(1, args.first.flatMap(Int.init) ?? 1)
        context.flow = .breakLoop(levels: levels)
        return 0
    }

    public static let continueCommand = AnyShellCommand(
        name: "continue",
        summary: "Skip to the next iteration of the enclosing loop.",
        usage: "[levels]"
    ) { context, args in
        let levels = max(1, args.first.flatMap(Int.init) ?? 1)
        context.flow = .continueLoop(levels: levels)
        return 0
    }

    public static let returnCommand = AnyShellCommand(
        name: "return",
        summary: "Leave the current function or sourced script.",
        usage: "[code]"
    ) { context, args in
        let code = args.first.flatMap(Int32.init) ?? context.session?.lastExitCode ?? 0
        context.flow = .return(status: code)
        return code
    }

    // MARK: shift

    public static let shiftCommand = AnyShellCommand(
        name: "shift",
        summary: "Drop the first positional parameters.",
        usage: "[n]"
    ) { context, args in
        let count = max(1, args.first.flatMap(Int.init) ?? 1)
        guard count <= context.positional.count else {
            return Builtins.Helpers.fail(context, "shift: not enough positional parameters")
        }
        context.positional.removeFirst(count)
        return 0
    }

    // MARK: read

    /// `read [-p prompt] name…`: one line from the running command's stdin.
    ///
    /// This is what makes the terminal interactive for scripts: a program can
    /// ask a question and wait while the user types the answer, which is what
    /// `cat`, `grep` and an interpreter reading stdin also do.
    public static let readCommand = AnyShellCommand(
        name: "read",
        summary: "Read one line from standard input into variables.",
        usage: "[-p prompt] name..."
    ) { context, args in
        var names: [String] = []
        var index = 0
        while index < args.count {
            if args[index] == "-p", index + 1 < args.count {
                context.io.stdout(args[index + 1])
                index += 2
                continue
            }
            names.append(args[index])
            index += 1
        }
        if names.isEmpty { names = ["REPLY"] }

        let line: String?
        if let input = context.interactiveInput {
            line = input.readLine(cancellation: context.cancellation)
        } else {
            line = context.io.stdin()
        }
        guard let line else { return 1 }

        // POSIX: the line is split on IFS (whitespace) and the last name gets
        // the rest, so `read a b` on "1 2 3" gives a=1 and b="2 3".
        let trimmed = line.hasSuffix("\n") ? String(line.dropLast()) : line
        var fields = trimmed.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        for (position, name) in names.enumerated() {
            let isLast = position == names.count - 1
            let value: String
            if isLast {
                value = fields.joined(separator: " ")
                fields.removeAll()
            } else {
                value = fields.isEmpty ? "" : fields.removeFirst()
            }
            context.env[name] = value
        }
        return 0
    }

    // MARK: local

    public static let localCommand = AnyShellCommand(
        name: "local",
        summary: "Declare a variable scoped to the current function.",
        usage: "name[=value]…"
    ) { context, args in
        // Without a stack of environments there is no true local scope. What
        // this does honestly: assign the values, and remember the previous ones
        // so `runFunction` can restore them when the call returns.
        for argument in args {
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            guard !name.isEmpty else { continue }
            context.functionLocals.append((name, context.env[name]))
            if parts.count == 2 {
                context.env[name] = String(parts[1])
            } else {
                context.env[name] = ""
            }
        }
        return 0
    }
}
