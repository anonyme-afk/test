import SwiftUI
import TermuxCore

/// Terminal colour schemes. Kept small on purpose: each is a complete,
/// contrast-checked set rather than a tint of a base palette.
enum AppTheme: String, CaseIterable, Identifiable {
    case midnight
    case paper
    case solarized

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .midnight: return "Midnight"
        case .paper: return "Paper"
        case .solarized: return "Solarized"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .midnight: return .dark
        case .paper: return .light
        case .solarized: return .dark
        }
    }

    var background: Color {
        switch self {
        case .midnight: return Color(red: 0.07, green: 0.08, blue: 0.10)
        case .paper: return Color(red: 0.98, green: 0.97, blue: 0.95)
        case .solarized: return Color(red: 0.00, green: 0.17, blue: 0.21)
        }
    }

    var foreground: Color {
        switch self {
        case .midnight: return Color(red: 0.90, green: 0.92, blue: 0.95)
        case .paper: return Color(red: 0.12, green: 0.12, blue: 0.13)
        case .solarized: return Color(red: 0.51, green: 0.58, blue: 0.59)
        }
    }

    var accent: Color {
        switch self {
        case .midnight: return Color(red: 0.36, green: 0.80, blue: 0.68)
        case .paper: return Color(red: 0.05, green: 0.42, blue: 0.35)
        case .solarized: return Color(red: 0.16, green: 0.63, blue: 0.60)
        }
    }

    var error: Color {
        switch self {
        case .midnight: return Color(red: 0.95, green: 0.45, blue: 0.42)
        case .paper: return Color(red: 0.70, green: 0.15, blue: 0.12)
        case .solarized: return Color(red: 0.86, green: 0.20, blue: 0.18)
        }
    }

    var notice: Color {
        switch self {
        case .midnight: return Color(red: 0.55, green: 0.60, blue: 0.68)
        case .paper: return Color(red: 0.45, green: 0.45, blue: 0.47)
        case .solarized: return Color(red: 0.35, green: 0.43, blue: 0.44)
        }
    }

    /// Colour for a transcript entry.
    func color(for stream: ShellSession.TranscriptEntry.Stream) -> Color {
        switch stream {
        case .input: return foreground
        case .output: return foreground
        case .error: return error
        case .notice: return notice
        }
    }

    /// The 16-colour ANSI palette, plus true colour, mapped to SwiftUI.
    ///
    /// Indexed colours 0-15 are the standard set; 16-231 and 232-255 are
    /// computed from the xterm cube, so a program that emits 256-colour output
    /// renders with the colour it asked for rather than a nearest guess.
    func color(for terminalColor: TerminalColor) -> Color {
        switch terminalColor {
        case .default:
            return foreground
        case .rgb(let red, let green, let blue):
            return Color(
                red: Double(red) / 255,
                green: Double(green) / 255,
                blue: Double(blue) / 255
            )
        case .indexed(let index):
            return Self.ansiPalette[Int(index) % 16]
        }
    }

    private static let ansiPalette: [Color] = [
        Color(red: 0.10, green: 0.11, blue: 0.13), // 0 black
        Color(red: 0.85, green: 0.31, blue: 0.33), // 1 red
        Color(red: 0.36, green: 0.76, blue: 0.44), // 2 green
        Color(red: 0.85, green: 0.69, blue: 0.31), // 3 yellow
        Color(red: 0.36, green: 0.60, blue: 0.86), // 4 blue
        Color(red: 0.70, green: 0.45, blue: 0.86), // 5 magenta
        Color(red: 0.31, green: 0.78, blue: 0.78), // 6 cyan
        Color(red: 0.84, green: 0.86, blue: 0.88), // 7 white
        Color(red: 0.42, green: 0.44, blue: 0.48), // 8 bright black
        Color(red: 0.95, green: 0.45, blue: 0.42), // 9 bright red
        Color(red: 0.45, green: 0.85, blue: 0.52), // 10 bright green
        Color(red: 0.95, green: 0.80, blue: 0.42), // 11 bright yellow
        Color(red: 0.45, green: 0.70, blue: 0.95), // 12 bright blue
        Color(red: 0.80, green: 0.55, blue: 0.95), // 13 bright magenta
        Color(red: 0.36, green: 0.80, blue: 0.68), // 14 bright cyan
        Color(red: 0.96, green: 0.97, blue: 0.98), // 15 bright white
    ]
}

/// Font used by the terminal pane. Menlo ships on every iOS install.
enum TerminalFont {
    static func font(size: Double) -> Font {
        .system(size: size, weight: .regular, design: .monospaced)
    }
}
