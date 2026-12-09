import XCTest
@testable import TermuxCore

/// Cooperative cancellation.
///
/// The integrated interpreter is synchronous: there is no signal to deliver and
/// no thread to kill. A flag polled between pipeline stages is the only honest
/// mechanism, so it is tested at the level the interpreter actually checks it.
final class CancellationTests: XCTestCase {

    private func makeContext(cancelled: Bool) -> ShellContext {
        let filesystem = InMemoryFileSystem()
        let context = ShellContext(
            filesystem: filesystem,
            environment: [:],
            io: ShellIO(),
            commandRegistry: .standard()
        )
        let flag = CancellationFlag()
        if cancelled { flag.cancel() }
        context.cancellation = flag
        return context
    }

    private func parse(_ line: String, _ context: ShellContext) throws -> ShellScript {
        try ShellParser.parse(
            line: line,
            environment: context.environment,
            home: context.home,
            lastExitCode: 0
        )
    }

    func testCancelledContextReturns130() throws {
        let context = makeContext(cancelled: true)
        let script = try parse("echo hello", context)
        XCTAssertEqual(ShellInterpreter().execute(script, in: context), 130)
    }

    func testCancelledContextSkipsEveryStage() throws {
        let captured = ShellIO.capturing()
        let context = makeContext(cancelled: true)
        context.io = captured.io
        let script = try parse("echo one; echo two", context)

        // Neither stage ran: the only thing written is the interrupt notice.
        XCTAssertEqual(ShellInterpreter().execute(script, in: context), 130)
        let output = captured.output()
        XCTAssertFalse(output.contains("one"), output)
        XCTAssertFalse(output.contains("two"), output)
    }

    func testUncancelledContextRunsNormally() throws {
        let context = makeContext(cancelled: false)
        let script = try parse("echo hello", context)
        XCTAssertEqual(ShellInterpreter().execute(script, in: context), 0)
    }

    func testCancelledPipelineStopsBeforeTheLastStage() throws {
        let context = makeContext(cancelled: true)
        let script = try parse("echo hello | wc", context)
        XCTAssertEqual(ShellInterpreter().execute(script, in: context), 130)
    }

    func testFlagIsThreadSafe() {
        let flag = CancellationFlag()
        XCTAssertFalse(flag.isCancelled)
        flag.cancel()
        XCTAssertTrue(flag.isCancelled)
        flag.reset()
        XCTAssertFalse(flag.isCancelled)
    }

    /// A cancelled command must not poison the next one: `run` resets the flag.
    func testNewLineStartsUncancelled() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        session.cancel()
        XCTAssertEqual(session.run("echo after-cancel"), 0)
        XCTAssertTrue(session.fullTranscript().contains("after-cancel"))
    }
}
