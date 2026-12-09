import SwiftUI
import UIKit
import TermuxCore

/// The terminal tab: grid above, input bar with the keys a phone keyboard
/// cannot produce below.
struct TerminalPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Group {
                if let session = model.selectedSession {
                    TerminalSessionView(session: session)
                        .id(session.id)
                } else {
                    ContentUnavailableView(
                        "No session",
                        systemImage: "terminal",
                        description: Text("Start one from Home or Profiles.")
                    )
                }
            }
            .navigationTitle(model.selectedSession?.title ?? "Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    sessionMenu
                }
            }
        }
    }

    @ViewBuilder
    private var sessionMenu: some View {
        Menu {
            ForEach(model.sessions) { session in
                Button(session.title) { model.selectedSessionID = session.id }
            }
            if model.sessions.isEmpty {
                Text("No sessions")
            }
        } label: {
            Image(systemName: "rectangle.on.rectangle")
        }
        .accessibilityLabel("Switch session")
    }
}

/// One session's live view, owning its controller.
private struct TerminalSessionView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var controller: TerminalController
    @FocusState private var inputFocused: Bool

    init(session: ShellSession) {
        _controller = StateObject(wrappedValue: TerminalController(session: session))
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalScreenView(
                controller: controller,
                fontSize: model.fontSize,
                theme: model.theme
            )
            .overlay(alignment: .topTrailing) { runningBadge }

            if !controller.completionCandidates.isEmpty {
                completionBar
            }

            Divider()
            inputBar
            keyBar
        }
        .background(model.theme.background)
        .onAppear {
            // Persisting from the controller keeps the snapshot honest: it is
            // taken after the command finished, never while it is running.
            controller.onCommandFinished = { [weak model, weak session = controller.session] in
                guard let model, let session else { return }
                // The controller calls this from the main queue; the explicit
                // MainActor hop keeps that true if the queue ever changes.
                Task { @MainActor in model.persist(session) }
            }
            inputFocused = true
        }
    }

    /// Shown only while something is running, so the user knows why a command
    /// has not answered yet and can stop it.
    @ViewBuilder
    private var runningBadge: some View {
        if controller.isRunning {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(controller.queuedCount > 0 ? "Running (\(controller.queuedCount) queued)" : "Running")
                    .font(.caption2)
                Button("Stop") { controller.stop() }
                    .font(.caption2.bold())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.thinMaterial, in: Capsule())
            .padding(8)
            .accessibilityElement(children: .combine)
        }
    }

    private var completionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(controller.completionCandidates.prefix(40), id: \.self) { candidate in
                    Button(candidate) {
                        controller.acceptCandidate(candidate)
                        inputFocused = true
                    }
                    .font(.system(.caption, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(model.theme.background)
    }

    private var inputBar: some View {
        HStack(spacing: 6) {
            Text(controller.prompt)
                .font(.system(size: model.fontSize, design: .monospaced))
                .foregroundStyle(model.theme.accent)
                .lineLimit(1)

            TextField("Command", text: $controller.input)
                .font(.system(size: model.fontSize, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($inputFocused)
                .onSubmit { controller.submit() }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                symbolKey("Tab", systemImage: "arrow.right.to.line") { controller.complete() }
                symbolKey("Up", systemImage: "arrow.up") { controller.recallPrevious() }
                symbolKey("Down", systemImage: "arrow.down") { controller.recallNext() }
                symbolKey("Escape", systemImage: "escape") { controller.cancelInput() }
                key("Interrupt", "^C") {
                    controller.cancelInput()
                    controller.stop()
                }
                key("Clear", "clear") { controller.run("clear") }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private func symbolKey(_ label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(uiColor: .systemBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func key(_ label: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.callout, design: .monospaced))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(uiColor: .systemBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
