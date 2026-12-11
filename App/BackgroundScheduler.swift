import Foundation
import BackgroundTasks

/// The one piece of background work the app is allowed to do.
///
/// iOS suspends the app within seconds of leaving the foreground, so there is
/// no long-running task to keep alive. What a refresh buys is a chance to
/// flush the session files before the process is frozen or killed, which is
/// exactly what `AppModel.persistAllSessions()` needs.
///
/// The identifier must also appear in `BGTaskSchedulerPermittedIdentifiers` in
/// the Info.plist, or `register` traps at launch. It is declared in
/// `project.yml`.
enum BackgroundScheduler {

    static let refreshIdentifier = "app.toish.refresh"

    /// Must be called before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: refreshIdentifier,
            using: nil
        ) { task in
            handle(task as? BGAppRefreshTask)
        }
    }

    /// Asks the system for the next opportunity. The system decides whether
    /// and when it runs; a refused request is normal and not an error.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask?) {
        guard let task else { return }

        // Whatever happens, the task must be completed or the system stops
        // granting this app further refreshes.
        var finished = false
        func finish(_ success: Bool) {
            guard !finished else { return }
            finished = true
            task.setTaskCompleted(success: success)
        }

        task.expirationHandler = {
            // Out of time: stop cleanly and keep whatever was already written.
            finish(false)
        }

        NotificationCenter.default.post(name: .toishFlushRequested, object: nil)
        finish(true)
        schedule()
    }
}

extension Notification.Name {
    /// Posted when the app should write its sessions to disk.
    static let toishFlushRequested = Notification.Name("app.toish.flushRequested")
}

extension Notification.Name {
    /// Posted when a shared JSON profile document should be imported.
    static let toishImportRequested = Notification.Name("app.toish.importRequested")
}
