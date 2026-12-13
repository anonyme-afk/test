import Foundation
import Combine
import TermuxCore

/// Bridges a `ShellSession` (which produces text) and a `TerminalScreen`
/// (which turns that text into a grid).
///
/// Two properties matter more than anything else in this file:
///
/// 1. **Nothing blocking touches the main thread.** `ShellSession.run` is
///    synchronous and can take seconds (a recursive `find`, a large `grep`).
///    It therefore runs on a private serial queue. The keyboard stays
///    responsive and the scroll view keeps moving while a command executes.
///
/// 2. **Only the main queue mutates published state.** The screen and every
///    `@Published` property are written on the main queue, so SwiftUI never
///    reads a half-written row while a worker is appending to the transcript.
///
/// The class is `@unchecked Sendable` for one reason: `workQueue.async` is a
/// `@Sendable` closure and it captures `self`. Every field it touches is either
/// confined to the worker (`session`) or confined to the main queue (`screen`,
/// `revision`, the `@Published` set), and the hand-off points are the two
/// `DispatchQueue.main.async` hops below.
final class TerminalController: ObservableObject, @unchecked Sendable {

    struct CursorLocation {
        let row: Int
        let column: Int
    }

    let session: ShellSession
    let screen: TerminalScreen

    /// Bumped whenever the screen changes, so SwiftUI redraws.
    @Published private(set) var revision: Int = 0
    @Published var input: String = ""

    /// True while a command is executing on the worker queue.
    @Published private(set) var isRunning = false

    /// Number of lines waiting behind the running one.
    @Published private(set) var queuedCount: Int = 0

    /// Tab-completion suggestions for the current input.
    @Published private(set) var completionCandidates: [String] = []
    @Published private(set) var terminalRevision: Int = 0

    /// Main-thread copy of the prompt. The view must not read
    /// `session.prompt` directly: the session is mutated on the worker queue.
    @Published private(set) var promptText: String = ""

    /// Main-thread copy of the command history, same reason.
    @Published private(set) var history: [String] = []

    /// Called on the main queue after a command finishes, so the app model can
    /// persist the session without polling.
    var onCommandFinished: (() -> Void)?

    private let workQueue = DispatchQueue(label: "app.toish.shell.run", qos: .userInitiated)

    /// Lines submitted but not started. Main queue only.
    private var pendingLines: [String] = []

    /// Where the queue is written so a suspension does not lose typed input.
    /// Nil disables persistence, which is what tests and the CLI want.
    var queueStore: CommandQueueStore?

    /// Stdin of the running command, replaced for every command so a closed
    /// input (Ctrl-C, Ctrl-D) never leaks into the next one.
    private var liveInput = InteractiveInput()

    /// Shows a long command on the Lock Screen. Display only: it never keeps
    /// the app running, it just reports what is happening.
    let commandActivity = CommandActivity()
    /// A command shorter than this does not get a Live Activity: flashing one
    /// for every `ls` would be noise, and iOS rate-limits them anyway.
    private let activityThreshold: TimeInterval = 1

    private var historyCursor: Int?
    private var terminalChunks: [String] = []
    private var pendingTerminalInput = ""

    init(session: ShellSession, rows: Int = 40, columns: Int = 200) {
        self.session = session
        self.screen = TerminalScreen(rows: rows, columns: columns, scrollbackLimit: 4000)
        self.screen.convertLineFeedToCarriageReturn = true
        replay()
    }

    // MARK: - Feeding

    /// Rebuilds the screen from the saved transcript. Called on creation and
    /// after a session is restored from disk.
    func replay() {
        screen.reset()
        terminalChunks.removeAll(keepingCapacity: true)
        for entry in session.transcript {
            if entry.stream != .input {
                screen.feed(entry.text)
                terminalChunks.append(entry.text)
            }
        }
        syncSessionState()
        if !session.exitRequested {
            terminalChunks.append(session.prompt)
        }
        terminalRevision &+= 1
        revision &+= 1
    }

    func terminalOutputSnapshot() -> [String] { terminalChunks }

