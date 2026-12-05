import Foundation

/// The follower scripts as they are sent, and what a host can make `RemoteFollowerStream` hold.
/// Nothing here runs ssh.
@main
struct RemoteFollowerChecks {
    static func main() {
        // A Windows host's default shell is often cmd.exe, which takes 8191 characters; sshd's
        // own `cmd.exe /c` goes in front. Longer and the follower never starts there.
        for (name, source) in [("codex", RemoteSessionFollower.Source.codex), ("claude", .claude), ("registry", .claudeRegistry)] {
            let script = RemoteSessionFollower.powerShellScript(for: source)
            let command = "powershell -NoP -NonI -e " + script.data(using: .utf16LittleEndian)!.base64EncodedString()
            precondition(command.count < 8150, "The \(name) PowerShell follower is \(command.count) characters: cmd.exe takes 8150")
            precondition(!script.contains("~S") && !script.contains("~D") && !script.contains("__"), "No template mark is left in the \(name) script")
            // What ends a follower whose connection is gone: started before anything can block.
            let lines = script.split(separator: "\n")
            let watch = lines.firstIndex { $0.contains("[Environment]::Exit(0)") && $0.contains("BeginInvoke()") }
            let hello = lines.firstIndex { $0.contains("@C ps") }
            precondition(watch != nil && hello != nil && watch! < hello!, "The \(name) follower starts its sshd watch before its first write")
            precondition(lines[watch!].contains("CreationDate -gt"), "The watch takes a 'parent' younger than its child for a reused id")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("follower-checks-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func run(_ input: Data, accepts: @escaping @Sendable (String) -> Bool = { _ in true }) -> [RemoteFollowerStream.Event] {
            let events = Events()
            let stream = RemoteFollowerStream(sink: .files(folder), accepts: accepts) { events.add($0) }
            // In pieces, as a pipe hands them over.
            var rest = input[...]
            while !rest.isEmpty {
                stream.receive(Data(rest.prefix(60_000)))
                rest = rest.dropFirst(60_000)
            }
            stream.stop()
            return events.all
        }
        func frame(_ name: String, _ kind: String, _ body: String) -> Data {
            Data("@F \(name) \(kind) \(body.utf8.count)\n\(body)".utf8)
        }
        func failed(_ events: [RemoteFollowerStream.Event]) -> Bool {
            events.contains { if case .failed = $0 { return true } else { return false } }
        }
        func read(_ name: String) -> String? {
            try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        }

        // A file arrives as its first line, the rest, then what it grows by; whole lines only.
        var input = Data("@C sh \(Int(Date().timeIntervalSince1970))\n".utf8)
        input += frame("rollout-a.jsonl", "meta", "{\"a\":1}\n") + frame("rollout-a.jsonl", "tail", "{\"b\":2}\n{\"c\"")
        input += frame("rollout-a.jsonl", "data", ":3}\n")
        precondition(!failed(run(input)))
        precondition(read("rollout-a.jsonl") == "{\"a\":1}\n{\"b\":2}\n{\"c\":3}\n", "The mirror holds the lines in order")

        // A name is a path under the mirror folder: nothing else passes.
        for name in ["../x.jsonl", "a/b.jsonl", "x.txt", "..jsonl", "-x y.jsonl"] {
            precondition(failed(run(Data("@F \(name) meta 0\n".utf8))) || !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path),
                         "\(name) is not written")
        }
        precondition(failed(run(Data("@F ../x.jsonl meta 0\n".utf8))) && failed(run(Data("@F a.jsonl meta 99999999999\n".utf8))))

        // File names without end: no handle is held per file, and the connection is cut at the limit.
        let before = openFiles()
        var many = Data()
        for index in 0..<(RemoteFollowerStream.maxFiles + 1) { many += frame("f\(index).jsonl", "meta", "{}\n") }
        let events = Events()
        let during = Count()
        // Counted at the moment it is cut off, on the stream's own queue: every file has been through by then.
        let stream = RemoteFollowerStream(sink: .files(folder), accepts: { _ in true }) { event in
            if case .failed = event { during.value = openFiles() }
            events.add(event)
        }
        stream.receive(many)
        stream.stop()
        precondition(failed(events.all), "More files than maxFiles ends the connection")
        precondition(during.value > 0 && during.value - before < 8, "Mirror files are not held open (\(during.value - before) more descriptors)")

        // Lines that never end, in many files at once: cut off before they add up.
        var endless = Data()
        let chunk = String(repeating: "x", count: 32 * 1024 * 1024)
        for index in 0..<10 {
            endless += frame("g\(index).jsonl", "meta", "{}\n") + frame("g\(index).jsonl", "tail", chunk)
        }
        precondition(failed(run(endless)), "Unfinished lines over maxCarried end the connection")
        // One long line by itself is fine (Codex writes lines of tens of megabytes).
        precondition(!failed(run(frame("h.jsonl", "meta", "{}\n") + frame("h.jsonl", "tail", chunk + "\n"))))

        print("RemoteFollowerChecks passed")  // allow-print
    }

    static func openFiles() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }
}

final class Count: @unchecked Sendable { var value = 0 }

final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [RemoteFollowerStream.Event] = []
    func add(_ event: RemoteFollowerStream.Event) { lock.lock(); events.append(event); lock.unlock() }
    var all: [RemoteFollowerStream.Event] { lock.lock(); defer { lock.unlock() }; return events }
}
