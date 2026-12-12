import Foundation
import TermuxCore

/// A headless driver for the integrated shell.
///
/// It exists so the engine can be exercised without a UI: CI runs it on Linux
/// and macOS to prove the shell behaves, and a developer on Windows can run
/// the same binary to try commands before opening Xcode.
///
/// Usage:
///   termux-shell                     interactive
///   termux-shell -c "ls -l"          run one line and exit
///   termux-shell --root <path>       use a real directory instead of memory
@main
struct TermuxShellCLI {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        var root: String?
        var command: String?
        var script: String?

        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "-c", "--command":
                if index + 1 < arguments.count { command = arguments[index + 1] }
                index += 2
            case "-f", "--file":
                if index + 1 < arguments.count { script = arguments[index + 1] }
                index += 2
            case "--root":
                if index + 1 < arguments.count { root = arguments[index + 1] }
                index += 2
            case "-h", "--help":
                printHelp()
                exit(0)
            default:
                index += 1
            }
        }

        let filesystem: ShellFileSystem
        if let root {
            filesystem = LocalFileSystem(root: root)
        } else {
            filesystem = InMemoryFileSystem()
        }

        let session = ShellSession(title: "cli", filesystem: filesystem)

        // When stdin is not a terminal (a pipe, a file, CI), it is pumped into
        // the session's interactive input so `read`, `cat` and anything else
        // that consumes stdin behaves like it does in a real shell. A real
        // terminal is left to the interactive loop below, which reads lines.
        #if canImport(Darwin) || os(Linux)
        let stdinIsTerminal = isatty(STDIN_FILENO) == 1
        #else
        // Windows has no isatty for a handle in the portable stdlib; the pipe
        // path is still correct there, it only runs for redirected input.
        let stdinIsTerminal = false
        #endif
        if !stdinIsTerminal {
            let input = InteractiveInput()
            session.interactiveInput = input
            Thread.detachNewThread {
                let handle = FileHandle.standardInput
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    input.send(String(decoding: chunk, as: UTF8.self))
                }
                input.close()
            }
        }

        if let command {
            let status = session.run(command) { entry in
                FileHandle.standardOutput.write(Data(entry.text.utf8))
            }
            exit(status)
        }

        if let script {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: script)) else {
                FileHandle.standardError.write(Data("cannot read \(script)\n".utf8))
                exit(2)
            }
            let text = String(decoding: data, as: UTF8.self)
            var status: Int32 = 0
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                status = session.run(trimmed) { entry in
                    FileHandle.standardOutput.write(Data(entry.text.utf8))
                }
                // `exit` ends the script; `exit 0` looks like success, so the
                // status alone is not enough to tell.
                if session.exitRequested { break }
            }
            exit(status)
        }

        // Interactive loop. Readline is not available in the portable core, so
        // this reads a line at a time from stdin, which is what CI needs.
        var running = true
        while running {
            FileHandle.standardOutput.write(Data(session.prompt.utf8))
            guard let line = readLine() else { break }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "exit" || trimmed == "quit" {
                running = false
                continue
            }
            _ = session.run(trimmed) { entry in
                FileHandle.standardOutput.write(Data(entry.text.utf8))
            }
            if session.exitRequested { running = false }
        }
    }

    static func printHelp() {
        let text = """
        termux-shell: integrated POSIX-like shell

          -c, --command <line>   run one command line and exit
          -f, --file <path>      run a script file and exit
              --root <path>      bind the shell to a real directory
          -h, --help             show this help

        Without arguments it starts an interactive session backed by an
        in-memory filesystem.
        """
        print(text)
    }
}
