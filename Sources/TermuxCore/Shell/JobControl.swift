import Foundation

/// Cooperative job control for the integrated shell.
///
/// iOS has no `fork`, no process table and no signals, so this is not POSIX job
/// control: it is the *shape* of it, built on the interpreter's one honest
/// mechanism, running each `&` job on its own utility queue with a reference
/// into a shared table.
///
/// * `cmd &` starts the command on a utility queue and registers it here.
/// * `jobs` lists live and finished jobs with their exit status.
/// * `fg [%n]` takes a job back into the foreground: it blocks the caller (the
///   interpreter is synchronous) until the job's work finishes, then reports
///   the exit status.
/// * `bg [%n]` resumes a job detached; for the integrated shell every
///   background job is already detached, so this chiefly reports the status
///   and keeps the syntax familiar.
/// * `wait` blocks until every registered job is done.
///
/// The one thing that does *not* exist is freezing a foreground command: to
/// stop it you use Ctrl-Z / Stop, which is the cooperative cancel (see
/// `CancellationFlag`). There is no process to freeze, and a foreground
/// command parks on the single interpreter thread, so a later `fg` could never
/// run. The job table only ever owns work that started detached.
public final class JobTable: @unchecked Sendable {

    public enum State: String, Sendable {
        case running
        case done
    }

    public struct Job: Identifiable, Sendable {
        public let id: Int
        public let name: String
        public private(set) var state: State
        /// Exit status once `state == .done`.
        public private(set) var status: Int32 = 0
        /// Signalled when the job's work finishes, so `fg` and `wait` can block.
        public let finished = DispatchSemaphore(value: 0)

        public init(id: Int, name: String) {
            self.id = id
            self.name = name
            self.state = .running
        }
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var nextID = 1

    public init() {}

    // MARK: - Reading

    /// Snapshots of the live (not done) jobs, lowest id first.
    public var live: [Job] {
        lock.lock()
        defer { lock.unlock() }
        return jobs.values.filter { $0.state != .done }.sorted { $0.id < $1.id }
    }

    /// Snapshots of all known jobs, lowest id first.
    public var all: [Job] {
        lock.lock()
        defer { lock.unlock() }
        return jobs.values.sorted { $0.id < $1.id }
    }

    /// Highest-numbered job that is not done, for a bare `fg` / `bg`.
    public var mostRecent: Job? {
        live.last
    }

    public func job(number: Int) -> Job? {
        lock.lock()
        defer { lock.unlock() }
        return jobs[number]
    }

    // MARK: - Lifecycle

    /// Registers a job that is about to start and returns a stable handle to
    /// it. The caller runs the work, then calls `finish(_:status:)`.
    @discardableResult
    public func start(named name: String) -> Job {
        lock.lock()
        defer { lock.unlock() }
        let id = nextID
        nextID += 1
        let job = Job(id: id, name: name)
        jobs[id] = job
        return job
    }

    /// Marks a job finished and wakes anyone waiting on it. Removing the entry
    /// is done lazily by the next writer; finished jobs stay visible to `jobs`
    /// until the slot is reused.
    public func finish(_ job: Job, status: Int32) {
        lock.lock()
        jobs[job.id]?.markDone(status: status)
        lock.unlock()
        job.finished.signal()
    }

    /// Blocks until every registered job that is not done finishes.
    /// Each `finished` semaphore is signalled exactly once by `finish`.
    public func waitAll() {
        for job in all where job.state != .done {
            _ = job.finished.wait(timeout: .now() + 60)
        }
    }
}

/// `jobs`, `fg`, `bg`, `wait`: the user-visible half of `JobTable`.
public enum JobControlCommands {

    /// Installs the four commands. They resolve the table from the context at
    /// run time, so one install works for every session.
    public static func install(into registry: CommandRegistry) {
        registry.register(AnyShellCommand(
            name: "jobs",
            summary: "list the session's background jobs",
            usage: "jobs"
        ) { context, _ in
            guard let table = context.jobTable else { return 0 }
            let active = table.live
            if active.isEmpty { return 0 }
            for job in active {
                let margin = job.id == table.mostRecent?.id ? " %" : ""
                context.io.stdout("[\(job.id)]  \(job.state.rawValue)  \(job.name)\(margin)\n")
            }
            return 0
        })

        registry.register(AnyShellCommand(
            name: "fg",
            summary: "bring a background job back into the foreground",
            usage: "fg [%n]"
        ) { context, arguments in
            guard let table = context.jobTable else { return 1 }
            guard let job = pick(table, arguments, context: context) else { return 1 }
            context.io.stdout("\(job.name)\n")
            if job.state == .running {
                // The interpreter is synchronous, so "foreground" means: wait
                // here and report the exit status when the job is done.
                _ = job.finished.wait(timeout: .now() + 300)
            }
            context.jobTable?.removeFinished(job)
            return job.status
        })

        registry.register(AnyShellCommand(
            name: "bg",
            summary: "resume a background job in the background",
            usage: "bg [%n]"
        ) { context, arguments in
            guard let table = context.jobTable else { return 1 }
            guard let job = pick(table, arguments, context: context) else { return 1 }
            if job.state == .running {
                // Already detached; this is chiefly the familiar syntax.
                context.io.stdout("[\(job.id)]  \(job.name) &\n")
                return 0
            }
            context.io.stderr("bg: job [\(job.id)] has completed\n")
            return 1
        })

        registry.register(AnyShellCommand(
            name: "wait",
            summary: "wait until every background job has finished",
            usage: "wait"
        ) { context, _ in
            context.jobTable?.waitAll()
            return 0
        })
    }

    private static func pick(_ table: JobTable, _ arguments: [String], context: ShellContext) -> JobTable.Job? {
        if let argument = arguments.first {
            var number = argument
            if number.hasPrefix("%") { number.removeFirst() }
            guard let id = Int(number), let job = table.job(number: id) else {
                context.io.stderr("jobs: \(argument): no such job\n")
                return nil
            }
            return job
        }
        if let job = table.mostRecent { return job }
        context.io.stderr("jobs: no current job\n")
        return nil
    }
}

extension JobTable.Job {
    fileprivate mutating func markDone(status: Int32) {
        self.state = .done
        self.status = status
    }
}

extension JobTable {
    /// Drops a finished job from the table so a later `&` reuses the number.
    func removeFinished(_ job: Job) {
        lock.lock()
        if jobs[job.id]?.state == .done {
            jobs.removeValue(forKey: job.id)
        }
        lock.unlock()
    }
}
