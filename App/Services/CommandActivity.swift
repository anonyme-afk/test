import Foundation

#if canImport(ActivityKit)
import ActivityKit

/// What a running command shows on the Lock Screen and in the Dynamic Island.
///
/// A Live Activity is **display only**: Apple's rules (and physics) do not let
/// it extend execution. It exists so the user can see that a command is still
/// running, and its progress, while the app itself is suspended. The work that
/// actually survives is the persisted session and command queue.
public struct CommandActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        /// The command line being run, already truncated for display.
        public var command: String
        /// Output lines produced so far, for a short preview.
        public var recentOutput: String
        /// When the command started, so the activity can show elapsed time.
        public var startedAt: Date
        /// Set when the command finished: the activity then shows the result
        /// briefly instead of a spinner.
        public var finished: Bool
        public var exitCode: Int32?

        public init(
            command: String,
            recentOutput: String = "",
            startedAt: Date = Date(),
            finished: Bool = false,
            exitCode: Int32? = nil
        ) {
            self.command = command
            self.recentOutput = recentOutput
            self.startedAt = startedAt
            self.finished = finished
            self.exitCode = exitCode
        }
    }

    /// The session the command belongs to, so a tap can open the right tab.
    public var sessionTitle: String

    public init(sessionTitle: String) {
        self.sessionTitle = sessionTitle
    }
}

/// Starts, updates and ends the Live Activity for a running command.
///
/// Every method is a no-op when activities are not enabled or not permitted,
/// which is the normal case on a device with the setting off: the app must
/// never depend on one existing.
/// The class is main-actor bound because ActivityKit is, but its initializer
/// is not: `TerminalController` creates it from a plain property initializer,
/// which runs outside any actor.
@available(iOS 16.2, *)
@MainActor
final class CommandActivity {

    private var activity: Activity<CommandActivityAttributes>?

    nonisolated init() {}

    func start(sessionTitle: String, command: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = CommandActivityAttributes(sessionTitle: sessionTitle)
        let state = CommandActivityAttributes.ContentState(command: String(command.prefix(80)))
        activity = try? Activity.request(
            attributes: attributes,
            content: .init(state: state, staleDate: nil)
        )
    }

    func update(output: String) {
        guard let activity else { return }
        let state = CommandActivityAttributes.ContentState(
            command: activity.content.state.command,
            recentOutput: String(output.suffix(200)),
            startedAt: activity.content.state.startedAt
        )
        Task {
            await activity.update(.init(state: state, staleDate: nil))
        }
    }

    func finish(exitCode: Int32?) {
        guard let activity else { return }
        let previous = activity.content.state
        let state = CommandActivityAttributes.ContentState(
            command: previous.command,
            recentOutput: previous.recentOutput,
            startedAt: previous.startedAt,
            finished: true,
            exitCode: exitCode
        )
        Task {
            // The final state stays visible for a moment before the system
            // removes it; `dismissalPolicy` is set by the widget configuration.
            await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .after(.now + 5))
        }
        self.activity = nil
    }

    var isActive: Bool { activity != nil }
}
#else
/// Placeholder for platforms without ActivityKit: the calls compile and do
/// nothing, so the terminal code needs no `#if` around every use.
@MainActor
final class CommandActivity {
    nonisolated init() {}
    func start(sessionTitle: String, command: String) {}
    func update(output: String) {}
    func finish(exitCode: Int32?) {}
    var isActive: Bool { false }
}
#endif
