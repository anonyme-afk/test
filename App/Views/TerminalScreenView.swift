import SwiftUI
import UIKit
import TermuxCore

/// Draws the terminal grid.
///
/// Each row is a concatenation of styled `Text` runs: cheap, selectable and
/// pixel-correct on every iOS version. Fixed-width alignment comes from the
/// monospaced font plus a measured cell width, not from layout guesses.
///
/// Three details make it behave like a terminal rather than a log:
///
/// * the cursor is an **overlay rectangle**, not a character injected into the
///   row (injecting a glyph changed the row's text, so copy/paste produced a
///   stray `▏`, and it reflowed every row on each keystroke);
/// * rows are keyed by their **absolute line number**, so a new scrollback line
///   does not renumber every row and force a full rebuild;
/// * the grid is **sized to the view**, so a line never runs off the right edge
///   of a phone screen.
struct TerminalScreenView: View {
    @ObservedObject var controller: TerminalController
    let fontSize: Double
    let theme: AppTheme

    private let horizontalPadding: CGFloat = 10
    private let verticalPadding: CGFloat = 8

    /// The exact font both the text and the cursor measurement use, so a
    /// measuring call cannot disagree with what SwiftUI draws.
    private var uiFont: UIFont {
        UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
    }

    /// Advance width of one character in that font.
    private var cellWidth: CGFloat {
        max(1, ("0" as NSString).size(withAttributes: [.font: uiFont]).width)
    }

    private var lineHeight: CGFloat { ceil(uiFont.lineHeight) }

    /// One drawn line, identified by its absolute line number.
    private struct RowItem: Identifiable {
        let id: Int
        let runs: [TerminalRun]
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    // One snapshot per frame: rows, first line number and
                    // cursor come from the same read, so they cannot disagree
                    // and the scrollback is not rebuilt three times.
                    let snapshot = controller.renderSnapshot()
                    let items = snapshot.rows.enumerated().map {
                        RowItem(id: snapshot.firstRow + $0.offset, runs: $0.element)
                    }

                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            row(item.runs)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("terminal-bottom")
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                    .overlay(alignment: .topLeading) {
                        cursorOverlay(snapshot)
                    }
                    .textSelection(.enabled)
                }
                .background(theme.background)
                .onAppear { fit(geometry.size) }
                .onChange(of: geometry.size) { _, size in fit(size) }
                .onChange(of: controller.revision) { _, _ in
                    proxy.scrollTo("terminal-bottom", anchor: .bottom)
                }
            }
        }
    }

    /// Fits the grid to the space actually available.
    ///
    /// Without this the screen keeps whatever geometry it was created with
    /// (200 columns), which overflows a phone and ignores rotation. The
    /// controller drops the call when nothing changes, so this cannot loop.
    private func fit(_ size: CGSize) {
        let usableWidth = size.width - horizontalPadding * 2
        let usableHeight = size.height - verticalPadding * 2
        guard usableWidth > 0, usableHeight > 0 else { return }
        controller.resize(
            rows: Int(usableHeight / lineHeight),
            columns: Int(usableWidth / cellWidth)
        )
    }

    // MARK: - Cursor

    @ViewBuilder
    private func cursorOverlay(_ snapshot: TerminalController.RenderSnapshot) -> some View {
        if let cursor = snapshot.cursor {
            let visibleRow = cursor.row - snapshot.firstRow
            if visibleRow >= 0 && visibleRow < snapshot.rows.count {
                Rectangle()
                    .fill(theme.accent)
                    .frame(width: max(1, cellWidth * 0.9), height: lineHeight)
                    .offset(
                        x: horizontalPadding + CGFloat(cursor.column) * cellWidth,
                        y: verticalPadding + CGFloat(visibleRow) * lineHeight
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Rows

    private func row(_ runs: [TerminalRun]) -> some View {
        HStack(spacing: 0) {
            if runs.isEmpty {
                SwiftUI.Text(" ")
            } else {
                runs.reduce(SwiftUI.Text("")) { partial, run in
                    partial + styled(run)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: lineHeight, alignment: .leading)
    }

    private func styled(_ run: TerminalRun) -> SwiftUI.Text {
        var text = SwiftUI.Text(run.text)
            .font(Font(uiFont))
            .foregroundStyle(theme.color(for: run.attributes.foreground))
        if run.attributes.bold {
            text = text.fontWeight(.bold)
        }
        if run.attributes.italic {
            text = text.italic()
        }
        if run.attributes.underline {
            text = text.underline()
        }
        return text
    }
}
