import Foundation

/// Built-in profiles seeded on first launch.
///
/// These are ordinary profiles: every field can be edited, duplicated or
/// deleted. They exist so the app is useful immediately and so the profile
/// format has working examples covering each backend.
public enum SampleProfiles {

    public static func all() -> [Profile] {
        [integratedShell, claudeCode, openCode, pythonLab, remoteHost, codex]
    }

    public static let integratedShell = Profile(
        name: "Integrated Shell",
        icon: "terminal",
        summary: "The built-in POSIX-like shell. Works offline with no setup.",
        kind: .shell,
        backend: .builtin,
        command: "sh",
        workingDirectory: "~",
        startupScript: "echo \"Welcome to Toish. Type `help` to list commands.\"",
        isBuiltin: true
    )

    public static let claudeCode = Profile(
        name: "Claude Code",
        icon: "sparkles",
        summary: "Anthropic's coding agent through your own gateway.",
        kind: .agent,
        backend: .remote,
        command: "claude",
        workingDirectory: "~/projects",
        api: APISettings(
            provider: .anthropic,
            baseURL: "https://api.anthropic.com",
            apiKey: nil,
            model: "claude-opus-5-5"
        ),
        connection: ConnectionSettings(host: "", port: 22, user: ""),
        isBuiltin: true
    )

    public static let openCode = Profile(
        name: "OpenCode",
        icon: "curlybraces",
        summary: "Open-source coding agent, OpenAI-compatible endpoints.",
        kind: .agent,
        backend: .remote,
        command: "opencode",
        workingDirectory: "~/projects",
        api: APISettings(
            provider: .openAICompatible,
            baseURL: "",
            model: ""
        ),
        isBuiltin: true
    )

    public static let codex = Profile(
        name: "Codex CLI",
        icon: "cpu",
        summary: "OpenAI Codex CLI with a custom base URL.",
        kind: .agent,
        backend: .remote,
        command: "codex",
        workingDirectory: "~/projects",
        api: APISettings(
            provider: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            model: ""
        ),
        isBuiltin: true
    )

    public static let pythonLab = Profile(
        name: "Python Lab",
        icon: "chevron.left.forwardslash.chevron.right",
        summary: "A REPL session for quick experiments.",
        kind: .shell,
        backend: .remote,
        command: "python3",
        workingDirectory: "~/scratch",
        isBuiltin: true
    )

    public static let remoteHost = Profile(
        name: "Remote Host",
        icon: "network",
        summary: "SSH into a machine you own and run a real shell there.",
        kind: .remote,
        backend: .remote,
        command: "",
        workingDirectory: "~",
        connection: ConnectionSettings(host: "", port: 22, user: ""),
        isBuiltin: true
    )
}
