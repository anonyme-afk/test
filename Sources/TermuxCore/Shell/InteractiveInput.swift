import Foundation

/// The terminal's stdin while a command is running.
///
/// A real terminal is not "type a line, run it": a program can read while it
/// runs (`cat`, `grep pattern`, an interpreter reading a script from stdin),
/// and it blocks until the user types something or closes the input. iOS has
/// no process and no PTY, so the honest equivalent is this queue: the UI
/// writes what the user types, the running command reads it, and a read blocks
/// on the worker thread (never on the main one) until a line arrives, the
/// input is closed, or the command is cancelled.
///
/// It is the piece that makes the integrated shell interactive rather than a
/// one-line-at-a-time batch runner.
public final class InteractiveInput: @unchecked Sendable {

    private let lock = NSCondition()
    private var pending: [String] = []
    private var closed = false
    /// Bytes typed but not yet terminated by a newline.
    private var partial = ""

    public init() {}

    /// Appends typed text. The terminal sends whole lines, but a partial line
    /// is kept so a program that reads a character at a time still sees it.
    public func send(_ text: String) {
        lock.lock()
        defer { lock.unlock(); lock.broadcast() }
        partial += text
        while let newline = partial.firstIndex(of: "\n") {
            let line = String(partial[partial.startIndex..<newline])
            pending.append(line + "\n")
            partial = String(partial[partial.index(after: newline)...])
        }
    }

    /// Everything typed so far, including an unterminated line. Used by the
    /// terminal to echo and by tests to check what a program received.
    public var typedSoFar: String {
        lock.lock()
        defer { lock.unlock() }
        return partial
    }

    /// End of input (`Ctrl-D`): later reads return nil, as at end of file.
    public func close() {
        lock.lock()
        closed = true
        lock.unlock()
        lock.broadcast()
    }

    public func reset() {
        lock.lock()
        pending.removeAll()
        partial = ""
        closed = false
        lock.unlock()
    }

    /// Blocks until a line is available.
    ///
    /// Returns nil at end of input or when `cancellation` is set, so Ctrl-C
    /// stops a command waiting for input instead of leaving it stuck. The wait
    /// is a condition variable with a short timeout: it re-checks the flag
    /// rather than relying on a signal, which iOS does not deliver here.
    public func readLine(cancellation: CancellationFlag? = nil) -> String? {
        lock.lock()
        defer { lock.unlock() }
        while true {
            if let line = pending.first {
                pending.removeFirst()
                return line
            }
            if closed { return nil }
            if cancellation?.isCancelled == true { return nil }
            _ = lock.wait(until: Date().addingTimeInterval(0.05))
        }
    }
}
