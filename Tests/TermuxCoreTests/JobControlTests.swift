import XCTest
@testable import TermuxCore

/// Tests for the cooperative job table and its `jobs`, `fg`, `bg`, `wait`
/// commands. These pin the behaviour the app promises: background jobs are
/// registered, listed and joined; the commands are honest about what the
/// integrated shell can and cannot do (no frozen foreground process).
final class JobControlTests: XCTestCase {

    private func makeSession() -> ShellSession {
        ShellSession(filesystem: InMemoryFileSystem())
    }

    func testBackgroundJobRegistersAndFinishes() throws {
        let session = makeSession()
        let output = ShellIO.capturing()
        let context = ShellContext(
            filesystem: session.filesystem,
            environment: session.env,
            io: output.io,
            commandRegistry: session.registry,
            session: session
        )
        context.jobTable = session.jobs

        let script = try ShellParser.parse(
            line: "echo hello &",
            environment: session.environment,
            home: session.filesystem.home,
            lastExitCode: 0
        )
        ShellInterpreter().execute(script, in: context)

        // The job is registered immediately, and the table announces it.
        XCTAssertEqual(session.jobs.all.count, 1)
        XCTAssertTrue(output.output().contains("[1]"))
        // Wait for the utility queue to finish it.
        session.jobs.waitAll()
        let job = try XCTUnwrap(session.jobs.all.first)
        XCTAssertEqual(job.state, .done)
        XCTAssertEqual(job.status, 0)
    }

    func testFgOnFinishedJobReportsItsStatus() throws {
        let session = makeSession()
        let job = session.jobs.start(named: "sleep-ish")
        session.jobs.finish(job, status: 7)

        let (io, text) = ShellIO.capturing()
        let context = ShellContext(
            filesystem: session.filesystem,
            environment: session.env,
            io: io,
            commandRegistry: .standard()
        )
        context.jobTable = session.jobs
        let status = ShellInterpreter().execute(
            try ShellParser.parse(line: "fg %1", environment: [:], home: "/", lastExitCode: 0),
            in: context
        )
        XCTAssertEqual(status, 7)
        XCTAssertTrue(text().contains("sleep-ish"))
    }

    func testJobsIsSilentWhenNothingRuns() {
        let session = makeSession()
        let (io, text) = ShellIO.capturing()
        let context = ShellContext(
            filesystem: session.filesystem,
            environment: session.env,
            io: io,
            commandRegistry: .standard()
        )
        context.jobTable = session.jobs
        let status = ShellInterpreter().execute(
            try! ShellParser.parse(line: "jobs", environment: [:], home: "/", lastExitCode: 0),
            in: context
        )
        XCTAssertEqual(status, 0)
        XCTAssertEqual(text(), "")
    }

    func testFgWithUnknownJobFails() {
        let (io, text) = ShellIO.capturing()
        let context = ShellContext(
            filesystem: InMemoryFileSystem(),
            environment: [:],
            io: io,
            commandRegistry: .standard()
        )
        let table = JobTable()   // kept alive: the context references it weakly
        context.jobTable = table
        let status = ShellInterpreter().execute(
            try! ShellParser.parse(line: "fg %9", environment: [:], home: "/", lastExitCode: 0),
            in: context
        )
        XCTAssertEqual(status, 1)
        XCTAssertTrue(text().contains("no such job"))
    }

    func testWaitReturnsWhenEveryJobIsDone() {
        let table = JobTable()
        let job = table.start(named: "quick")
        table.finish(job, status: 0)
        table.waitAll()   // must return, not hang
        let refreshed = table.job(number: job.id)
        XCTAssertEqual(refreshed?.state, .done)
    }

    func testSessionRunsBackgroundLineEndToEnd() {
        let session = makeSession()
        _ = session.run("echo from-bg &")
        session.jobs.waitAll()
        XCTAssertEqual(session.jobs.all.count, 1)
        XCTAssertEqual(session.jobs.all[0].name, "echo from-bg")
        XCTAssertEqual(session.jobs.all[0].state, .done)
    }
}
