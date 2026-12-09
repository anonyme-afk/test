import Foundation

/// A colour a cell can carry.
///
/// `default` means "whatever the theme decides", which is what an app should
/// use for text that never asked for a colour.
public enum TerminalColor: Equatable, Sendable {
    case `default`
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

/// Visual attributes of a cell, set by SGR sequences.
public struct TerminalAttributes: Equatable, Sendable {
    public var foreground: TerminalColor
    public var background: TerminalColor
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    public var inverse: Bool

    public init(
        foreground: TerminalColor = .default,
        background: TerminalColor = .default,
        bold: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        inverse: Bool = false
    ) {
        self.foreground = foreground
        self.background = background
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.inverse = inverse
    }

    /// True when this is plain, uncoloured, unadorned text. Used to trim
    /// trailing blanks before rendering.
    public var isPlain: Bool {
        foreground == .default && background == .default
            && !bold && !italic && !underline && !inverse
    }
}

public struct TerminalCell: Equatable, Sendable {
    public var character: Character
    public var attributes: TerminalAttributes

    public init(character: Character = " ", attributes: TerminalAttributes = TerminalAttributes()) {
        self.character = character
        self.attributes = attributes
    }

    public var isBlank: Bool {
        character == " " && attributes.isPlain
    }
}

/// A span of text with one attribute set. The UI turns runs into styled text;
/// the core never imports SwiftUI or UIKit.
public struct TerminalRun: Equatable, Sendable {
    public var text: String
    public var attributes: TerminalAttributes

    public init(text: String, attributes: TerminalAttributes) {
        self.text = text
        self.attributes = attributes
    }
}

/// A VT100/xterm-compatible screen.
///
/// This is the piece that separates a terminal from a scrolling log: it keeps
/// a fixed grid, a cursor, scroll regions and the alternate screen, and it
/// understands the escape sequences real programs emit. Programs that only
/// print lines keep working unchanged, because plain text is the simplest
/// possible input to this state machine.
///
/// Supported: `\r \n \b \t` and BEL; `ESC [ ... m` (SGR, including 256-colour
/// and true colour), cursor motion `A B C D E F G d H f`, erase `J K X`,
/// insert/delete lines and chars `L M P @`, scroll `S T`, scroll regions `r`,
/// save/restore cursor `s u` and `ESC 7 8`, and the alternate screen
/// (`?1049h/l`, `?47h/l`). Device status reports (`CSI 5n`, `CSI 6n`) are
/// answered through `responseHandler` so TUIs that ask for the cursor position
/// do not hang.
///
/// Deliberately not supported, and documented rather than faked: double-width
/// East Asian glyphs occupy one cell, combining marks are not merged, mouse
/// reporting, bracketed paste, and sixel/kitty graphics.
public final class TerminalScreen {

    // MARK: Geometry

    public private(set) var rows: Int
    public private(set) var columns: Int
    public private(set) var cursorRow: Int = 0
    public private(set) var cursorColumn: Int = 0
    public var cursorVisible: Bool = true

    /// Translates a bare line feed into a carriage return plus line feed.
    ///
    /// A real terminal relies on the tty's ONLCR flag for this. The integrated
    /// shell has no tty, so the translation happens here instead; without it,
    /// plain `\n` output would staircase down the screen.
    public var convertLineFeedToCarriageReturn: Bool = true

    /// Receives bytes the screen wants to send back to the program (cursor
    /// position reports, device status replies).
    public var responseHandler: ((String) -> Void)?

    // MARK: State

    public private(set) var scrollback: [[TerminalCell]] = []
    public let scrollbackLimit: Int

    private var grid: [TerminalCell]
    private var savedGrid: [TerminalCell]?
    private var savedCursor: (row: Int, column: Int)?
    private var pendingWrap = false
    private var scrollTop = 0
    private var scrollBottom: Int
    private var attributes = TerminalAttributes()

