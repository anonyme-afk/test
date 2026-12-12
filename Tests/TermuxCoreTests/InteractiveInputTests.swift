import XCTest
@testable import TermuxCore

/// The stdin a running command can read from while the user types.
final class InteractiveInputTests: XCTestCase {

    func testTypedLinesAreReadInOrder() {
        let input = InteractiveInput()
        input.send("first\nsecond\n")
        XCTAssertEqual(input.readLine(), "first\n")
        XCTAssertEqual(input.readLine(), "second\n")
    }

    func testAPartialLineIsNotDeliveredUntilItsNewline() {
        let input = InteractiveInput()
        input.send("abc")
        XCTAssertEqual(input.typedSoFar, "abc")
        input.send("def\n")
        XCTAssertEqual(input.typedSoFar, "")
        XCTAssertEqual(input.readLine(), "abcdef\n")
    }

    func testCloseEndsTheInput() {
        let input = InteractiveInput()
        input.send("last\n")
        input.close()
        XCTAssertEqual(input.readLine(), "last\n")
        // End of input: a program reading again gets nil, like a closed pipe.
        XCTAssertNil(input.readLine())
    }

    func testReadWaitsForALineTypedLater() {
        let input = InteractiveInput()
        let expectation = expectation(description: "read returns after the line arrives")
        Thread.detachNewThread {
            // Blocks until the main thread sends the line.
            XCTAssertEqual(input.readLine(), "late\n")
            expectation.fulfill()
        }
        // A short pause so the reader is really waiting before the line exists.
        Thread.sleep(forTimeInterval: 0.2)
        input.send("late\n")
        wait(for: [expectation], timeout: 5)
    }

    func testCancellationStopsAWaitingRead() {
        let input = InteractiveInput()
        let flag = CancellationFlag()
        let expectation = expectation(description: "read returns after cancel")
        Thread.detachNewThread {
            // Without the flag this would wait forever: nothing is ever typed.
            XCTAssertNil(input.readLine(cancellation: flag))
            expectation.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.1)
        flag.cancel()
        wait(for: [expectation], timeout: 5)
    }

    func testReadCommandSplitsLineIntoVariables() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        let input = InteractiveInput()
        session.interactiveInput = input
        input.send("alice 42 extra\n")
        session.run("read name age")
        XCTAssertEqual(session.environment["name"], "alice")
        // The last variable gets the rest of the line, as POSIX says.
        XCTAssertEqual(session.environment["age"], "42 extra")
    }

    func testReadDefaultVariableIsReply() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        let input = InteractiveInput()
        session.interactiveInput = input
        input.send("hello world\n")
        session.run("read")
        XCTAssertEqual(session.environment["REPLY"], "hello world")
    }

    func testWhileReadConsumesEveryLine() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        let input = InteractiveInput()
        session.interactiveInput = input
        input.send("a\nb\n")
        input.close()
        session.run("while read l; do echo recu-$l; done")
        let transcript = session.fullTranscript()
        XCTAssertTrue(transcript.contains("recu-a"), transcript)
        XCTAssertTrue(transcript.contains("recu-b"), transcript)
    }
}
