import Foundation
import Combine
import TermuxCore

/// Drives an interactive SSH session for a terminal view.
///
/// A PTY session is not a shell session: the remote side owns the prompt, the
/// line discipline and the escape sequences, so nothing here parses the input.
/// Every keystroke goes up as bytes, every byte from the server goes into the
/// terminal's VT parser, and the shell's own commands are not involved.
///
/// It is kept separate from `TerminalController` so the local shell keeps its
/// synchronous, testable path, and a remote session is an explicit choice.
/// It conforms to `ObservableObject` only so SwiftUI can own its lifetime
/// through `@StateObject`: a terminal bridge must survive view re-creation, and
/// it publishes nothing (the terminal itself is the UI).
final class SSHTerminalBridge: ObservableObject, @unchecked Sendable {

    /// Bytes from the server: feed them to the terminal view as-is.
    /// Always delivered on the main queue.
    private var outputHandler: ((ArraySlice<UInt8>) -> Void)?
    /// Called once when the session ends, with the exit status if known.
    /// Always delivered on the main queue.
    private var closeHandler: ((Int32?) -> Void)?

    var onOutput: ((ArraySlice<UInt8>) -> Void)? {
        get { outputHandler }
        set { outputHandler = newValue }
    }

    var onClose: ((Int32?) -> Void)? {
        get { closeHandler }
        set { closeHandler = newValue }
    }
    /// Connection progress and errors, shown in the terminal like a shell
    /// notice. Always delivered on the main queue.
    var onNotice: ((String) -> Void)?

    /// The one place that crosses from the network threads to the UI: the
    /// terminal screen and every published property must only be touched on
    /// the main queue.
    private func deliver(_ action: @escaping @Sendable () -> Void) {
        if Thread.isMainThread {
            action()
        } else {
            DispatchQueue.main.async(execute: action)
        }
    }

    private var session: SSHSession?
    private let lock = NSLock()
    private var isOpen = false

    var connected: Bool { lock.withLock { isOpen } }

    /// Opens the session in the background. The terminal comes alive when the
    /// shell is ready, so the UI is never blocked on the network.
    func open(
        request: RemoteRequest,
        credential: String?,
        columns: Int,
        rows: Int,
        knownHosts: KnownHosts.Configuration? = nil
    ) {
        onNotice?("connecting to \(request.user)@\(request.host):\(request.port)…\n")
        Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await SSHSession.open(
                    request,
                    credential: credential,
                    columns: columns,
                    rows: rows,
                    knownHosts: knownHosts,
                    onOutput: { [weak self] bytes in
                        self?.deliver { self?.onOutput?(bytes) }
                    },
                    onClose: { [weak self] status in
                        self?.lock.withLock { self?.isOpen = false }
                        self?.deliver { self?.onClose?(status) }
                    }
                )
                self.lock.withLock { self.isOpen = true }
                self.session = session
                self.onNotice?("connected\n")
            } catch {
                self.onNotice?("ssh: \(error)\n")
                self.onClose?(1)
            }
        }
    }

    /// Sends keystrokes. Ignored until the shell is ready, which is what a
    /// terminal does while a connection is still being made.
    func write(_ bytes: ArraySlice<UInt8>) {
        guard connected else { return }
        session?.write(bytes)
    }

    func resize(columns: Int, rows: Int) {
        guard connected else { return }
        session?.resize(columns: columns, rows: rows)
    }

    func close() {
        let session = self.session
        self.session = nil
        lock.withLock { isOpen = false }
        Task { await session?.close() }
    }
}

// MARK: - TerminalIO

extension SSHTerminalBridge: TerminalIO {

    var kind: TerminalIOKind { .sshPTY }

    var isOpen: Bool { connected }
}
