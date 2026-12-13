import Foundation

/// A bidirectional byte stream between the keyboard/screen and whatever is
/// running the program.
///
/// This is the seam that makes the three execution engines interchangeable:
///
/// | Implementation | What is on the other side |
/// | --- | --- |
/// | `LocalShellTerminal` | the in-process shell interpreter |
/// | `WASITerminal` | a WebAssembly module's stdin/stdout via WasmKit |
/// | `SSHTerminal` (app) | a remote PTY over swift-nio-ssh |
///
/// The terminal screen never learns which one it is talking to: it feeds
/// whatever bytes arrive into the VT parser and sends keystrokes back as
/// bytes. That is the whole distinction between "a shell in the app" and "a
/// real remote shell": the second one owns its line discipline, the first one
/// does not.
public protocol TerminalIO: AnyObject {
    /// What is on the other side, for the UI to label the session honestly.
    var kind: TerminalIOKind { get }

    /// Bytes from the program, already decoded as terminal output.
    /// Delivered on the main queue.
    var onOutput: ((ArraySlice<UInt8>) -> Void)? { get set }

    /// Called once when the stream ends, with the exit status if known.
    /// Delivered on the main queue.
    var onClose: ((Int32?) -> Void)? { get set }

    /// Keystrokes, pastes and control sequences, as raw bytes.
    func write(_ bytes: ArraySlice<UInt8>)

    /// The terminal changed size (rotation, split view, keyboard).
    func resize(columns: Int, rows: Int)

    /// Ends the stream. Idempotent.
    func close()

    /// True while the stream can still carry bytes.
    var isOpen: Bool { get }
}

/// Which engine backs a `TerminalIO`, so the UI can say what is running.
public enum TerminalIOKind: String, Sendable, CaseIterable {
    /// The integrated interpreter: no process, no PTY, line-oriented.
    case localShell
    /// A WebAssembly module running in-process through WasmKit/WASI.
    case wasm
    /// A remote shell with an allocated PTY over SSH.
    case sshPTY

    public var displayName: String {
        switch self {
        case .localShell: return "Integrated shell"
        case .wasm: return "WebAssembly"
        case .sshPTY: return "SSH session"
        }
    }

    /// True when the other side owns its line discipline and echo, so the
    /// local terminal must not echo or edit input itself.
    public var ownsLineDiscipline: Bool {
        switch self {
        case .localShell: return false
        case .wasm, .sshPTY: return true
        }
    }
}

/// A `TerminalIO` over two closures: the shape every adapter uses, and the one
/// the tests drive without a network or a simulator.
public final class ClosureTerminal: TerminalIO, @unchecked Sendable {
    public let kind: TerminalIOKind
    public var onOutput: ((ArraySlice<UInt8>) -> Void)?
    public var onClose: ((Int32?) -> Void)?

    private let lock = NSLock()
    private var open = true
    /// Receives the bytes written by the user, in order.
    private let sink: (ArraySlice<UInt8>) -> Void
    /// Records every resize, so a test can check the PTY was told.
    private(set) var resizes: [(columns: Int, rows: Int)] = []
    /// Every byte written, for a test to assert what the keyboard sent.
    private(set) var written: [UInt8] = []

    public init(
        kind: TerminalIOKind,
        sink: @escaping (ArraySlice<UInt8>) -> Void = { _ in }
    ) {
        self.kind = kind
        self.sink = sink
    }

    public var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return open
    }

    public func write(_ bytes: ArraySlice<UInt8>) {
        guard isOpen else { return }
        lock.lock()
        written.append(contentsOf: bytes)
        lock.unlock()
        sink(bytes)
    }

    public func resize(columns: Int, rows: Int) {
        lock.lock()
        resizes.append((columns, rows))
        lock.unlock()
    }

    public func close() {
        lock.lock()
        let wasOpen = open
        open = false
        lock.unlock()
        if wasOpen { onClose?(0) }
    }

    /// Pushes program output into the terminal, as the other side would.
    public func emit(_ text: String) {
        guard isOpen else { return }
        onOutput?(ArraySlice(Array(text.utf8)))
    }

    /// Ends the stream from the program's side.
    public func finish(status: Int32?) {
        lock.lock()
        let wasOpen = open
        open = false
        lock.unlock()
        if wasOpen { onClose?(status) }
    }
}
