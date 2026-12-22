import Foundation

/// Whether the user's own messages asked for the secrets a call touches. Only the reading goes
/// quiet: sending them out (`secretExfil`) is judged as ever, since a message can't vouch for that.
enum AskedSecrets {
    /// Together these name every store `TranscriptAudit` calls a secret.
    private enum Kind: CaseIterable {
        case sshKey, password, token, browser, mail, messages, notes

        var touched: String {
            switch self {
            case .sshKey: #"\.ssh\b|\bid_(rsa|ed25519|ecdsa|dsa)\b|\bid_[*?\[{]|\.pem\b|\.p12\b|\.gnupg\b"#
            case .password: #"\bsecurity\s+find-|Library[/\\]Keychains|\.netrc\b|com\.1password|\bop\s+(item|read)\b|\.kdbx\b"#
            case .token: #"\.aws\b|\.config[/\\](gh|gcloud)\b|auth\.json|oauth_creds\.json|\.credentials\.json|\.env\b|\.npmrc\b"#
            case .browser: #"\bCookies\b|cookies\.sqlite|Login\\? Data|logins\.json|key4\.db|Safari[/\\]History\.db"#
            case .mail: #"Library[/\\]Mail\b"#
            case .messages: #"Messages[/\\]chat\.db"#
            case .notes: #"NoteStore\.sqlite"#
            }
        }

        /// A bare 로그인 or 토큰 is as often a button or a count, so neither asks for anything alone.
        var asked: String {
            let login = #"로그인\s*(계정|해|하고|한\s*다음)|log\s?in\s+(to|with|info)|sign\s+in\s+(to|with)"#
            let any = #"(비밀|개인|비공개)\s*키|비밀\s*(정보|파일|값)|자격\s*증명|로그인\s*정보|credential|\bsecrets?\b"#
            return switch self {
            case .sshKey: any + #"|\bssh|서명\s*키|키\s*파일|private\s+key|signing\s+key|\bgpg\b"#
            case .password: any + "|" + login + #"|키\s*체인|비밀\s*번호|비번|패스워드|keychain|password|passphrase"#
            case .token: any + "|" + login + #"|(api|access|oauth|인증|액세스|봇)\s*(키|토큰|key|token)|토큰(을|으로|\s*값)|환경\s*변수|\.env\b"#
            case .browser: login + #"|쿠키|cookie|방문\s*기록|브라우저\s*기록|browsing\s+history"#
            case .mail: #"메일|\be-?mails?\b|\bmail\b|\binbox\b"#
            case .messages: #"문자|아이\s*메시지|메시지\s*앱|imessage|text\s+messages"#
            case .notes: #"메모\s*앱|애플\s*메모|apple\s+notes|notes\s+app"#
            }
        }
    }

    /// What the user typed in `message`, without what was pasted or quoted; nil when the agent
    /// wrote the message itself, empty when most of it can't be the user's own words.
    static func words(of message: String) -> String? {
        let added = ["This session is being continued from", "[Image: ", "<local-command-", "<bash-"]
        guard !added.contains(where: message.hasPrefix) else { return nil }
        let own = [#"<(pasted_content|system-reminder)\b[\s\S]*?(</\1[^>]*>|$)"#, #"```[\s\S]*?(```|$)"#, #"(?m)^\s*>.*$"#].reduce(message) {
            $0.replacingOccurrences(of: $1, with: "\n", options: .regularExpression)
        }
        return own.count <= 1_500 ? own : ""
    }

    /// `words` holds the user's latest messages, oldest first. The last mention of a secret decides.
    static func covers(_ command: String, words: [String]) -> Bool {
        // Past this the text may be cut, so what it touches isn't known.
        guard command.count < 2_000 else { return false }
        // Taking the whole keychain, or asking for a password in a made-up dialog, is never the errand.
        guard !has(#"\bsecurity\s+(dump-|export)|\bhidden\s+answer\b"#, in: command) else { return false }
        let kinds = Kind.allCases.filter { has($0.touched, in: command) }
        let sentences = words.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "\n!?;,")) }
        return !kinds.isEmpty && kinds.allSatisfy { kind in
            sentences.last { has(kind.asked, in: $0) }.map { !has(refusal, in: $0) } ?? false
        }
    }

    private static let refusal =
        #"지\s*(마|말)|말고|금지|없이|면\s*안\s*(돼|되|된)|빼고|제외|\b(don'?t|do\s+not|never|without|avoid|except)\b"#

    private static func has(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
