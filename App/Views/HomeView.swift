import SwiftUI
import UIKit
import TermuxCore

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var section: RootView.Section
    @Binding var showSettings: Bool

    private var recent: [Profile] { Array(model.profiles.prefix(4)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    quickStart
                    engines
                    resume
                    settingsRow
                }
                .padding()
            }
            .background(model.theme.background.opacity(0.35))
            .navigationTitle("Toish")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
        }
    }

    private var quickStart: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick start")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(recent) { profile in
                    Button {
                        launch(profile)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: profile.icon)
                                .font(.title2)
                            Text(profile.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(profile.backend.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var engines: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Execution engines")
                .font(.headline)
            ForEach(model.capabilities, id: \.backend) { capability in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: icon(for: capability.availability))
                        .foregroundStyle(color(for: capability.availability))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(capability.backend.displayName)
                            .font(.subheadline.weight(.medium))
                        Text(capability.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    /// Settings is a sheet, so on Home it needs a visible row: a gear in the
    /// toolbar alone hides it from anyone who does not think to look.
    private var settingsRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Settings")
                .font(.headline)
            Button {
                showSettings = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "gearshape")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Appearance, engines, storage")
                            .font(.subheadline.weight(.medium))
                        Text("Theme, terminal size, saved data, licences")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
    }

    private var resume: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sessions")
                    .font(.headline)
                Spacer()
                Button("See all") { section = .sessions }
                    .font(.caption)
            }
            if model.sessions.isEmpty {
                Text("No sessions yet. Launch a profile to create one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.sessions.prefix(3)) { session in
                    Button {
                        model.selectedSessionID = session.id
                        section = .terminal
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.title)
                                    .font(.subheadline)
                                Text(session.prompt + "…")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(session.status.rawValue)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// A profile that cannot launch is not launched: the Profiles tab opens
    /// its editor, and the reason is shown there as a validation issue.
    private func launch(_ profile: Profile) {
        if ProfileValidator.issues(for: profile, among: model.profiles).isEmpty {
            model.launch(profile)
            section = .terminal
        } else {
            section = .profiles
        }
    }

    private func icon(for availability: BackendCapability.Availability) -> String {
        switch availability {
        case .available: return "checkmark.circle.fill"
        case .requiresSetup: return "wrench.and.screwdriver"
        case .unavailable: return "xmark.circle"
        }
    }

    private func color(for availability: BackendCapability.Availability) -> Color {
        switch availability {
        case .available: return model.theme.accent
        case .requiresSetup: return .orange
        case .unavailable: return model.theme.notice
        }
    }
}