    /// Full-screen terminal input uses a local line discipline for the
    /// in-process shell. Remote commands are sent when Return is pressed.
    func handleTerminalInput(_ data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        // In an interactive SSH session the remote side owns the line
        // discipline: keys go up unchanged, and the local echo and history
        // below must not run, or the user would see everything twice.
        if let remote = remoteInputByteSink {
            remote(data)
            return
        }
        if bytes == [27, 91, 65] || bytes == [27, 79, 65] {
            recallPrevious()
            pendingTerminalInput = input
            return
        }
        if bytes == [27, 91, 66] || bytes == [27, 79, 66] {
            recallNext()
            pendingTerminalInput = input
            return
        }
        let text = String(decoding: data, as: UTF8.self)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 3: // Ctrl-C
                pendingTerminalInput = ""
                input = ""
                // Unblocks a command waiting on stdin before asking it to stop.
                liveInput.close()
                stop()
            case 8, 127: // Backspace
                if !pendingTerminalInput.isEmpty { pendingTerminalInput.removeLast() }
                input = pendingTerminalInput
            case 9: // Tab
                input = pendingTerminalInput
                complete()
                pendingTerminalInput = input
            case 10, 13: // Return
                let line = pendingTerminalInput
                pendingTerminalInput = ""
                input = ""
                if isRunning {
                    // A command is already reading: the line goes to it, which
                    // is what makes `read`, `cat` and `while read` interactive.
                    liveInput.send(line + "\n")
                    return
                }
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { enqueue(line) }
            case 27: // Escape and cursor-key sequences are handled by SwiftTerm.
                break
            default:
                if !CharacterSet.controlCharacters.contains(scalar) {
                    pendingTerminalInput.unicodeScalars.append(scalar)
                    input = pendingTerminalInput
                }
            }
        }
    }

    /// When set, keystrokes are sent here instead of running the local shell.
    /// This is the seam the three engines share: an SSH PTY, a WASI module or
    /// the integrated shell all look the same from the terminal's side.
    var inputTarget: TerminalIO?

    /// Backing store for `inputTarget`, so an existing call site that only
    /// knows about a byte sink keeps working during the migration.
    var remoteInputByteSink: ((ArraySlice<UInt8>) -> Void)? {
        get { inputTarget.map { target in { bytes in target.write(bytes) } } ?? legacyByteSink }
        set { legacyByteSink = newValue }
    }

    /// The plain closure sink used when no `TerminalIO` is attached.
    private var legacyByteSink: ((ArraySlice<UInt8>) -> Void)?

    /// Attaches an engine. Its output goes to the screen and its close ends the
    /// session exactly as a finished remote shell does.
    func attach(_ target: TerminalIO) {
        inputTarget = target
        target.onOutput = { [weak self] bytes in
            guard let self else { return }
            self.receiveRemoteOutput(bytes)
        }
        target.onClose = { [weak self] status in
            guard let self else { return }
            self.inputTarget = nil
            self.revision &+= 1
            _ = status
        }
    }

    /// Detaches the engine, closing it first.
    func detach() {
        inputTarget?.close()
        inputTarget = nil
    }

    /// When set, raw output from a remote session is fed to the terminal.
    func receiveRemoteOutput(_ bytes: ArraySlice<UInt8>) {
        let text = String(decoding: bytes, as: UTF8.self)
        screen.feed(text)
        terminalChunks.append(text)
        terminalRevision &+= 1
        revision &+= 1
    }

    /// Copies the session fields the UI shows into published properties.
    /// Main queue only.
    private func syncSessionState() {
        promptText = session.prompt
        history = session.history
    }

    // MARK: - Running

    /// Queues the current input line. Returns immediately.
    func submit() {
        let line = input
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        input = ""
        historyCursor = nil
        completionCandidates = []
        enqueue(line)
    }

    /// Queues a line that was not typed in the input field (a toolbar key).
    func run(_ line: String) {
        enqueue(line)
    }

    private func enqueue(_ line: String) {
        pendingLines.append(line)
        queuedCount = pendingLines.count
        saveQueue()
        startNextIfIdle()
    }

    /// Writes the pending lines to disk. Called on every change to the queue, so
    /// the file always matches what is about to run.
    private func saveQueue() {
        guard let queueStore else { return }
        queueStore.save(CommandQueue(lines: pendingLines), for: session.id)
    }

    /// Restores the lines left over from before a suspension and starts them.
    ///
    /// Called once when the view appears, before anything else is queued: the
    /// running command of the previous launch is gone (iOS killed the process),
    /// but what the user typed after it is not.
    func restoreQueue() {
        guard let queueStore, let saved = queueStore.load(for: session.id), !saved.isEmpty else { return }
        // The first line was the running one last time; it never finished, so
        // it is put back at the front to run again rather than lost.
        pendingLines = saved.lines
        queuedCount = pendingLines.count
        startNextIfIdle()
    }

    /// Stops what can honestly be stopped.
    ///
    /// The interpreter is synchronous and has no threads to kill, so:
    /// * lines not yet started are dropped immediately;
    /// * the running command is asked to stop through its cooperative flag,
    ///   which it polls between pipeline stages.
    ///
    /// A single long command that never checkpoints (one regex over a huge
    /// file) runs to completion. The UI says "Stopping" rather than claiming
    /// an instant interrupt, because that is what actually happens.
    func stop() {
        pendingLines.removeAll()
        queuedCount = 0
        saveQueue()
        session.cancel()
    }

    private func startNextIfIdle() {
        guard !isRunning, !pendingLines.isEmpty else { return }
        let line = pendingLines.removeFirst()
        queuedCount = pendingLines.count
        saveQueue()
        isRunning = true
        liveInput = InteractiveInput()
        session.interactiveInput = liveInput

        let startedAt = Date()
        // Captured by the worker closure and by the main-queue completion:
        // the box keeps them sharing one value without a data race.
        final class ActivityState: @unchecked Sendable {
            private let lock = NSLock()
            private var started = false
            var startedFlag: Bool {
                get { lock.withLock { started } }
                set { lock.withLock { started = newValue } }
            }
        }
        let activity = ActivityState()
        workQueue.async { [weak self] in
            guard let self else { return }
            let status = self.session.run(line) { entry in
                let text = entry.text
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard entry.stream != .input else { return }
                    self.screen.feed(text)
                    self.terminalChunks.append(text)
                    self.terminalRevision &+= 1
                    self.revision &+= 1
                    // A command that is still running after the threshold gets
                    // an activity; later output updates it.
                    if !activity.startedFlag, Date().timeIntervalSince(startedAt) >= self.activityThreshold {
                        activity.startedFlag = true
                        self.commandActivity.start(sessionTitle: self.session.title, command: line)
                    }
                    if activity.startedFlag {
                        self.commandActivity.update(output: text)
                    }
                }
            }
            _ = status
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.syncSessionState()
                if !self.session.exitRequested {
                    self.terminalChunks.append(self.session.prompt)
                    self.terminalRevision &+= 1
                }
                self.revision &+= 1
                self.isRunning = false
                if activity.startedFlag {
                    self.commandActivity.finish(exitCode: status)
                }
                self.onCommandFinished?()
                self.startNextIfIdle()
            }
        }
    }

    func cancelInput() {
        input = ""
        completionCandidates = []
    }

    // MARK: - History

    func recallPrevious() {
        guard !history.isEmpty else { return }
        let index = historyCursor.map { max(0, $0 - 1) } ?? (history.count - 1)
        historyCursor = index
        input = history[index]
    }

    func recallNext() {
        guard let cursor = historyCursor else { return }
        let next = cursor + 1
        if next >= history.count {
            historyCursor = nil
            input = ""
        } else {
            historyCursor = next
            input = history[next]
        }
    }

    // MARK: - Completion

    func complete() {
        let matches = session.completions(for: input)
        guard !matches.isEmpty else {
            completionCandidates = []
            return
        }
        if matches.count == 1 {
            replaceLastWord(with: matches[0], addSpace: !matches[0].hasSuffix("/"))
            completionCandidates = []
            return
        }
        let common = Self.longestCommonPrefix(matches)
        if common.count > (lastWord(of: input)?.count ?? 0) {
            replaceLastWord(with: common, addSpace: false)
        }
        completionCandidates = matches
    }

    func acceptCandidate(_ candidate: String) {
        replaceLastWord(with: candidate, addSpace: !candidate.hasSuffix("/"))
        pendingTerminalInput = input
        completionCandidates = []
    }

    private func replaceLastWord(with replacement: String, addSpace: Bool) {
        if let range = input.range(of: "[^ ]*$", options: .regularExpression) {
            var updated = String(input[input.startIndex..<range.lowerBound]) + replacement
            if addSpace { updated += " " }
            input = updated
        } else {
            input = replacement + (addSpace ? " " : "")
        }
    }

    private func lastWord(of text: String) -> String? {
        text.split(separator: " ").last.map(String.init)
    }

    static func longestCommonPrefix(_ values: [String]) -> String {
        guard let first = values.first else { return "" }
        var prefix = first
        for value in values.dropFirst() {
            while !value.hasPrefix(prefix) && !prefix.isEmpty {
                prefix.removeLast()
            }
            if prefix.isEmpty { break }
        }
        return prefix
    }

    // MARK: - Rendering

    /// Everything the view needs to draw one frame, computed from a single
    /// pass over the screen.
    ///
    /// It used to call `allRuns()` three times per redraw (rows, first index,
    /// cursor), and `allRuns()` rebuilds every run of every row including the
    /// whole scrollback. On a long session that is thousands of rows rebuilt
    /// three times per keystroke. One snapshot fixes both the cost and the
    /// risk of the three reads disagreeing mid-frame.
    struct RenderSnapshot {
        let rows: [[TerminalRun]]
        let firstRow: Int
        /// Cursor position relative to `rows`, or nil when hidden.
        let cursor: CursorLocation?
    }

    func renderSnapshot() -> RenderSnapshot {
        let rows = screen.allRuns()
        let firstRow = max(0, rows.count - screen.rows)

        var cursor: CursorLocation?
        if screen.cursorVisible {
            let row = firstRow + screen.cursorRow
            if rows.indices.contains(row) {
                cursor = CursorLocation(row: row, column: screen.cursorColumn)
            }
        }
        return RenderSnapshot(rows: rows, firstRow: firstRow, cursor: cursor)
    }

    /// Fits the grid to the space the view actually has.
    ///
    /// The grid used to be fixed at 200 columns, so on a 390 pt iPhone every
    /// line ran off the right edge. Column count now follows the measured
    /// width of one monospaced cell, and row count the measured line height.
    /// `TerminalScreen.resize` keeps the content and clamps the cursor, so a
    /// rotation does not lose the scrollback.
    func resize(rows: Int, columns: Int) {
        let targetRows = max(1, rows)
        let targetColumns = max(1, columns)
        guard targetRows != screen.rows || targetColumns != screen.columns else { return }
        screen.resize(rows: targetRows, columns: targetColumns)
        revision &+= 1
    }

    var prompt: String { promptText }
}
