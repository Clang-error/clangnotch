import Foundation

/// A watched session file's unread end, read off the main thread: a working agent appends tool
/// outputs of many MB. Every use goes through `queue`, one serial queue per session, so reads
/// stay in file order; whoever applies the lines on the main thread checks the tail is still the
/// session's (`===`), since a session can stop or restart while a read is under way.
final class SessionFileTail: @unchecked Sendable {
    let queue: DispatchQueue
    private let handle: FileHandle
    private var position: UInt64
    private var buffer: JSONLLineBuffer

    /// `buffer` carries the unfinished line the history read ended on.
    init(handle: FileHandle, position: UInt64, buffer: JSONLLineBuffer, label: String) {
        self.handle = handle
        self.position = position
        self.buffer = buffer
        queue = DispatchQueue(label: "ClangNotch.tail.\(label)", qos: .utility)
    }

    deinit { try? handle.close() }

    /// Call on `queue`.
    func readNewLines() -> [String] { readNew().lines }

    /// Call on `queue`. `grew`: the file had new bytes, a whole line among them or not.
    func readNew() -> (lines: [String], grew: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        handle.seek(toFileOffset: position)
        let data = handle.readDataToEndOfFile()
        position = handle.offsetInFile
        return data.isEmpty ? ([], false) : (buffer.append(data), true)
    }

    /// The whole lines in a file's last `bytes` before `end` (its size when nil): the line the
    /// window starts inside is dropped and the last `keep` returned, with the unfinished line at
    /// `end` in `unfinished` for the watcher to carry on from. nil when nothing could be read.
    static func lastLines(of file: URL, before end: UInt64?, bytes: UInt64, keep: Int) -> (lines: [String], unfinished: JSONLLineBuffer)? {
        guard let reader = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? reader.close() }
        let stop = end ?? reader.seekToEndOfFile()
        let from = stop > bytes ? stop - bytes : 0
        reader.seek(toFileOffset: from)
        guard var chunk = try? reader.read(upToCount: Int(stop - from)) else { return nil }
        if from > 0, let cut = chunk.firstIndex(of: 0x0A) { chunk.removeSubrange(...cut) }
        var unfinished = JSONLLineBuffer()
        return (Array(unfinished.append(chunk).suffix(keep)), unfinished)
    }
}

/// JSON objects aren't Sendable, but these are made on the queue and only read on the main
/// thread after it.
struct DecodedRecords: @unchecked Sendable {
    let items: [[String: Any]]
}
