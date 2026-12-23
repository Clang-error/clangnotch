import Foundation

/// 기록 by day, from the Mac's pages (`ActivityEvents.page`) over a real connection to what the phone
/// keeps of them (`HistoryRead`): nothing twice, nothing missing.
@main
@MainActor
struct MobileHistoryChecks {
    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    /// 2026-12-24 15:00 in Seoul.
    static let now = ISO8601DateFormatter().date(from: "2026-12-24T06:00:00Z")!

    static func main() async throws {
        wire()
        days()
        cursors()
        reads()
        try await overHTTP()
        print("MobileHistoryChecks passed")
    }

    static func event(_ id: String, _ at: Date, agent: MobileAgent = .claude, session: String = "claude:a") -> MobileEvent {
        MobileEvent(id: "\(session)#\(id)", session: session, agent: agent, title: "orbit", kind: MobileEvent.Kind.finished.rawValue, text: nil, at: at)
    }

    static func newest(_ events: [MobileEvent]) -> [MobileEvent] { events.sorted(by: ActivityEvents.newer) }

    static func page(_ events: [MobileEvent], day: String? = "2026-12-24", session: String? = nil, zone: String = "Asia/Seoul",
                     before: String? = nil, since: [String: Date] = [:]) -> MobileHistory? {
        ActivityEvents.page(newest(events), since: since, for: MobileHistoryRequest(session: session, day: day, zone: zone, before: before), now: now)
    }

    /// `change` is what happens on the Mac between two pages.
    static func readAll(_ events: [MobileEvent], change: (Int, inout [MobileEvent]) -> Void = { _, _ in }) -> (read: HistoryRead, sizes: [Int]) {
        var events = events, read = HistoryRead(), sizes: [Int] = []
        while !read.complete {
            let asked = read.before
            let page = page(events, before: asked)!
            precondition(read.take(page, asked: asked))
            sizes.append(page.events.count)
            change(sizes.count, &events)
            precondition(sizes.count < 50, "the pages end")
        }
        return (read, sizes)
    }

    static func unique(_ events: [MobileEvent]) -> Bool { Set(events.map(\.id)).count == events.count }

    // MARK: An older Mac or phone