    private enum ParserState {
        case ground
        case escape
        case csi
        case osc
        case ignoreOne
    }

    private var state: ParserState = .ground
    private var sequenceBuffer = ""

    // MARK: Init

    public init(rows: Int = 24, columns: Int = 80, scrollbackLimit: Int = 500) {
        let rowCount = max(1, rows)
        let columnCount = max(1, columns)
        self.rows = rowCount
        self.columns = columnCount
        self.scrollbackLimit = max(0, scrollbackLimit)
        self.scrollBottom = rowCount - 1
        self.grid = Array(repeating: TerminalCell(), count: rowCount * columnCount)
    }

    // MARK: Feeding

    /// Processes program output.
    public func feed(_ text: String) {
        for character in text {
            switch state {
            case .ground:
                handleGround(character)
            case .escape:
                handleEscape(character)
            case .csi:
                handleCSI(character)
            case .osc:
                handleOSC(character)
            case .ignoreOne:
                state = .ground
            }
        }
    }

    private func handleGround(_ character: Character) {
        guard let scalar = character.unicodeScalars.first else { return }

        if scalar == "\u{1B}" {
            state = .escape
            sequenceBuffer = ""
            return
        }

        if scalar.value < 0x20 || scalar.value == 0x7F {
            handleControl(character)
            return
        }

        put(character)
    }

    private func handleControl(_ character: Character) {
        switch character {
        case "\r":
            cursorColumn = 0
            pendingWrap = false
        case "\n":
            if convertLineFeedToCarriageReturn {
                cursorColumn = 0
                pendingWrap = false
            }
            lineFeed()
        case "\u{08}":
            if pendingWrap {
                pendingWrap = false
            } else {
                cursorColumn = max(0, cursorColumn - 1)
            }
        case "\t":
            let next = ((cursorColumn / 8) + 1) * 8
            cursorColumn = min(columns - 1, next)
            pendingWrap = false
        case "\u{07}":
            responseHandler?("\u{07}")
        default:
            break
        }
    }

    private func handleEscape(_ character: Character) {
        switch character {
        case "[":
            sequenceBuffer = ""
            state = .csi
            return
        case "]":
            sequenceBuffer = ""
            state = .osc
            return
        case "7":
            saveCursor()
            state = .ground
        case "8":
            restoreCursor()
            state = .ground
        case "D":
            lineFeed()
            state = .ground
        case "M":
            reverseIndex()
            state = .ground
        case "E":
            cursorColumn = 0
            lineFeed()
            state = .ground
        case "c":
            reset()
            state = .ground
        case "(", ")", "*", "+":
            state = .ignoreOne
        default:
            state = .ground
        }
    }

    private func handleCSI(_ character: Character) {
        guard let scalar = character.unicodeScalars.first else { return }

        // Final bytes live in 0x40...0x7E. Everything before them is a
        // parameter or an intermediate byte.
        if scalar.value >= 0x40 && scalar.value <= 0x7E {
            dispatchCSI(final: character, buffer: sequenceBuffer)
            sequenceBuffer = ""
            state = .ground
            return
        }

        sequenceBuffer.append(character)
    }

    private func handleOSC(_ character: Character) {
        if character == "\u{07}" {
            state = .ground
            sequenceBuffer = ""
            return
        }
        if character == "\u{1B}" {
            // A string terminator is ESC \ ; treat the ESC as the end.
            state = .ground
            sequenceBuffer = ""
            return
        }
        sequenceBuffer.append(character)
    }

    // MARK: CSI dispatch

