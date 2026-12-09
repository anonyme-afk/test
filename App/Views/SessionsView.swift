import SwiftUI
import UIKit
import TermuxCore

struct SessionsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                if model.sessions.isEmpty {
                    ContentUnavailableView(
                        "No sessions",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Sessions you start appear here and are restored after a relaunch.")
                    )
                }
                ForEach(model.sessions) { session in
                    Button {
                        model.selectedSessionID = session.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.title)
                                Text(lastActivity(session))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(session.status.rawValue)
                                .font(.caption2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button(role: .destructive) {
                            model.close(session)
                        } label: {
                            Label("Close", systemImage: "xmark")
                        }
                        Button {
                            model.persist(session)
                        } label: {
                            Label("Save", systemImage: "square.and.arrow.down")
                        }
                        .tint(model.theme.accent)
                    }
                }
            }
            .navigationTitle("Sessions")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.persistAllSessions()
                    } label: {
                        Image(systemName: "square.and.arrow.down.on.square")
                    }
                }
            }
        }
    }

    private func lastActivity(_ session: ShellSession) -> String {
        if let last = session.transcript.last {
            let text = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "idle" : String(text.prefix(60))
        }
        return session.prompt
    }
}
