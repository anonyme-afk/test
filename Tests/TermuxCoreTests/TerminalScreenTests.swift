import XCTest
@testable import TermuxCore

final class TerminalScreenTests: XCTestCase {

    func testPlainTextLandsOnTheGrid() {
        let screen = TerminalScreen(rows: 5, columns: 20)
        screen.feed("hello")
        XCTAssertEqual(screen.plainLines()[0], "hello")
        XCTAssertEqual(screen.cursorColumn, 5)
    }

    func testNewlineMovesToNextRowAndResetsColumn() {
        let screen = TerminalScreen(rows: 5, columns: 20)
        screen.feed("ab\ncd")
        XCTAssertEqual(screen.plainLines()[0], "ab")
        XCTAssertEqual(screen.plainLines()[1], "cd")
        XCTAssertEqual(screen.cursorRow, 1)
        XCTAssertEqual(screen.cursorColumn, 2)
    }

    func testCarriageReturnOverwritesTheLine() {
        let screen = TerminalScreen(rows: 3, columns: 10)
        screen.feed("abc\rX")
        XCTAssertEqual(screen.plainLines()[0], "Xbc")
    }

    func testBackspaceMovesLeft() {
        let screen = TerminalScreen(rows: 3, columns: 10)
        screen.feed("abc\u{08}X")
        XCTAssertEqual(screen.plainLines()[0], "abX")
    }

    func testClearScreen() {
        let screen = TerminalScreen(rows: 3, columns: 10)
        screen.feed("first\nsecond")
        screen.feed("\u{1B}[2J\u{1B}[H")
        XCTAssertEqual(screen.plainLines(), ["", "", ""])
    }

    func testCursorPositionReport() {
        let screen = TerminalScreen(rows: 5, columns: 20)
        var reply: String?
        screen.responseHandler = { reply = $0 }
        screen.feed("ab\u{1B}[6n")
        XCTAssertEqual(reply, "\u{1B}[1;3R")
    }

    func testDeviceStatusReport() {
        let screen = TerminalScreen(rows: 5, columns: 20)
        var reply: String?
        screen.responseHandler = { reply = $0 }
        screen.feed("\u{1B}[5n")
        XCTAssertEqual(reply, "\u{1B}[0n")
    }

    func testAbsoluteCursorPosition() {
        let screen = TerminalScreen(rows: 6, columns: 10)
        screen.feed("\u{1B}[3;5HX")
        XCTAssertEqual(screen.cursorRow, 2)
        XCTAssertEqual(screen.cursorColumn, 5)
        XCTAssertEqual(screen.cell(row: 2, column: 4)?.character, "X")
    }

    func testEraseToEndOfLine() {
        let screen = TerminalScreen(rows: 3, columns: 10)
        screen.feed("abcdef\u{1B}[3D\u{1B}[K")
        XCTAssertEqual(screen.plainLines()[0], "abc")
    }

    func testSGRSetsColourOnFollowingCellsOnly() {
        let screen = TerminalScreen(rows: 3, columns: 20)
        screen.feed("\u{1B}[31mred\u{1B}[0m plain")
        let red = screen.cell(row: 0, column: 0)
        XCTAssertEqual(red?.attributes.foreground, .indexed(1))
        let plain = screen.cell(row: 0, column: 4)
        XCTAssertEqual(plain?.attributes.foreground, .default)
    }

    func testSGR256AndTrueColour() {
        let screen = TerminalScreen(rows: 3, columns: 20)
        screen.feed("\u{1B}[38;5;196mX\u{1B}[0m")
        XCTAssertEqual(screen.cell(row: 0, column: 0)?.attributes.foreground, .indexed(196))
        screen.feed("\u{1B}[38;2;10;20;30mY\u{1B}[0m")
        XCTAssertEqual(screen.cell(row: 0, column: 1)?.attributes.foreground, .rgb(10, 20, 30))
    }

    func testBoldAndReset() {
        let screen = TerminalScreen(rows: 3, columns: 20)
        screen.feed("\u{1B}[1mX\u{1B}[22mY")
        XCTAssertEqual(screen.cell(row: 0, column: 0)?.attributes.bold, true)
        XCTAssertEqual(screen.cell(row: 0, column: 1)?.attributes.bold, false)
    }

