import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var section: Section = .home
    @State private var showSettings = false

    /// Five tabs is the iOS limit. A sixth would be buried behind a "More"
    /// tab that hides its own navigation title, so Settings is a sheet
    /// opened from Home instead.
    enum Section: String, CaseIterable, Identifiable {
        case home = "Home"
        case terminal = "Terminal"
        case profiles = "Profiles"
        case files = "Files"
        case sessions = "Sessions"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .home: return "square.grid.2x2"
            case .terminal: return "terminal"
            case .profiles: return "square.stack.3d.up"
            case .files: return "folder"
            case .sessions: return "clock.arrow.circlepath"
            }
        }
    }

    var body: some View {
        TabView(selection: $section) {
            HomeView(section: $section, showSettings: $showSettings)
                .tabItem { Label(Section.home.rawValue, systemImage: Section.home.icon) }
                .tag(Section.home)

            TerminalPane()
                .tabItem { Label(Section.terminal.rawValue, systemImage: Section.terminal.icon) }
                .tag(Section.terminal)

            ProfilesView()
                .tabItem { Label(Section.profiles.rawValue, systemImage: Section.profiles.icon) }
                .tag(Section.profiles)

            FilesView()
                .tabItem { Label(Section.files.rawValue, systemImage: Section.files.icon) }
                .tag(Section.files)

            SessionsView()
                .tabItem { Label(Section.sessions.rawValue, systemImage: Section.sessions.icon) }
                .tag(Section.sessions)
        }
        .tint(model.theme.accent)
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(model)
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}
