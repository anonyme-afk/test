import XCTest
@testable import TermuxCore

final class ShellParserTests: XCTestCase {

    private func parse(_ line: String) throws -> ShellScript {
        try ShellParser.parse(line: line, environment: [:], home: "/home/user", lastExitCode: 0)
    }

    func testSingleCommand() throws {
        let script = try parse("ls -l")
        XCTAssertEqual(script.stages.count, 1)
        XCTAssertEqual(script.stages[0].pipeline.commands.count, 1)
        XCTAssertEqual(script.stages[0].pipeline.commands[0].words, ["ls", "-l"])
    }

    func testPipeline() throws {
        let script = try parse("cat f | grep x | wc -l")
        XCTAssertEqual(script.stages.count, 1)
        XCTAssertEqual(script.stages[0].pipeline.commands.count, 3)
    }

    func testAndOrConnectors() throws {
        let script = try parse("a && b || c")
        XCTAssertEqual(script.stages.map(\.connector), [.always, .onSuccess, .onFailure])
    }

    func testSemicolonSeparatesStages() throws {
        let script = try parse("a; b")
        XCTAssertEqual(script.stages.count, 2)
        XCTAssertEqual(script.stages.map(\.connector), [.always, .always])
    }

    func testRedirection() throws {
        let script = try parse("echo hi > out.txt")
        let command = script.stages[0].pipeline.commands[0]
        XCTAssertEqual(command.outputRedirect, "out.txt")
        XCTAssertFalse(command.appendOutput)

        let appended = try parse("echo hi >> out.txt").stages[0].pipeline.commands[0]
        XCTAssertTrue(appended.appendOutput)
    }

    func testBackground() throws {
        let script = try parse("sleep 1 &")
        XCTAssertTrue(script.stages[0].pipeline.background)
    }

    func testEmptyLineIsEmptyScript() throws {
        XCTAssertTrue(try parse("   ").isEmpty)
    }

    func testTrailingConnectorThrows() {
        XCTAssertThrowsError(try parse("ls &&"))
    }

    func testEmptyRedirectTargetThrows() {
        XCTAssertThrowsError(try parse("echo hi >"))
    }
}