    func testScrollPushesTopRowIntoScrollback() {
        let screen = TerminalScreen(rows: 3, columns: 10, scrollbackLimit: 10)
        screen.feed("one\ntwo\nthree\nfour")
        XCTAssertEqual(screen.scrollback.count, 1)
        XCTAssertEqual(String(screen.scrollback[0].map(\.character)).trimmingCharacters(in: .whitespaces), "one")
    }

    func testScrollbackIsBounded() {
        let screen = TerminalScreen(rows: 2, columns: 10, scrollbackLimit: 3)
        for index in 0..<20 {
            screen.feed("line\(index)\n")
        }
        XCTAssertLessThanOrEqual(screen.scrollback.count, 3)
    }

    func testAlternateScreenRestoresPrimary() {
        let screen = TerminalScreen(rows: 3, columns: 20)
        screen.feed("primary")
        screen.feed("\u{1B}[?1049h")
        screen.feed("alternate")
        XCTAssertEqual(screen.plainLines()[0], "alternate")
        screen.feed("\u{1B}[?1049l")
        XCTAssertEqual(screen.plainLines()[0], "primary")
    }

    func testInsertLines() {
        let screen = TerminalScreen(rows: 4, columns: 10)
        screen.feed("a\nb\nc")
        screen.feed("\u{1B}[1;1H")
        screen.feed("\u{1B}[L")
        XCTAssertEqual(screen.plainLines()[0], "")
        XCTAssertEqual(screen.plainLines()[1], "a")
    }

    func testResizeKeepsContentAndClampsCursor() {
        let screen = TerminalScreen(rows: 4, columns: 20)
        screen.feed("hello\nworld")
        screen.resize(rows: 2, columns: 5)
        XCTAssertEqual(screen.rows, 2)
        XCTAssertEqual(screen.columns, 5)
        XCTAssertLessThan(screen.cursorRow, 2)
        XCTAssertEqual(screen.plainLines()[0], "hello")
    }

    func testRunsMergeEqualAttributes() {
        let screen = TerminalScreen(rows: 2, columns: 20)
        screen.feed("abc")
        let runs = screen.visibleRuns()[0]
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].text, "abc")
    }

    func testRunsSplitOnColourChange() {
        let screen = TerminalScreen(rows: 2, columns: 20)
        screen.feed("a\u{1B}[31mb")
        let runs = screen.visibleRuns()[0]
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs[0].text, "a")
        XCTAssertEqual(runs[1].text, "b")
    }

    func testSequenceSplitAcrossFeedsIsHandled() {
        let screen = TerminalScreen(rows: 3, columns: 10)
        screen.feed("\u{1B}[3")
        screen.feed("1mX")
        XCTAssertEqual(screen.cell(row: 0, column: 0)?.attributes.foreground, .indexed(1))
    }

    func testCursorInvisibleFlag() {
        let screen = TerminalScreen(rows: 3, columns: 10)
        screen.feed("\u{1B}[?25l")
        XCTAssertFalse(screen.cursorVisible)
        screen.feed("\u{1B}[?25h")
        XCTAssertTrue(screen.cursorVisible)
    }

    func testLongLineWrapsToNextRow() {
        let screen = TerminalScreen(rows: 4, columns: 5)
        screen.feed("abcdefg")
        XCTAssertEqual(screen.plainLines()[0], "abcde")
        XCTAssertEqual(screen.plainLines()[1], "fg")
    }
}

final class CompletionTests: XCTestCase {

    func testCompletesCommandNames() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        let matches = session.completions(for: "ec")
        XCTAssertTrue(matches.contains("echo"))
        XCTAssertFalse(matches.contains("ls"))
    }

    func testCompletesFileNames() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        _ = session.run("touch alpha.txt beta.txt")
        let matches = session.completions(for: "cat al")
        XCTAssertEqual(matches, ["alpha.txt"])
    }

    func testCompletesDirectoriesWithTrailingSlash() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        _ = session.run("mkdir docs")
        let matches = session.completions(for: "cd d")
        XCTAssertEqual(matches, ["docs/"])
    }

    func testNoFragmentReturnsNothingForCommands() {
        let session = ShellSession(filesystem: InMemoryFileSystem())
        XCTAssertTrue(session.completions(for: "").isEmpty)
    }
}
