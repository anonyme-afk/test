import Foundation

// Dispatch is a separate module on Linux.
#if canImport(Dispatch)
import Dispatch
#endif

/// Reference-typed environment shared by every command in a session.
///
/// A value type would silently drop `export` performed inside a pipeline,
/// because each stage would mutate its own copy. One shared box makes
/// `export`, `cd -` bookkeeping and alias definitions behave the way a POSIX
/// shell does.
public final class ShellEnvironment {
    public var values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public subscript(key: String) -> String? {
        get { values[key] }
        set { values[key] = newValue }
    }

    /// `$1`, `$2`, … `$#`, `$@`, `$*` expansions shared by the tokenizer and
    /// the control-flow executor.
    public static func positionalEnvironment(_ positional: [String]) -> [String: String] {
        var env: [String: String] = [
            "#": String(positional.count),
            "@": positional.joined(separator: " "),
            "*": positional.joined(separator: " "),
        ]
        for (index, value) in positional.enumerated() {
            env[String(index + 1)] = value
        }
        return env
    }
}

/// Where a command writes its output and reads its input.
///
/// Streams are closures rather than file handles so the same interpreter can
/// drive a terminal, a test, a pipe, or a redirected file without knowing
/// which.
public struct ShellIO {
    public var stdout: (String) -> Void
    public var stderr: (String) -> Void
    public var stdin: () -> String?

    public init(
        stdout: @escaping (String) -> Void = { _ in },
        stderr: @escaping (String) -> Void = { _ in },
        stdin: @escaping () -> String? = { nil }
    ) {
        self.stdout = stdout
        self.stderr = stderr
        self.stdin = stdin
    }

    /// Collects output into a string. Used by pipelines and tests.
    public static func capturing() -> (io: ShellIO, output: () -> String) {
        final class Box {
            var text = ""
            let lock = NSLock()
            func append(_ s: String) { lock.lock(); text += s; lock.unlock() }
            func value() -> String { lock.lock(); defer { lock.unlock() }; return text }
        }
        let box = Box()
        let io = ShellIO(stdout: { box.append($0) }, stderr: { box.append($0) })
        return (io, { box.value() })
    }
}

/// A one-way flag that a command can poll to notice it should stop.
///
/// The integrated shell is synchronous, so there is no signal to deliver and no
/// thread to kill. A cooperative flag is the only honest mechanism: commands
/// check it between stages and inside their long loops, and the ones that
/// cannot check (a single slow regex over a huge file) run to completion.
///
/// Lock-protected because the flag is set from the UI thread while the command
/// runs on a worker queue.
public final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    public func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        flag = false
        lock.unlock()
    }
}

/// The environment a single command runs with.
public final class ShellContext {
    public let filesystem: ShellFileSystem
    public let env: ShellEnvironment
    public var io: ShellIO
    public let commandRegistry: CommandRegistry
    /// The whole session, so builtins like `cd` can update the prompt.
    public weak var session: ShellSession?
    /// Set by `exit` so the session knows to stop.
    public var requestedExit: Int32?
    /// Polled by long-running commands. Nil means "never cancelled".
    public var cancellation: CancellationFlag?
    /// Cooperative job table for `&`, `jobs`, `fg`, `bg`, `wait`.
    /// Nil in plain interpreter use, where backgrounding is not tracked.
    public weak var jobTable: JobTable?
    /// Set by `break`, `continue` or `return`. The enclosing loop or function
    /// consumes it; anything else passes it further up.
    public var flow: ShellFlowSignal?
    /// `$1`, `$2`, … of the running script, sourced file or function call.
    public var positional: [String] = []
    /// Variables declared with `local`, with their previous values, restored
    /// when the enclosing function returns.
    public var functionLocals: [(name: String, previous: String?)] = []
    /// Live stdin of the running command, when the user can type into it.
    /// `readLine` uses it, and so do commands that read stdin interactively.
    public var interactiveInput: InteractiveInput?
    /// Here-document bodies collected for this line, by the key the rewritten
    /// line redirects from. Empty when the line had none.
    public var heredocBodies: [String: String] = [:]

    /// True when the user asked the running command to stop.
    public var isCancelled: Bool { cancellation?.isCancelled ?? false }

