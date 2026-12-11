import Foundation
import SwiftUI
import TermuxCore

// MARK: - Siri, Shortcuts and Spotlight

#if canImport(AppIntents)
import AppIntents

/// An intent can run before the UI exists, so "no model yet" is a real state
/// to report rather than a silent no-op.
enum IntentError: Error, CustomStringConvertible {
    case appNotRunning

    var description: String {
        "Open the app once before using this shortcut."
    }
}

/// "Run a command in Toish" for Siri and the Shortcuts app.
@available(iOS 16.0, *)
struct RunCommandIntent: AppIntent {
    static var title: LocalizedStringResource = "Run a command in Toish"
    static var description = IntentDescription("Runs a shell command in a new Toish session.")
    /// Shortcuts and Siri should not pull the app to the foreground just to
    /// start a command, but the terminal is where the output appears, so the
    /// app does open: `openAppWhenRun` is true rather than pretending otherwise.
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Command")
    var command: String

    init() {}

    init(command: String) {
        self.command = command
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let model = AppModel.shared else {
            throw IntentError.appNotRunning
        }
        model.runFromIntent(command)
        return .result()
    }
}

/// "Launch a Toish profile" for Siri and Shortcuts.
@available(iOS 16.0, *)
struct LaunchProfileIntent: AppIntent {
    static var title: LocalizedStringResource = "Launch a Toish profile"
    static var description = IntentDescription("Starts a session from a saved profile.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Profile name")
    var profileName: String

    init() {}

    init(profileName: String) {
        self.profileName = profileName
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let model = AppModel.shared else {
            throw IntentError.appNotRunning
        }
        model.launchProfileFromIntent(named: profileName)
        return .result()
    }
}

/// What Siri can do with the app, without a shortcut being created by hand.
@available(iOS 16.0, *)
struct ToishShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunCommandIntent(),
            phrases: [
                "Run a command in \(.applicationName)",
            ],
            shortTitle: "Run command",
            systemImageName: "terminal"
        )
        AppShortcut(
            intent: LaunchProfileIntent(),
            phrases: [
                "Launch a profile in \(.applicationName)",
            ],
            shortTitle: "Launch profile",
            systemImageName: "square.stack.3d.up"
        )
    }
}
#endif
