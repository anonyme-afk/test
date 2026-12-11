import SwiftUI
import SwiftTerm
import TermuxCore
import UIKit

/// SwiftTerm supplies the VT parser, scrollback and native iOS terminal
/// keyboard. The in-process shell still executes a command after Return; an
/// SSH exec transport also currently receives complete lines only.
struct SwiftTermScreenView: UIViewRepresentable {
    let controller: TerminalController
    let revision: Int
    let input: String
    let prompt: String
    let fontSize: Double
    let theme: AppTheme
    /// True for an interactive SSH session: keystrokes still go through the
    /// controller (so the key bar works too), but the local echo is skipped
    /// because the server echoes them back.
    var isRemoteSession: Bool = false
    /// When set, the caller installs its own output callback (the SSH
    /// bridge) on the view's terminal.
    var remoteOutputSource: (((ArraySlice<UInt8>) -> Void) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ToishTerminalView {
        let terminal = ToishTerminalView(frame: .zero)
        terminal.font = UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        terminal.nativeForegroundColor = UIColor(theme.foreground)
        terminal.nativeBackgroundColor = UIColor(theme.background)
        if let remoteOutputSource {
            // The remote session owns the screen: its bytes are fed verbatim
            // by `TerminalController.receiveRemoteOutput`.
            // The bridge already delivers on the main queue.
            remoteOutputSource { bytes in
                controller.receiveRemoteOutput(bytes)
            }
        }
        terminal.inputHandler = { [weak terminal, weak controller, isRemoteSession] data in
            guard let terminal, let controller else { return }
            if isRemoteSession {
                // The controller forwards to the SSH bridge; echoing here as
                // well would print every keystroke twice.
                controller.handleTerminalInput(data)
                return
            }
            let bytes = Array(data)
            let wasRunning = controller.isRunning
            controller.handleTerminalInput(bytes[...])
            echo(bytes, in: terminal)
            if bytes == [27, 91, 65] || bytes == [27, 79, 65] ||
                bytes == [27, 91, 66] || bytes == [27, 79, 66] || bytes == [9] {
                let replacement = "\r\u{001B}[2K\(controller.promptText)\(controller.input)"
                terminal.feed(byteArray: Array(replacement.utf8)[...])
            }
            if bytes == [3], !wasRunning {
                terminal.feed(byteArray: Array(controller.promptText.utf8)[...])
            }
        }
        let chunks = controller.terminalOutputSnapshot()
        for chunk in chunks { terminal.feed(byteArray: Array(chunk.utf8)[...]) }
        context.coordinator.renderedCount = chunks.count
        DispatchQueue.main.async { terminal.becomeFirstResponder() }
        return terminal
    }

    func updateUIView(_ terminal: ToishTerminalView, context: Context) {
        _ = revision
        terminal.font = UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        terminal.nativeForegroundColor = UIColor(theme.foreground)
        terminal.nativeBackgroundColor = UIColor(theme.background)
        let chunks = controller.terminalOutputSnapshot()
        guard context.coordinator.renderedCount < chunks.count else { return }
        for chunk in chunks[context.coordinator.renderedCount...] {
            terminal.feed(byteArray: Array(chunk.utf8)[...])
        }
        context.coordinator.renderedCount = chunks.count
        if context.coordinator.renderedInput != input {
            terminal.feed(byteArray: Array("\r\u{001B}[2K\(prompt)\(input)".utf8)[...])
            context.coordinator.renderedInput = input
        }
    }

    private func echo(_ bytes: [UInt8], in terminal: ToishTerminalView) {
        if bytes == [13] || bytes == [10] {
            terminal.feed(byteArray: [13, 10])
        } else if bytes == [8] || bytes == [127] {
            terminal.feed(byteArray: [8, 32, 8])
        } else if bytes == [3] {
            terminal.feed(byteArray: Array("^C\r\n".utf8)[...])
        } else if bytes.first == 27 {
            return
        } else {
            let text = String(decoding: bytes, as: UTF8.self)
            let printable = String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            if !printable.isEmpty { terminal.feed(byteArray: Array(printable.utf8)[...]) }
        }
    }

    final class Coordinator {
        var renderedCount = 0
        var renderedInput = ""
    }
}

@MainActor
final class ToishTerminalView: TerminalView {
    var inputHandler: ((ArraySlice<UInt8>) -> Void)?

    override nonisolated func send(source: Terminal, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        DispatchQueue.main.async { [weak self] in self?.inputHandler?(bytes[...]) }
    }
}