    public init(
        filesystem: ShellFileSystem,
        environment: ShellEnvironment,
        io: ShellIO,
        commandRegistry: CommandRegistry,
        session: ShellSession? = nil
    ) {
        self.filesystem = filesystem
        self.env = environment
        self.io = io
        self.commandRegistry = commandRegistry
        self.session = session
    }

    public convenience init(
        filesystem: ShellFileSystem,
        environment: [String: String],
        io: ShellIO,
        commandRegistry: CommandRegistry,
        session: ShellSession? = nil
    ) {
        self.init(
            filesystem: filesystem,
            environment: ShellEnvironment(environment),
            io: io,
            commandRegistry: commandRegistry,
            session: session
        )
    }

    /// Dictionary view of the shared environment.
    public var environment: [String: String] {
        get { env.values }
        set { env.values = newValue }
    }

    public var home: String { filesystem.home }
    public var cwd: String { filesystem.currentDirectory }

    /// Resolves a path against the current working directory.
    public func resolve(_ path: String) -> String {
        PathResolver.absolute(path, cwd: cwd, home: home)
    }
}

/// A builtin or an external-style command.
public struct AnyShellCommand {
    public let name: String
    public let summary: String
    public let usage: String?
    public let run: (ShellContext, [String]) throws -> Int32

    public init(name: String, summary: String, usage: String? = nil, run: @escaping (ShellContext, [String]) throws -> Int32) {
        self.name = name
        self.summary = summary
        self.usage = usage
        self.run = run
    }
}

/// The set of commands available to the integrated shell.
public final class CommandRegistry {
    private var commands: [String: AnyShellCommand] = [:]
    public private(set) var aliases: [String: String] = [:]
    /// Functions defined with `name() { … }`, by name. The body is kept as
    /// parsed nodes; the simple commands inside it are still raw text, so they
    /// expand again with the arguments of each call.
    public private(set) var functions: [String: [ShellNode]] = [:]

    public init() {}

    public func defineFunction(_ name: String, body: [ShellNode]) {
        functions[name] = body
    }

    public func functionBody(named name: String) -> [ShellNode]? {
        functions[name]
    }

    public func register(_ command: AnyShellCommand) {
        commands[command.name] = command
    }

    public func alias(_ alias: String, to target: String) {
        aliases[alias] = target
    }

    public func removeAlias(_ alias: String) {
        aliases.removeValue(forKey: alias)
    }

    public func command(named name: String) -> AnyShellCommand? {
        if let direct = commands[name] { return direct }
        if let target = aliases[name] { return commands[target] }
        return nil
    }

    /// True when the name exists (as a command or an alias).
    public func contains(_ name: String) -> Bool {
        command(named: name) != nil
    }

    public var all: [AnyShellCommand] {
        commands.values.sorted { $0.name < $1.name }
    }

    public func names() -> [String] {
        (Array(commands.keys) + Array(aliases.keys)).sorted()
    }

    /// A registry with the default command set installed.
    public static func standard() -> CommandRegistry {
        let registry = CommandRegistry()
        Builtins.install(into: registry)
        JobControlCommands.install(into: registry)
        return registry
    }
}

/// Runs a parsed `ShellScript` against a context.
public struct ShellInterpreter {

    public init() {}

    /// Executes every stage, honouring `&&`, `||`, `;` and backgrounding.
    /// Returns the exit status of the last executed stage.
    @discardableResult
    public func execute(_ script: ShellScript, in context: ShellContext) -> Int32 {
        var status: Int32 = 0
        for stage in script.stages {
            // Between stages the shell can still stop cleanly. 130 is the
            // conventional status for "terminated by interrupt".
            if context.isCancelled {
                context.io.stderr("^C\n")
                return 130
            }
            switch stage.connector {
            case .always:
                break
            case .onSuccess where status != 0:
                continue
            case .onFailure where status == 0:
                continue
            default:
                break
            }

            status = runPipeline(stage.pipeline, in: context)
            context.session?.lastExitCode = status

            if context.requestedExit != nil {
                return status
            }
        }
        return status
    }

