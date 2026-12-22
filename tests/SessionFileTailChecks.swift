import Foundation

@main
struct SessionFileTailChecks {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("s.jsonl")
        func text(_ lines: [String]) -> Data { Data((lines.joined(separator: "\n") + "\n").utf8) }
        /// Writes in place, as a rewrite that keeps the file does.
        func rewrite(_ lines: [String]) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: text(lines))
            try handle.close()
        }
        func append(_ data: Data) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
        }
        func tail(follows: Bool = false) throws -> SessionFileTail {
            let handle = try FileHandle(forReadingFrom: file)
            return SessionFileTail(handle: handle, position: handle.seekToEndOfFile(), buffer: JSONLLineBuffer(), label: "check", file: follows ? file : nil)
        }
        func read(_ tail: SessionFileTail) -> [String] { tail.queue.sync { tail.readNewLines() } }
        func line(_ name: String) -> String { #"{"line":"\#(name)","fill":"\#(String(repeating: "x", count: 40))"}"# }
        let names = ["a", "b", "c", "d"].map(line)

        try text(names).write(to: file)
        var watched = try tail()
        precondition(read(watched).isEmpty)
        try rewrite([names[0], names[1], names[3]])
        try append(text([line("e")]).dropLast(8))
        precondition(read(watched).isEmpty, "a message taken out brings nothing back")
        try append(text([line("e")]).suffix(8) + text([line("f")]))
        precondition(read(watched) == [line("e"), line("f")], "lines after the cut come whole and once")
        try append(text([line("g")]))
        precondition(read(watched) == [line("g")] && read(watched).isEmpty, "and reading goes on")

        try rewrite([names[0], line("h")])
        precondition(read(watched) == [line("h")], "cut and written on before it was read")

        try rewrite([names[0], line("i"), line("a longer line than the one taken out"), line("j")])
        precondition(read(watched) == [line("i"), line("a longer line than the one taken out"), line("j")], "cut and already past where it was read to")

        // A rewrite caught half way holds nothing known yet.
        try rewrite([])
        try rewrite([line("older")])
        precondition(read(watched).isEmpty, "waits for the rest")
        try append(text([names[0], line("h"), line("m")]))
        precondition(read(watched) == [line("m")], "then only what is new")
        try rewrite([line("fresh")])
        precondition(read(watched).isEmpty && read(watched) == [line("fresh")], "a file begun anew is read once it stops growing")

        // Another file renamed over the path.
        try text(names).write(to: file)
        watched = try tail(follows: true)
        precondition(watched.queue.sync { !watched.tookReplacement() })
        let next = folder.appendingPathComponent("next")
        try text([names[0], names[1], names[2], names[3], line("j")]).write(to: next)
        precondition(rename(next.path, file.path) == 0)
        precondition(read(watched) == [line("j")], "the tail goes on in the file that took the path")
        precondition(watched.queue.sync { watched.tookReplacement() && !watched.tookReplacement() }, "told once")
        try append(text([line("k")]))
        precondition(read(watched) == [line("k")])
        try FileManager.default.removeItem(at: file)
        precondition(read(watched).isEmpty, "a removed file is no replacement")
        print("SessionFileTailChecks: all passed")
    }
}
