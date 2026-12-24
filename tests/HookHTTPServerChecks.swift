import Foundation

@main
struct HookHTTPServerChecks {
    static func main() {
        func head(_ lines: String...) -> String { lines.joined(separator: "\r\n") }
        func accepts(_ header: String) -> Bool {
            if case .accept = HookHTTP.verdict(forHeader: header) { return true }
            return false
        }
        func length(_ header: String) -> Int? {
            if case .accept(_, let length) = HookHTTP.verdict(forHeader: header) { return length }
            return nil
        }

        let local = head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318", "Content-Length: 12")
        precondition(length(local) == 12, "The local hook curl is accepted with its length")
        if case .accept(let route, _) = HookHTTP.verdict(forHeader: local) {
            precondition(route == .permissionHook, "Routed to the permission hook")
        }
        if case .accept(let route, _) = HookHTTP.verdict(forHeader: head("POST /gemini-hook HTTP/1.1", "Host: localhost", "Content-Length: 2")) {
            precondition(route == .geminiHook, "Routed to the Gemini hook")
        } else {
            preconditionFailure("The Gemini hook is accepted")
        }
        if case .accept(let route, _) = HookHTTP.verdict(forHeader: head("POST /gemini-status HTTP/1.1", "Host: localhost", "Content-Length: 2")) {
            precondition(route == .geminiStatus, "Routed to the Gemini status line")
        } else {
            preconditionFailure("The Gemini status line is accepted")
        }
        for (path, wanted) in [("/gemini-question-hook", HookHTTP.Route.geminiQuestionHook), ("/gemini-inject-hook", .geminiInjectHook)] {
            guard case .accept(wanted, _) = HookHTTP.verdict(forHeader: head("POST \(path) HTTP/1.1", "Host: localhost", "Content-Length: 2")) else {
                preconditionFailure("\(path) is accepted")
            }
        }
        precondition(HookHTTP.caller(inHeader: head("POST /gemini-status HTTP/1.1", "Host: localhost", "x-clangnotch-ppid: 4321")) == 4321, "The status line's agy")
        for other in ["X-ClangNotch-PPID: 1", "X-ClangNotch-PPID: -5", "X-ClangNotch-PPID: $PPID", "Accept: */*"] {
            precondition(HookHTTP.caller(inHeader: head("POST /gemini-status HTTP/1.1", other)) == nil, "\(other) names no process")
        }
        precondition(accepts(head("POST /permission-hook HTTP/1.1", "Host: localhost", "Content-Length: 2")),
                     "The SSH tunnel's curl posts to http://localhost/ with no port")
        precondition(accepts(head("POST /claude-hook HTTP/1.1", "Host: LOCALHOST:4318", "Content-Length: 2")),
                     "Host names are case-insensitive")
        precondition(length(head("POST /claude-hook HTTP/1.1", "Host: 127.0.0.1:4318")) == 0,
                     "No Content-Length means an empty body")

        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318", "Content-Length: -1")),
                     "A negative length is refused (it crashed Data.prefix)")
        precondition(!accepts(head("POST /claude-hook HTTP/1.1", "Host: 127.0.0.1:4318", "Content-Length: abc")),
                     "A length that isn't a number is refused")
        precondition(!accepts(head("POST /claude-hook HTTP/1.1", "Host: 127.0.0.1:4318",
                                   "Content-Length: \(HookHTTP.maxBodyBytes + 1)")),
                     "An oversized body is refused before it is buffered")
        precondition(!accepts(head("POST /claude-hook HTTP/1.1", "Host: 127.0.0.1:4318",
                                   "Content-Length: 99999999999999999999999")),
                     "A length past Int is refused")
        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318",
                                   "Origin: https://evil.example", "Content-Length: 2")),
                     "A browser page's request (it carries Origin) is refused")
        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318",
                                   "origin: null", "Content-Length: 2")),
                     "Origin in any case, even null")
        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: evil.example:4318", "Content-Length: 2")),
                     "A DNS-rebound name in Host is refused")
        precondition(!accepts(head("POST /permission-hook HTTP/1.1", "Host: 127.0.0.1.evil.example", "Content-Length: 2")),
                     "Only the exact loopback names")
        precondition(!accepts(head("GET /permission-hook HTTP/1.1", "Host: 127.0.0.1:4318")),
                     "Only POST, the hooks' method")
        // Reading a request as its bytes come.
        let request = Data("POST /claude-hook HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\nhello".utf8)
        var reader = HookRequestReader()
        var outcomes: [HookRequestReader.Outcome] = []
        for byte in request { outcomes.append(reader.take(Data([byte]))) }
        precondition(outcomes.dropLast().allSatisfy { $0 == .waiting }, "Waits until the body is whole")
        precondition(outcomes.last == .complete(route: .claudeHook, body: Data("hello".utf8)), "A request split byte by byte comes out whole")
        precondition(reader.take(request) == .waiting, "After a request the rest of the connection is ignored")
        var empty = HookRequestReader()
        precondition(empty.take(Data("POST /claude-hook HTTP/1.1\r\nHost: localhost\r\n\r\nextra".utf8)) == .complete(route: .claudeHook, body: Data()),
                     "No Content-Length is an empty body; bytes after it are not part of it")
        var refused = HookRequestReader()
        precondition(refused.take(Data("POST /claude-hook HTTP/1.1\r\nHost: evil.example\r\n\r\n".utf8)) == .refused(status: 403), "A refused header is answered 403")
        precondition(refused.take(request) == .waiting, "After a refusal the rest is ignored")
        var huge = HookRequestReader()
        precondition(huge.take(Data(repeating: 0x41, count: HookHTTP.maxHeaderBytes)) == .waiting, "A header up to the limit may still end")
        precondition(huge.take(Data([0x41])) == .refused(status: 431), "A header past the limit is answered 431")
        print("HookHTTPServerChecks: all passed")
    }
}
