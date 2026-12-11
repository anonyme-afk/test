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

    /// Long-running work, as opposed to the refresh's quick flush.
    ///
    /// Apple documents that a processing task "can run for minutes", which is
    /// the honest ceiling: it covers a big download, a package install or an
    /// index rebuild, not a daemon that keeps a process alive. It needs
    /// `requiresExternalPower`/`requiresNetworkConnectivity` to be declared
    /// honestly, so the system can decide when to give the slot.
    static let processingIdentifier = "app.toish.processing"

    /// Must be called before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: refreshIdentifier,
            using: nil
        ) { task in
            handle(task as? BGAppRefreshTask)
        }
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: processingIdentifier,
            using: nil
        ) { task in
            handleProcessing(task as? BGProcessingTask)
        }
    }

    /// Asks the system for the next opportunity. The system decides whether
    /// and when it runs; a refused request is normal and not an error.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Queues a long job. The system still decides when, and may never run it:
    /// callers must treat it as an opportunity, never as a guarantee.
    static func scheduleProcessing(needsNetwork: Bool = true, needsPower: Bool = false) {
        let request = BGProcessingTaskRequest(identifier: processingIdentifier)
        request.requiresNetworkConnectivity = needsNetwork
        request.requiresExternalPower = needsPower
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handleProcessing(_ task: BGProcessingTask?) {
        guard let task else { return }
        var finished = false
        func finish(_ success: Bool) {
            guard !finished else { return }
            finished = true
            task.setTaskCompleted(success: success)
        }
        task.expirationHandler = {
            NotificationCenter.default.post(name: .toishProcessingCancelRequested, object: nil)
            finish(false)
        }
        // The model flushes first and then works until it is done or the
        // system takes the time back through the expiration handler.
        NotificationCenter.default.post(name: .toishFlushRequested, object: nil)
        NotificationCenter.default.post(name: .toishProcessingRequested, object: nil)
        scheduleProcessing()
        finish(true)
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

extension Notification.Name {
    /// Posted when iOS grants a processing slot: long work may start.
    static let toishProcessingRequested = Notification.Name("app.toish.processingRequested")
    /// Posted when the processing slot is taken back: long work must stop.
    static let toishProcessingCancelRequested = Notification.Name("app.toish.processingCancelRequested")
}
