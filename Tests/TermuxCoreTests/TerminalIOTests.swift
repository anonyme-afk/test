import XCTest
@testable import TermuxCore

/// The seam that makes the three execution engines interchangeable.
final class TerminalIOTests: XCTestCase {

    func testKindReportsWhatIsOnTheOtherSide() {
        XCTAssertEqual(ClosureTerminal(kind: .localShell).kind, .localShell)
        XCTAssertEqual(ClosureTerminal(kind: .sshPTY).kind, .sshPTY)
        XCTAssertEqual(ClosureTerminal(kind: .wasm).kind, .wasm)
    }

    func testOnlyTheIntegratedShellLacksLineDiscipline() {
        // With a PTY (SSH) or a WASI program the other side echoes and edits,
        // so the terminal must not do it a second time.
        XCTAssertFalse(TerminalIOKind.localShell.ownsLineDiscipline)
        XCTAssertTrue(TerminalIOKind.sshPTY.ownsLineDiscipline)
        XCTAssertTrue(TerminalIOKind.wasm.ownsLineDiscipline)
    }

    func testBytesWrittenReachTheProgramInOrder() {
        var received: [UInt8] = []
        let terminal = ClosureTerminal(kind: .sshPTY) { bytes in
            received.append(contentsOf: bytes)
        }
        terminal.write(ArraySlice(Array("ls\n".utf8)))
        terminal.write(ArraySlice([3]))
        XCTAssertEqual(String(decoding: received.dropLast(), as: UTF8.self), "ls\n")
        XCTAssertEqual(received.last, 3)
        XCTAssertEqual(terminal.written, received)
    }

    func testOutputReachesTheTerminal() {
        let terminal = ClosureTerminal(kind: .localShell)
        var output = ""
        terminal.onOutput = { bytes in
            output += String(decoding: bytes, as: UTF8.self)
        }
        terminal.emit("hello\n")
        XCTAssertEqual(output, "hello\n")
    }

    func testCloseIsIdempotentAndReportsOnce() {
        let terminal = ClosureTerminal(kind: .localShell)
        var closes = 0
        terminal.onClose = { _ in closes += 1 }
        terminal.close()
        terminal.close()
        XCTAssertEqual(closes, 1)
        XCTAssertFalse(terminal.isOpen)
    }

    func testWritingAfterCloseIsIgnored() {
        var received: [UInt8] = []
        let terminal = ClosureTerminal(kind: .wasm) { received += Array($0) }
        terminal.close()
        terminal.write(ArraySlice(Array("x".utf8)))
        XCTAssertTrue(received.isEmpty)
    }

    func testFinishReportsTheExitStatus() {
        let terminal = ClosureTerminal(kind: .wasm)
        var status: Int32?
        terminal.onClose = { status = $0 }
        terminal.finish(status: 42)
        XCTAssertEqual(status, 42)
        XCTAssertFalse(terminal.isOpen)
    }

    func testResizeIsRecorded() {
        let terminal = ClosureTerminal(kind: .sshPTY)
        terminal.resize(columns: 120, rows: 40)
        terminal.resize(columns: 80, rows: 24)
        XCTAssertEqual(terminal.resizes.count, 2)
        XCTAssertEqual(terminal.resizes.first?.columns, 120)
        XCTAssertEqual(terminal.resizes.last?.rows, 24)
    }
}