    /// Runs one pipeline, chaining stdout of each command into the next.
    public func runPipeline(_ pipeline: ShellPipeline, in context: ShellContext) -> Int32 {
        guard !pipeline.commands.isEmpty else { return 0 }

        if pipeline.background {
            // No process table exists, so a background job is the command run
            // on a utility queue with its own cancellation flag, registered in
            // the session's job table so `jobs`, `fg`, `bg` and `wait` see it.
            // Output goes to the session log (through the captured context's
            // io), which is what the terminal shows after the prompt returns.
            let command = pipeline.commands[0]
            let name = command.words.joined(separator: " ")
            let captured = ShellContext(
                filesystem: context.filesystem,
                environment: context.env,
                io: context.io,
                commandRegistry: context.commandRegistry,
                session: context.session
            )
            captured.cancellation = CancellationFlag()
            captured.jobTable = context.jobTable

            if let table = context.jobTable {
                let job = table.start(named: name)
                context.io.stdout("[\(job.id)] \(name)\n")
                DispatchQueue.global(qos: .utility).async { [weak table] in
                    let status = self.runSingle(command, input: "", in: captured)
                    table?.finish(job, status: status)
                }
            } else {
                context.session?.note("background: \(name)")
                DispatchQueue.global(qos: .utility).async {
                    _ = self.runSingle(command, input: "", in: captured)
                }
            }
            return 0
        }

        var input = ""
        var status: Int32 = 0

        for (index, command) in pipeline.commands.enumerated() {
            if context.isCancelled {
                context.io.stderr("^C\n")
                return 130
            }
            let isLast = index == pipeline.commands.count - 1

            if isLast {
                status = runSingle(command, input: input, in: context)
            } else {
                let collected = ShellIO.capturing()
                let stageContext = ShellContext(
                    filesystem: context.filesystem,
                    environment: context.env,
                    io: collected.io,
                    commandRegistry: context.commandRegistry,
                    session: context.session
                )
                // The first stage of a pipeline reads what the whole
                // pipeline was given: without this, `sort | head -1` ran
                // `sort` with no input at all.
                stageContext.io.stdin = context.io.stdin
                stageContext.cancellation = context.cancellation
                stageContext.jobTable = context.jobTable
                stageContext.interactiveInput = context.interactiveInput
                status = runSingle(command, input: input, in: stageContext)
                input = collected.output()
            }
        }

        return status
    }