    private func dispatchCSI(final: Character, buffer: String) {
        var body = buffer
        var privateMarker: Character?

        if let first = body.first, "?><=".contains(first) {
            privateMarker = first
            body.removeFirst()
        }

        let raw = body.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        let numbers = raw.map { Int($0) }

        /// A parameter where an omitted or zero value means "one".
        func number(_ index: Int, default fallback: Int = 1) -> Int {
            guard index < numbers.count, let value = numbers[index], value != 0 else { return fallback }
            return value
        }

        /// A parameter where zero is meaningful (erase modes, SGR codes).
        func mode(_ index: Int, default fallback: Int = 0) -> Int {
            guard index < numbers.count, let value = numbers[index] else { return fallback }
            return value
        }

        switch final {
        case "A": moveUp(number(0))
        case "B": moveDown(number(0))
        case "C": moveRight(number(0))
        case "D": moveLeft(number(0))
        case "E":
            cursorColumn = 0
            moveDown(number(0))
        case "F":
            cursorColumn = 0
            moveUp(number(0))
        case "G":
            cursorColumn = clamp(number(0) - 1, 0, columns - 1)
            pendingWrap = false
        case "d":
            cursorRow = clamp(number(0) - 1, 0, rows - 1)
            pendingWrap = false
        case "H", "f":
            cursorRow = clamp(number(0) - 1, 0, rows - 1)
            cursorColumn = clamp(number(1) - 1, 0, columns - 1)
            pendingWrap = false
        case "J":
            eraseDisplay(mode(0))
        case "K":
            eraseLine(mode(0))
        case "X":
            eraseCharacters(number(0))
        case "m":
            applySGR(raw)
        case "h":
            setMode(numbers, privateMarker: privateMarker, enabled: true)
        case "l":
            setMode(numbers, privateMarker: privateMarker, enabled: false)
        case "n":
            deviceStatusReport(mode(0))
        case "r":
            let top = clamp(number(0) - 1, 0, rows - 1)
            let bottom = clamp(number(1, default: rows) - 1, 0, rows - 1)
            if bottom > top {
                scrollTop = top
                scrollBottom = bottom
                cursorRow = 0
                cursorColumn = 0
                pendingWrap = false
            }
        case "s":
            saveCursor()
        case "u":
            restoreCursor()
        case "L":
            insertLines(number(0))
        case "M":
            deleteLines(number(0))
        case "P":
            deleteCharacters(number(0))
        case "@":
            insertCharacters(number(0))
        case "S":
            scrollUp(number(0))
        case "T":
            scrollDown(number(0))
        default:
            break
        }
    }

    // MARK: Cursor

    private func clamp(_ value: Int, _ lower: Int, _ upper: Int) -> Int {
        min(max(value, lower), upper)
    }

    private func moveUp(_ count: Int) {
        cursorRow = clamp(cursorRow - count, scrollTop, scrollBottom)
        pendingWrap = false
    }

    private func moveDown(_ count: Int) {
        cursorRow = clamp(cursorRow + count, scrollTop, scrollBottom)
        pendingWrap = false
    }

    private func moveRight(_ count: Int) {
        cursorColumn = clamp(cursorColumn + count, 0, columns - 1)
        pendingWrap = false
    }

    private func moveLeft(_ count: Int) {
        cursorColumn = clamp(cursorColumn - count, 0, columns - 1)
        pendingWrap = false
    }

    private func saveCursor() {
        savedCursor = (cursorRow, cursorColumn)
    }

    private func restoreCursor() {
        guard let saved = savedCursor else { return }
        cursorRow = clamp(saved.row, 0, rows - 1)
        cursorColumn = clamp(saved.column, 0, columns - 1)
        pendingWrap = false
    }

    // MARK: Writing

    private func put(_ character: Character) {
        if pendingWrap {
            cursorColumn = 0
            pendingWrap = false
            lineFeed()
        }

        let index = cursorRow * columns + cursorColumn
        guard index >= 0 && index < grid.count else { return }
        grid[index] = TerminalCell(character: character, attributes: attributes)

        if cursorColumn == columns - 1 {
            pendingWrap = true
        } else {
            cursorColumn += 1
        }
    }

