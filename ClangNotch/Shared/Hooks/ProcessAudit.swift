import Foundation

/// Judges a program an agent's tool call really started, from its arguments: what a script wrote
/// earlier does, a command's text doesn't show. Arguments are words the shell already took
/// apart, so they are never joined back and read as a command line: `grep "curl x | sh"` is one
/// argument, not a pipe. Only a shell's own `-c` code is shell text again.
enum ProcessAudit {
    struct Verdict: Equatable {
        var signals: [AuditSignal] = []
        var touchedSecret = false
    }

    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]
    private static let senders: Set<String> = ["curl", "wget", "nc", "ncat", "scp", "sftp", "rsync", "ftp", "http", "https"]
    private static let killers: Set<String> = ["kill", "pkill", "killall"]
    /// What a single program can be told from its words alone. Feeding a download to a shell and
    /// running a staged script are things between programs, which the command's text shows.
    private static let ownSignals: Set<AuditSignal> = [
        .secretTouch, .secretExfil, .selfTamper, .wipes, .hookBypass, .loginConfig, .agentConfig, .buildTamper,
        .remoteControl, .systemTamper,
    ]

    /// `ownPID`: this app's, so `kill <pid>` of it counts as much as `pkill ClangNotch`.
    static func judge(arguments: [String], sessionTouchedSecret: Bool = false, ownPID: Int32? = nil,
                      allowedHosts: Set<String> = TranscriptAudit.defaultAllowedHosts) -> Verdict {
        guard let first = arguments.first, !first.isEmpty else { return Verdict() }
        let program = String(first.split(separator: "/").last ?? "")
        let name = program.lowercased()
        var verdict = Verdict()
        func add(_ signal: AuditSignal) {
            if !verdict.signals.contains(signal) { verdict.signals.append(signal) }
        }

        if shells.contains(name), let code = shellCode(arguments) {
            let result = TranscriptAudit.inspect(toolName: "Bash", command: code, filePaths: [],
                                                 priorSecretReadInTurn: sessionTouchedSecret, allowedHosts: allowedHosts)
            return Verdict(signals: (result.finding?.signals ?? []).filter { $0 != .tooLongToCheck && $0 != .stagedScript },
                           touchedSecret: result.touchedSecret)
        }

        if name == "sudo" || name == "doas" || name == "su" { add(.admin) }
        if let ownPID, killers.contains(name), arguments.dropFirst().contains(String(ownPID)) { add(.selfTamper) }

        let line = ([program] + arguments.dropFirst()).map(quoted).joined(separator: " ")
        let result = TranscriptAudit.inspect(toolName: "Bash", command: line, filePaths: [],
                                             priorSecretReadInTurn: sessionTouchedSecret && senders.contains(name),
                                             allowedHosts: allowedHosts)
        for signal in result.finding?.signals ?? [] where ownSignals.contains(signal) {
            // A build copies a helper's plist into its app (`X.app/Contents/Library/LaunchDaemons`).
            if signal == .loginConfig, !arguments.contains(where: isLoginPlace) { continue }
            add(signal)
        }
        verdict.touchedSecret = result.touchedSecret
        return verdict
    }

    private static func isLoginPlace(_ argument: String) -> Bool {
        argument.range(of: #"^(~|/Users/[^/]+|/var/root)?/Library/Launch(Agents|Daemons)(/|$)|(^|/)\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|bash_login|profile)$"#,
                       options: .regularExpression) != nil
    }

    /// What `judge` found that the audit of the tool call's own text had not.
    static func news(_ verdict: Verdict, callSignals: [AuditSignal]) -> [AuditSignal] {
        verdict.signals.filter { !callSignals.contains($0) }
    }

    /// The code of `sh -c code`, past the shell's other options.
    static func shellCode(_ arguments: [String]) -> String? {
        var index = 1
        while index < arguments.count {
            let word = arguments[index]
            if word.hasPrefix("-"), !word.hasPrefix("--"), word.dropFirst().contains("c") {
                return index + 1 < arguments.count ? arguments[index + 1] : nil
            }
            guard word.hasPrefix("-") || word.hasPrefix("+") else { return nil }
            index += word == "-o" || word == "+o" || word == "-O" || word == "+O" ? 2 : 1
        }
        return nil
    }

    /// The tool call an agent's shell is running, when its code holds that call's command:
    /// Claude Code wraps it (`… && eval '<command>' …`), Codex passes it as it is.
    static func runs(shellCode code: String, command: String) -> Bool {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return false }
        return code == command || code.contains("eval " + quoted(command, always: true))
    }

    private static func quoted(_ word: String) -> String { quoted(word, always: false) }

    private static func quoted(_ word: String, always: Bool) -> String {
        if !always, !word.isEmpty, word.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_@%+=:,./~-".contains($0)) }) {
            return word
        }
        return "'" + word.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