    /// Applies redirections by swapping the context's streams, runs one
    /// command, then restores. The environment box is shared, so `export`
    /// inside a pipeline persists.
    private func runSingle(_ command: ShellCommand, input: String, in context: ShellContext) -> Int32 {
        guard !command.words.isEmpty else { return 0 }

        let (assignments, remaining) = Self.splitLeadingAssignments(command.words)
        if remaining.isEmpty {
            for (key, value) in assignments {
                context.env[key] = value
            }
            return 0
        }

        var savedEnvironment: [String: String?] = [:]
        if !assignments.isEmpty {
            for (key, value) in assignments {
                if savedEnvironment[key] == nil {
                    savedEnvironment[key] = context.env[key]
                }
                context.env[key] = value
            }
        }
        defer {
            for (key, previous) in savedEnvironment {
                context.env[key] = previous
            }
        }

        var name = remaining[0]
        var arguments = Array(remaining.dropFirst())

        // An alias is a command line, not a command name. Expand it into
        // words so `alias ll='ls -l'` followed by `ll /tmp` runs
        // `ls -l /tmp`, which is what a POSIX shell does.
        if let target = context.commandRegistry.aliases[name] {
            let expanded = (try? ShellTokenizer.tokenize(
                target,
                environment: context.environment,
                home: context.home,
                lastExitCode: context.session?.lastExitCode ?? 0
            )) ?? []
            let words = expanded.compactMap { token -> String? in
                if case .word(let text) = token { return text }
                return nil
            }
            if let first = words.first {
                name = first
                arguments = Array(words.dropFirst()) + arguments
            }
        }

        let originalIO = context.io
        var io = context.io
        var finishRedirect: (() -> Void)?
        var finishErrorRedirect: (() -> Void)?

        if let output = command.outputRedirect {
            let path = context.resolve(output)
            let append = command.appendOutput
            let filesystem = context.filesystem
            final class Buffer { var text = "" }
            let buffer = Buffer()
            io.stdout = { chunk in buffer.text += chunk }
            finishRedirect = {
                let data = Data(buffer.text.utf8)
                do {
                    if append {
                        try filesystem.append(path, data: data)
                    } else {
                        try filesystem.write(path, data: data)
                    }
                } catch {
                    originalIO.stderr("\(output): \(error)\n")
                }
            }
        }

        if command.mergeErrorToOutput {
            io.stderr = io.stdout
        } else if let errorPath = command.errorRedirect {
            let path = context.resolve(errorPath)
            let append = command.appendError
            let filesystem = context.filesystem
            final class Buffer { var text = "" }
            let buffer = Buffer()
            io.stderr = { chunk in buffer.text += chunk }
            finishErrorRedirect = {
                let data = Data(buffer.text.utf8)
                do {
                    if append {
                        try filesystem.append(path, data: data)
                    } else {
                        try filesystem.write(path, data: data)
                    }
                } catch {
                    originalIO.stderr("\(errorPath): \(error)\n")
                }
            }
        }

        if let inputPath = command.inputRedirect {
            // A here-document body was rewritten into a key: it never touches
            // the filesystem.
            if let body = context.heredocBodies[inputPath] {
                io.stdin = { body }
            } else {
                let path = context.resolve(inputPath)
                do {
                    let data = try context.filesystem.read(path)
                    let text = String(decoding: data, as: UTF8.self)
                    io.stdin = { text }
                } catch {
                    io.stderr("\(inputPath): \(error)\n")
                    finishRedirect?()
                    finishErrorRedirect?()
                    return 1
                }
            }
        } else if !input.isEmpty {
            io.stdin = { input }
        }

        guard let resolved = context.commandRegistry.command(named: name) else {
            // A function defined with `name() { … }` is not a registered
            // command: its body is raw text that runs with $1… bound to the
            // call's arguments.
            if let body = context.commandRegistry.functionBody(named: name) {
                context.io = io
                let status = runFunction(named: name, body: body, arguments: arguments, in: context)
                context.io = originalIO
                finishRedirect?()
                finishErrorRedirect?()
                return status
            }
            io.stderr("\(name): command not found\n")
            finishRedirect?()
            finishErrorRedirect?()
            return 127
        }

        context.io = io
        let status: Int32
        do {
            status = try resolved.run(context, arguments)
        } catch let error as ShellFileSystemError {
            context.io.stderr("\(name): \(error.description)\n")
            context.io = originalIO
            finishRedirect?()
            finishErrorRedirect?()
            return 1
        } catch {
            context.io.stderr("\(name): \(error)\n")
            context.io = originalIO
            finishRedirect?()
            finishErrorRedirect?()
            return 1
        }

        context.io = originalIO
        finishRedirect?()
        finishErrorRedirect?()
        return status
    }

    private static func splitLeadingAssignments(_ words: [String]) -> ([(String, String)], [String]) {
        var assignments: [(String, String)] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            guard let eq = word.firstIndex(of: "=") else { break }
            let name = String(word[word.startIndex..<eq])
            guard isValidIdentifier(name) else { break }
            let value = String(word[word.index(after: eq)...])
            assignments.append((name, value))
            index += 1
        }
        return (assignments, Array(words.dropFirst(index)))
    }

    private static func isValidIdentifier(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// Runs a user function with its own positional parameters.
    ///
    /// `$1…` are saved and restored around the call, so a function called from
    /// a script does not clobber the script's arguments, and `return N` inside
    /// the body only leaves the function.
    private func runFunction(named name: String, body: [ShellNode], arguments: [String], in context: ShellContext) -> Int32 {
        let savedPositional = context.positional
        let savedFlow = context.flow
        let savedLocals = context.functionLocals
        context.positional = arguments
        context.flow = nil
        context.functionLocals = []
        defer {
            // Restore `local` variables in reverse order, so two declarations
            // of the same name unwind to the value the caller had.
            for entry in context.functionLocals.reversed() {
                context.env[entry.name] = entry.previous
            }
            context.functionLocals = savedLocals
            context.positional = savedPositional
            context.flow = savedFlow
        }

        let status = executeNodes(body, in: context)
        if case .return(let code)? = context.flow {
            context.flow = nil
            return code
        }
        return status
    }
}