    private func lineFeed() {
        pendingWrap = false
        if cursorRow == scrollBottom {
            scrollUp(1)
        } else {
            cursorRow = clamp(cursorRow + 1, 0, rows - 1)
        }
    }

    private func reverseIndex() {
        pendingWrap = false
        if cursorRow == scrollTop {
            scrollDown(1)
        } else {
            cursorRow = clamp(cursorRow - 1, 0, rows - 1)
        }
    }

    // MARK: Scrolling

    private func scrollUp(_ count: Int) {
        for _ in 0..<count {
            if scrollTop == 0 {
                scrollback.append(Array(grid[0..<columns]))
                if scrollback.count > scrollbackLimit {
                    scrollback.removeFirst(scrollback.count - scrollbackLimit)
                }
            }
            if scrollTop < scrollBottom {
                for row in scrollTop..<scrollBottom {
                    let source = (row + 1) * columns
                    let destination = row * columns
                    grid.replaceSubrange(
                        destination..<(destination + columns),
                        with: grid[source..<(source + columns)]
                    )
                }
            }
            blankRow(scrollBottom)
        }
    }

    private func scrollDown(_ count: Int) {
        for _ in 0..<count {
            if scrollBottom > scrollTop {
                var row = scrollBottom
                while row > scrollTop {
                    let source = (row - 1) * columns
                    let destination = row * columns
                    grid.replaceSubrange(
                        destination..<(destination + columns),
                        with: grid[source..<(source + columns)]
                    )
                    row -= 1
                }
            }
            blankRow(scrollTop)
        }
    }

    private func blankRow(_ row: Int) {
        guard row >= 0 && row < rows else { return }
        let start = row * columns
        for index in start..<(start + columns) {
            grid[index] = TerminalCell()
        }
    }

    // MARK: Erasing

    private func eraseDisplay(_ mode: Int) {
        switch mode {
        case 0:
            eraseLine(0)
            for row in (cursorRow + 1)..<rows {
                blankRow(row)
            }
        case 1:
            eraseLine(1)
            for row in 0..<cursorRow {
                blankRow(row)
            }
        default:
            for row in 0..<rows {
                blankRow(row)
            }
            pendingWrap = false
        }
    }

    private func eraseLine(_ mode: Int) {
        let start = cursorRow * columns
        switch mode {
        case 0:
            for column in cursorColumn..<columns {
                grid[start + column] = TerminalCell()
            }
        case 1:
            for column in 0...min(cursorColumn, columns - 1) {
                grid[start + column] = TerminalCell()
            }
        default:
            for column in 0..<columns {
                grid[start + column] = TerminalCell()
            }
        }
        pendingWrap = false
    }

    private func eraseCharacters(_ count: Int) {
        let start = cursorRow * columns
        let end = min(columns, cursorColumn + count)
        guard cursorColumn < end else { return }
        for column in cursorColumn..<end {
            grid[start + column] = TerminalCell()
        }
    }

    // MARK: Insert and delete

    private func insertLines(_ count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let limit = min(count, scrollBottom - cursorRow + 1)
        guard limit > 0 else { return }
        var row = scrollBottom
        while row >= cursorRow + limit {
            let source = (row - limit) * columns
            let destination = row * columns
            grid.replaceSubrange(
                destination..<(destination + columns),
                with: grid[source..<(source + columns)]
            )
            row -= 1
        }
        for offset in 0..<limit {
            blankRow(cursorRow + offset)
        }
        cursorColumn = 0
    }

    private func deleteLines(_ count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let limit = min(count, scrollBottom - cursorRow + 1)
        guard limit > 0 else { return }
        var row = cursorRow
        while row <= scrollBottom - limit {
            let source = (row + limit) * columns
            let destination = row * columns
            grid.replaceSubrange(
                destination..<(destination + columns),
                with: grid[source..<(source + columns)]
            )
            row += 1
        }
        for offset in 0..<limit {
            blankRow(scrollBottom - offset)
        }
        cursorColumn = 0
    }

