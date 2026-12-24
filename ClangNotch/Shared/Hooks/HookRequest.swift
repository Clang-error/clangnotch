import Foundation

/// The hook curls' HTTP: one request per connection, `Content-Length` bodies.
enum HookHTTP {
    enum Route {
        case claudeHook
        case geminiHook
        case geminiStatus
        /// Antigravity's `ask_question`, and the hooks around its model calls: both take an answer.
        case geminiQuestionHook
        case geminiInjectHook
        case permissionHook
        case nextStepHook
        case sessionOfferHook
        case codexSleepHook
        case securityGuardHook
        case other
    }

    /// A permission request carries the tool's whole input, so the body limit only stops a runaway length.
    enum HeaderVerdict: Equatable {
        case accept(route: Route, contentLength: Int)
        case reject
    }
    static let maxHeaderBytes = 64 * 1024
    static let maxBodyBytes = 32 * 1024 * 1024

    /// The hook curls send no Origin and name the loopback in Host. A browser page always sends
    /// Origin, and a DNS-rebound page names its own host, so both are refused.
    static func verdict(forHeader header: String) -> HeaderVerdict {
        let lines = header.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else { return .reject }
        let parts = requestLine.split(separator: " ")
        // The curls only POST; a GET is what an <img> or a link on a page would send.
        guard parts.first == "POST" else { return .reject }
        let route = parts.count >= 2 ? route(for: String(parts[1])) : .other
        var contentLength = 0
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch name {
            case "content-length":
                guard let length = Int(value), (0...maxBodyBytes).contains(length) else { return .reject }
                contentLength = length
            case "origin":
                return .reject
            case "host":
                let hostName = value.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
                guard ["127.0.0.1", "localhost"].contains(hostName.lowercased()) else { return .reject }
            default:
                break
            }
        }
        return .accept(route: route, contentLength: contentLength)
    }

    /// The process a status line's command runs for.
    static let callerHeader = "X-ClangNotch-PPID"

    static func caller(inHeader header: String) -> Int32? {
        for line in header.split(separator: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].lowercased() == callerHeader.lowercased() else { continue }
            return Int32(parts[1].trimmingCharacters(in: .whitespaces)).flatMap { $0 > 1 ? $0 : nil }
        }
        return nil
    }

    private static func route(for path: String) -> Route {
        if path.hasSuffix("/claude-hook") {
            return .claudeHook
        }
        if path.hasSuffix("/gemini-hook") {
            return .geminiHook
        }
        if path.hasSuffix("/gemini-status") {
            return .geminiStatus
        }
        if path.hasSuffix("/gemini-question-hook") {
            return .geminiQuestionHook
        }
        if path.hasSuffix("/gemini-inject-hook") {
            return .geminiInjectHook
        }
        if path.hasSuffix("/permission-hook") {
            return .permissionHook
        }
        if path.hasSuffix("/next-step-hook") {
            return .nextStepHook
        }
        if path.hasSuffix("/session-offer-hook") {
            return .sessionOfferHook
        }
        if path.hasSuffix("/codex-sleep-hook") {
            return .codexSleepHook
        }
        if path.hasSuffix("/security-guard-hook") {
            return .securityGuardHook
        }
        return .other
    }
}

/// One request's bytes as they arrive: the header is judged as soon as it is whole, the body taken
/// once all of it is in. After an answer (a request or a refusal) the rest of the connection is
/// ignored, so a held request can't be delivered twice.
struct HookRequestReader {
    enum Outcome: Equatable {
        case waiting
        case refused(status: Int)
        case complete(route: HookHTTP.Route, body: Data)
    }

    private var pending = Data()
    private var header: (route: HookHTTP.Route, length: Int)?
    private var answered = false
    private(set) var caller: Int32?

    mutating func take(_ bytes: Data) -> Outcome {
        guard !answered else { return .waiting }
        pending.append(bytes)
        if header == nil {
            guard let end = pending.range(of: Data("\r\n\r\n".utf8)) else {
                return pending.count > HookHTTP.maxHeaderBytes ? settle(.refused(status: 431)) : .waiting
            }
            // A refused permission request gets no decision, so the agent asks in its own prompt.
            let text = String(decoding: pending[..<end.lowerBound], as: UTF8.self)
            guard case .accept(let route, let length) = HookHTTP.verdict(forHeader: text) else {
                return settle(.refused(status: 403))
            }
            caller = HookHTTP.caller(inHeader: text)
            header = (route, length)
            pending = Data(pending[end.upperBound...])
        }
        guard let header, pending.count >= header.length else { return .waiting }
        return settle(.complete(route: header.route, body: Data(pending.prefix(header.length))))
    }

    private mutating func settle(_ outcome: Outcome) -> Outcome {
        answered = true
        pending = Data()
        return outcome
    }
}
