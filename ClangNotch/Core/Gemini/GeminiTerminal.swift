import Darwin
import Foundation
import os

/// The agy that runs a conversation in a terminal, as its status line tells.
struct GeminiTerminal: Codable, Equatable, Sendable {
    let pid: pid_t
    /// When it started: another process can have its pid later.
    let born: Double
    let version: String?
    let vim: Bool
    /// `idle`, `working` or `tool_use`.
    fileprivate(set) var agentState: String?
    /// A tool call waits for the person's approval.
    fileprivate(set) var toolConfirmationPending: Bool
    let updatedAt: Date
    /// When it opened the conversation. nil in one kept from an app that didn't note it.
    fileprivate(set) var openedAt: Date?

    /// One stay of one agy in the conversation: closed or left for another in between, it is a new one.
    struct Opening: Equatable, Sendable {
        let pid: pid_t
        let born: Double
        let at: Date?
    }

    var opening: Opening { Opening(pid: pid, born: born, at: openedAt) }

    init(_ json: [String: Any], pid: pid_t, born: Double, at now: Date) {
        self.pid = pid
        self.born = born
        version = json["version"] as? String
        vim = json["vim"].map { !($0 is NSNull) && $0 as? Bool != false } ?? false
        agentState = json["agent_state"] as? String
        toolConfirmationPending = json["tool_confirmation_pending"] as? Bool ?? false
        updatedAt = now
        openedAt = now
    }

    /// Its prompt waits, while the turn can still count as open: an Esc reaches the log late, and
    /// subagents hold it.
    var isAtRest: Bool { agentState == "idle" }

    var isRunning: Bool { TerminalHelper.started(pid).map { abs($0 - born) < 0.001 } == true }

    /// Its screen and keys are the ones known here.
    var takesMessages: Bool {
        guard AgyPromptTyper.isKnown(version), !vim else { return false }
        let root = GeminiHost.cli.root
        return AgyPromptTyper.altMSends(keybindings: try? Data(contentsOf: root.appendingPathComponent("keybindings.json")),
                                        settings: try? Data(contentsOf: root.appendingPathComponent("settings.json")))
    }
}

/// Which agy has which conversation. Kept over a restart of the app: a status line at rest says nothing
/// until something changes.
struct GeminiTerminals: Codable, Equatable, Sendable {
    private(set) var byConversation: [String: GeminiTerminal] = [:]

    /// One agy has one conversation open: its last one goes, also where the new one has no prompt yet.
    mutating func receive(_ json: [String: Any], from pid: pid_t, born: Double, at now: Date) {
        let before = byConversation
        byConversation = byConversation.filter { $0.value.pid != pid }
        guard let id = json["conversation_id"] as? String, !id.isEmpty else { return }
        var terminal = GeminiTerminal(json, pid: pid, born: born, at: now)
        if let open = before[id], open.pid == pid, open.born == born { terminal.openedAt = open.openedAt }
        byConversation[id] = terminal
    }

    /// What has to be known after a restart, apart from what a status line changes all the time.
    fileprivate var places: [String: String] {
        byConversation.mapValues { "\($0.pid) \($0.born) \($0.version ?? "") \($0.vim)" }
    }

    private static let key = "geminiTerminals"
    private static let shared = OSAllocatedUnfairLock(initialState: UserDefaults.standard.data(forKey: key)
        .flatMap { try? JSONDecoder().decode(GeminiTerminals.self, from: $0) }?.running.withoutStates ?? GeminiTerminals())

    private var running: GeminiTerminals {
        var running = self
        running.byConversation = byConversation.filter { $0.value.isRunning }
        return running
    }

    /// What it did then says nothing now.
    private var withoutStates: GeminiTerminals {
        var known = self
        for id in byConversation.keys {
            known.byConversation[id]?.agentState = nil
            known.byConversation[id]?.toolConfirmationPending = false
        }
        return known
    }

    static func of(_ conversation: String) -> GeminiTerminal? {
        shared.withLock { $0.byConversation[conversation] }.flatMap { $0.isRunning ? $0 : nil }
    }

    static func note(_ json: [String: Any], from pid: pid_t, at now: Date) {
        guard let born = TerminalHelper.started(pid) else { return }
        shared.withLock { terminals in
            let before = terminals.places
            terminals.receive(json, from: pid, born: born, at: now)
            guard terminals.places != before else { return }
            terminals = terminals.running
            if let data = try? JSONEncoder().encode(terminals) { UserDefaults.standard.set(data, forKey: key) }
        }
    }
}