    private func insertCharacters(_ count: Int) {
        let start = cursorRow * columns
        let from = cursorColumn
        let to = min(columns, cursorColumn + count)
        guard from < to else { return }
        var column = columns - 1
        while column >= to {
            grid[start + column] = grid[start + column - (to - from)]
            column -= 1
        }
        for column in from..<to {
            grid[start + column] = TerminalCell()
        }
    }

    private func deleteCharacters(_ count: Int) {
        let start = cursorRow * columns
        let from = cursorColumn
        let to = min(columns, cursorColumn + count)
        guard from < to else { return }
        var column = from
        while column < columns - (to - from) {
            grid[start + column] = grid[start + column + (to - from)]
            column += 1
        }
        for column in (columns - (to - from))..<columns {
            grid[start + column] = TerminalCell()
        }
    }

    // MARK: Modes

    private func setMode(_ numbers: [Int?], privateMarker: Character?, enabled: Bool) {
        guard privateMarker == "?" else { return }
        for number in numbers.compactMap({ $0 }) {
            switch number {
            case 25:
                cursorVisible = enabled
            case 1049, 47, 1047:
                if enabled {
                    if savedGrid == nil {
                        savedGrid = grid
                        savedCursor = (cursorRow, cursorColumn)
                        grid = Array(repeating: TerminalCell(), count: rows * columns)
                        cursorRow = 0
                        cursorColumn = 0
                        pendingWrap = false
                    }
                } else if let previous = savedGrid {
                    grid = previous
                    savedGrid = nil
                    restoreCursor()
                }
            default:
                break
            }
        }
    }

    private func deviceStatusReport(_ mode: Int) {
        switch mode {
        case 5:
            responseHandler?("\u{1B}[0n")
        case 6:
            responseHandler?("\u{1B}[\(cursorRow + 1);\(cursorColumn + 1)R")
        default:
            break
        }
    }

    // MARK: SGR

    private func applySGR(_ raw: [String]) {
        if raw.isEmpty || raw == [""] {
            attributes = TerminalAttributes()
            return
        }

        var index = 0
        while index < raw.count {
            let value = Int(raw[index]) ?? 0
            switch value {
            case 0: attributes = TerminalAttributes()
            case 1: attributes.bold = true
            case 3: attributes.italic = true
            case 4: attributes.underline = true
            case 7: attributes.inverse = true
            case 22: attributes.bold = false
            case 23: attributes.italic = false
            case 24: attributes.underline = false
            case 27: attributes.inverse = false
            case 30...37: attributes.foreground = .indexed(UInt8(value - 30))
            case 39: attributes.foreground = .default
            case 40...47: attributes.background = .indexed(UInt8(value - 40))
            case 49: attributes.background = .default
            case 90...97: attributes.foreground = .indexed(UInt8(value - 90 + 8))
            case 100...107: attributes.background = .indexed(UInt8(value - 100 + 8))
            case 38, 48:
                let isForeground = value == 38
                if index + 1 < raw.count, let mode = Int(raw[index + 1]) {
                    if mode == 5, index + 2 < raw.count, let level = Int(raw[index + 2]) {
                        let colour = TerminalColor.indexed(UInt8(clamping: level))
                        if isForeground { attributes.foreground = colour } else { attributes.background = colour }
                        index += 2
                    } else if mode == 2, index + 4 < raw.count,
                              let red = Int(raw[index + 2]),
                              let green = Int(raw[index + 3]),
                              let blue = Int(raw[index + 4]) {
                        let colour = TerminalColor.rgb(
                            UInt8(clamping: red),
                            UInt8(clamping: green),
                            UInt8(clamping: blue)
                        )
                        if isForeground { attributes.foreground = colour } else { attributes.background = colour }
                        index += 4
                    }
                }
            default:
                break
            }
            index += 1
        }
    }

    // MARK: Resize and reset