    static func wire() {
        let old = Data(#"{"macName":"Mac","sentAt":"2026-12-24T06:00:00Z","sessions":[],"usage":[],"features":{"network":true,"battery":true}}"#.utf8)
        let status = try! MobileWire.decoder.decode(MobileStatus.self, from: old)
        precondition(status.today == nil && status.features?.history == nil, "an older Mac says neither")
        let today = try! MobileWire.decoder.decode(MobileToday.self, from: Data(#"{"sessions":9,"seconds":18720}"#.utf8))
        precondition(today.sessions == 9 && today.finished == nil && today.last == nil)
        struct OldToday: Decodable { let sessions: Int; let seconds: Double }
        let sent = try! MobileWire.encoder.encode(MobileToday(sessions: 2, seconds: 60, finished: 5, last: now))
        precondition(try! MobileWire.decoder.decode(OldToday.self, from: sent).sessions == 2, "an older phone reads on")
    }

    // MARK: Days

    static func days() {
        func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
        let events = [event("last", at("2026-12-23T14:59:59Z")), event("first", at("2026-12-23T15:00:00Z")),
                      event("codex", at("2026-12-24T01:00:00Z"), agent: .codex, session: "codex:b"), event("old", at("2026-12-01T03:00:00Z"))]
        let today = page(events)!
        precondition(today.events.map(\.id) == ["codex:b#codex", "claude:a#first"] && today.before == nil && !today.partial)
        precondition(page(events, day: "2026-12-23")!.events.map(\.id) == ["claude:a#last"], "a second before midnight is the day before's")
        precondition(page(events, day: "2026-12-01")!.events.map(\.id) == ["claude:a#old"], "a day far back is there by itself")
        precondition(page(events, day: "2026-12-10")!.events.isEmpty)
        precondition(today.days == ["claude": ["2026-12-23": 1, "2026-12-24": 1, "2026-12-01": 1], "codex": ["2026-12-24": 1]])
        precondition(page(events, zone: "America/Los_Angeles")!.events.isEmpty && page(events, day: "2026-12-23", zone: "America/Los_Angeles")!.events.count == 3,
                     "by the phone's clock, not the Mac's")
        // A day of 25 hours and one of 23.
        let long = [event("a", at("2026-11-01T07:00:00Z")), event("b", at("2026-11-02T07:59:59Z")), event("c", at("2026-11-02T08:00:00Z"))]
        precondition(page(long, day: "2026-11-01", zone: "America/Los_Angeles")!.events.count == 2)
        let short = [event("a", at("2026-03-08T08:00:00Z")), event("b", at("2026-03-09T06:59:59Z")), event("c", at("2026-03-09T07:00:00Z"))]
        precondition(page(short, day: "2026-03-08", zone: "America/Los_Angeles")!.events.count == 2)

        for bad in [page(events, day: "yesterday"), page(events, zone: "Nowhere/Else"), page(events, before: "x"), page(events, before: "x|y")] {
            precondition(bad == nil, "a request that makes no sense gets nothing")
        }

        // Read from its middle on: only the days before that are cut short.
        let since = ["claude:a": at("2026-12-20T00:00:00Z")]
        precondition(!page(events, since: since)!.partial && page(events, day: "2026-12-19", since: since)!.partial && page(events, day: nil, since: since)!.partial)
    }

    // MARK: Pages

    static func cursors() {
        for count in [0, 1, 199, 200, 201, 400, 450, 1_003] {
            let events = (0..<count).map { event("\($0)", now.addingTimeInterval(-Double($0) * 40 - 0.123)) }
            let (read, sizes) = readAll(events)
            precondition(read.events == newest(events), "\(count): each once, in order")
            precondition(sizes.count == max(1, (count + 199) / 200) && sizes.allSatisfy { $0 <= 200 }, "\(count): \(sizes)")
        }
        // Many at one moment, across a page's edge.
        let tied = (0..<520).map { event(String(format: "%03d", $0), now.addingTimeInterval(-Double($0 / 250))) }
        precondition(readAll(tied).read.events == newest(tied), "the same moment on both sides of an edge")

        // More work finishes while the pages are read.
        let first = (0..<450).map { event("\($0)", now.addingTimeInterval(-Double($0) * 40 - 60)) }
        let (read, _) = readAll(first) { number, events in
            events += (0..<30).map { event("new\(number).\($0)", now.addingTimeInterval(-Double($0))) }
        }
        precondition(read.events == newest(first), "what comes in between neither repeats nor hides any")
        // The one a page ended with goes away.
        let (gone, _) = readAll(first) { number, events in
            if number == 1 { events.removeAll { $0.id == newest(first)[199].id } }
        }
        precondition(gone.events == newest(first), "its place still holds")
    }

    static func reads() {
        let events = newest((0..<300).map { event("\($0)", now.addingTimeInterval(-Double($0))) })
        func answer(_ part: ArraySlice<MobileEvent>, _ before: String?, partial: Bool = false) -> MobileHistory {
            MobileHistory(events: Array(part), before: before, days: nil, partial: partial)
        }
        var read = HistoryRead()
        precondition(read.take(answer(events[0..<200], "a"), asked: nil) && !read.complete)
        var other = read
        precondition(!other.take(answer(events[0..<200], "a"), asked: nil) && other == read, "the first page again")
        precondition(!other.take(answer(events[200..<300], nil), asked: "z") && other == read, "another reading's page")
        precondition(!other.take(answer(events[200..<300], "a"), asked: "a") && other == read, "one that leads to itself")
        precondition(read.take(answer(events[150..<300], nil, partial: true), asked: "a"), "overlapping: only what is new")
        precondition(read.events == events && unique(read.events) && read.complete && read.partial)
        precondition(!read.take(answer(events[0..<1], nil), asked: nil), "nothing after the end")
    }

    // MARK: Over the connection

    static func overHTTP() async throws {
        let events = newest((0..<730).map { event("\($0)", now.addingTimeInterval(-Double($0) * 50 - 0.5)) }
                            + (0..<40).map { event("\($0)", now.addingTimeInterval(-86_400 - Double($0)), session: "codex:b") })
        let server = MobileServer()
        server.onRequest = { request in
            guard request.method == "POST", request.path == "/history", request.bearer == "token" else { return .status(404) }
            guard let asked = try? JSONDecoder().decode(MobileHistoryRequest.self, from: request.body),
                  let page = ActivityEvents.page(events, since: [:], for: asked, now: now) else { return .status(400) }
            return MobileServer.Response(status: 200, body: try? MobileWire.encoder.encode(page))
        }
        let port = freePort()
        try server.start(host: "127.0.0.1", port: port)
        defer { server.stop() }

        func load(_ place: HistoryPlace) async throws -> HistoryRead {
            var read = HistoryRead()
            while !read.complete {
                let asked = read.before
                var reply: MacHTTP.Reply?
                for _ in 0..<20 where reply == nil {
                    reply = try? await MacHTTP.send(host: "127.0.0.1", port: port, method: "POST", path: "/history", token: "token",
                                                    body: try MobileWire.encoder.encode(place.request(before: asked, zone: seoul)))
                    if reply == nil { try await Task.sleep(for: .seconds(0.1)) }
                }
                precondition(reply?.status == 200)
                let page = try MobileWire.decoder.decode(MobileHistory.self, from: reply!.body)
                precondition(read.take(page, asked: asked))
            }
            return read
        }
        let today = try await load(.day("2026-12-24")), yesterday = try await load(.day("2026-12-23"))
        let listed = events.filter { $0.session == "claude:a" }.map(\.id)
        precondition(today.events.map(\.id) == listed && unique(today.events), "730 of a day in 4 pages, \(today.events.count)")
        precondition(yesterday.events.count == 40)
        let bad = try await MacHTTP.send(host: "127.0.0.1", port: port, method: "POST", path: "/history", token: "token", body: Data("{}".utf8))
        precondition(bad.status == 400)
    }

    static func freePort() -> UInt16 {
        let probe = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(probe) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                precondition(bind(probe, $0, length) == 0 && getsockname(probe, $0, &length) == 0)
            }
        }
        return UInt16(bigEndian: address.sin_port)
    }
}
