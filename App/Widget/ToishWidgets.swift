import ActivityKit
import SwiftUI
import WidgetKit

/// The Lock Screen and Dynamic Island presentation of a running command.
///
/// This lives in a widget extension, not in the app: iOS only shows a Live
/// Activity from an extension that declares the `LiveActivity` intent. The
/// extension shares `CommandActivityAttributes` with the app through the same
/// source file being compiled into both targets.
@main
struct ToishWidgetBundle: WidgetBundle {
    var body: some Widget {
        CommandLiveActivity()
    }
}

struct CommandLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CommandActivityAttributes.self) { context in
            // Lock Screen / banner.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: context.state.finished ? "checkmark.circle" : "terminal")
                    Text(context.state.command)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                    Spacer()
                    if context.state.finished {
                        Text(context.state.exitCode.map { "exit \($0)" } ?? "done")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                if !context.state.recentOutput.isEmpty {
                    Text(context.state.recentOutput)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.6))
            .activitySystemActionForegroundColor(.white)

        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "terminal")
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.command)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.finished {
                        Text(context.state.exitCode.map { "\($0)" } ?? "ok")
                            .font(.caption2)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.recentOutput.isEmpty ? context.state.command : context.state.recentOutput)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } compactLeading: {
                Image(systemName: context.state.finished ? "checkmark.circle" : "terminal")
            } compactTrailing: {
                if context.state.finished {
                    Text(context.state.exitCode.map { "\($0)" } ?? "ok").font(.caption2)
                } else {
                    ProgressView().controlSize(.mini)
                }
            } minimal: {
                Image(systemName: context.state.finished ? "checkmark.circle" : "terminal")
            }
            .widgetURL(URL(string: "toish://terminal"))
            .keylineTint(.accentColor)
        }
    }
}