    /// Resizes the screen, keeping the top-left content and clamping the
    /// cursor. Scrollback is preserved.
    public func resize(rows newRows: Int, columns newColumns: Int) {
        let targetRows = max(1, newRows)
        let targetColumns = max(1, newColumns)
        guard targetRows != rows || targetColumns != columns else { return }

        var newGrid = Array(repeating: TerminalCell(), count: targetRows * targetColumns)
        let copyRows = min(rows, targetRows)
        let copyColumns = min(columns, targetColumns)
        for row in 0..<copyRows {
            for column in 0..<copyColumns {
                newGrid[row * targetColumns + column] = grid[row * columns + column]
            }
        }

        grid = newGrid
        rows = targetRows
        columns = targetColumns
        scrollTop = 0
        scrollBottom = targetRows - 1
        cursorRow = clamp(cursorRow, 0, targetRows - 1)
        cursorColumn = clamp(cursorColumn, 0, targetColumns - 1)
        pendingWrap = false
        savedGrid = nil
    }

    /// Full reset, as `ESC c` does.
    public func reset() {
        grid = Array(repeating: TerminalCell(), count: rows * columns)
        scrollback.removeAll()
        savedGrid = nil
        savedCursor = nil
        attributes = TerminalAttributes()
        cursorRow = 0
        cursorColumn = 0
        pendingWrap = false
        scrollTop = 0
        scrollBottom = rows - 1
        cursorVisible = true
        state = .ground
        sequenceBuffer = ""
    }

    /// Clears the grid and the scrollback but keeps the geometry.
    public func clear() {
        grid = Array(repeating: TerminalCell(), count: rows * columns)
        scrollback.removeAll()
        cursorRow = 0
        cursorColumn = 0
        pendingWrap = false
    }

    // MARK: Reading back

    public func cell(row: Int, column: Int) -> TerminalCell? {
        guard row >= 0, row < rows, column >= 0, column < columns else { return nil }
        return grid[row * columns + column]
    }

    /// The visible screen and the scrollback above it, as attribute runs.
    /// Trailing blank cells are trimmed so the UI does not draw empty columns.
    public func allRuns() -> [[TerminalRun]] {
        var lines: [[TerminalRun]] = []
        for historic in scrollback {
            lines.append(Self.runs(from: historic))
        }
        for row in 0..<rows {
            lines.append(Self.runs(from: Array(grid[(row * columns)..<((row + 1) * columns)])))
        }
        return lines
    }

    /// Just the visible screen.
    public func visibleRuns() -> [[TerminalRun]] {
        (0..<rows).map { row in
            Self.runs(from: Array(grid[(row * columns)..<((row + 1) * columns)]))
        }
    }

    /// The visible screen with escape sequences removed, one string per row.
    public func plainLines() -> [String] {
        (0..<rows).map { row in
            String(grid[(row * columns)..<((row + 1) * columns)].map(\.character))
        }.map { line in
            var trimmed = line
            while trimmed.hasSuffix(" ") { trimmed.removeLast() }
            return trimmed
        }
    }

    /// Every cell of the visible screen, for tests that assert structure.
    public func snapshotLines() -> [String] {
        plainLines()
    }

    private static func runs(from cells: [TerminalCell]) -> [TerminalRun] {
        var trimmed = cells
        while let last = trimmed.last, last.isBlank {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return [] }

        var runs: [TerminalRun] = []
        var current = String()
        var currentAttributes = trimmed[0].attributes

        for cell in trimmed {
            if cell.attributes == currentAttributes {
                current.append(cell.character)
            } else {
                if !current.isEmpty {
                    runs.append(TerminalRun(text: current, attributes: currentAttributes))
                }
                current = String(cell.character)
                currentAttributes = cell.attributes
            }
        }
        if !current.isEmpty {
            runs.append(TerminalRun(text: current, attributes: currentAttributes))
        }
        return runs
    }
}
