import Foundation

/// A watched session file's unread end, read off the main thread: a working agent appends tool
/// outputs of many MB. Every use goes through `queue`, one serial queue per session, so reads
/// stay in file order; whoever applies the lines on the main thread checks the tail is still the
/// session's (`===`), since a session can stop or restart while a read is under way.
final class SessionFileTail: @unchecked Sendable {
    let queue: DispatchQueue
    private var handle: FileHandle
    private var position: UInt64
    private var buffer: JSONLLineBuffer
    /// The last lines read, hashed: they tell what is new in a file that was cut or replaced.
    private var known: [Int] = []
    /// The bytes right before `position`: others there mean the file was cut and has grown past it since.
    private var lastBytes: Data
    private let file: URL?
    private var fileNumber: UInt64?
    private var replaced = false
    private var wasCut = false
    private var sizeWhenUnknown: UInt64?

    /// `buffer` carries the unfinished line the history read ended on. `file`: given, the tail
    /// goes on in a file that takes its path's place.
    init(handle: FileHandle, position: UInt64, buffer: JSONLLineBuffer, label: String, file: URL? = nil) {
        self.handle = handle
        self.position = position
        self.buffer = buffer
        self.file = file
        fileNumber = file.flatMap(Self.fileNumber)
        lastBytes = Self.bytes(of: handle, before: position)
        queue = DispatchQueue(label: "ClangNotch.tail.\(label)", qos: .utility)
        remember(Self.lastLines(of: handle, before: position, bytes: 50 * 1024, keep: Self.knownLines)?.lines ?? [])
    }

    deinit { try? handle.close() }

    /// Call on `queue`.
    func readNewLines() -> [String] { readNew().lines }

    /// Call on `queue`. `grew`: the file had new bytes, a whole line among them or not.
    func readNew() -> (lines: [String], grew: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        if followReplacement() { wasCut = true }
        let size = handle.seekToEndOfFile()
        if size < position { wasCut = true }
        if wasCut { return readAgain(to: size) }
        handle.seek(toFileOffset: position - UInt64(lastBytes.count))
        let data = handle.readDataToEndOfFile()
        guard data.starts(with: lastBytes) else {
            wasCut = true
            return readAgain(to: size)
        }
        guard data.count > lastBytes.count else { return ([], false) }
        position = handle.offsetInFile
        let lines = buffer.append(data.dropFirst(lastBytes.count))
        lastBytes = Data(data.suffix(Self.comparedBytes))
        remember(lines)
        return (lines, true)
    }

    /// Call on `queue`. Whether another file took the path since the last call: a watch on the old one sees nothing more.
    func tookReplacement() -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        defer { replaced = false }
        return replaced
    }

    private func followReplacement() -> Bool {
        guard let file, let now = Self.fileNumber(file), now != fileNumber,
              let next = try? FileHandle(forReadingFrom: file) else { return false }
        try? handle.close()
        handle = next
        fileNumber = now
        replaced = true
        return true
    }

    private static func fileNumber(_ file: URL) -> UInt64? {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    /// Messages were taken out of the file, so `position` means nothing in it any more: of its last
    /// lines, those not read before.
    private func readAgain(to size: UInt64) -> (lines: [String], grew: Bool) {
        let end = Self.lastLines(of: handle, before: size, bytes: Self.rereadBytes, keep: Self.knownLines)
        let seen = Set(known)
        let first = end?.lines.firstIndex { seen.contains($0.hashValue) }
        // No line it knows: the file is still being written anew, unless it has stopped growing.
        if first == nil, !seen.isEmpty, sizeWhenUnknown != size {
            sizeWhenUnknown = size
            return ([], false)
        }
        wasCut = false
        sizeWhenUnknown = nil
        position = size
        lastBytes = Self.bytes(of: handle, before: size)
        buffer = end?.unfinished ?? JSONLLineBuffer()
        let lines = end?.lines[(first ?? 0)...].filter { !seen.contains($0.hashValue) } ?? []
        remember(lines)
        return (lines, true)
    }

    private func remember(_ lines: [String]) {
        known = Array((known + lines.suffix(Self.knownLines).map(\.hashValue)).suffix(Self.knownLines))
    }

    private static func bytes(of handle: FileHandle, before end: UInt64) -> Data {
        let start = end - min(end, UInt64(comparedBytes))
        handle.seek(toFileOffset: start)
        return handle.readData(ofLength: Int(end - start))
    }

    private static let comparedBytes = 256
    private static let knownLines = 200
    private static let rereadBytes: UInt64 = 4 * 1024 * 1024

    /// The whole lines in a file's last `bytes` before `end` (its size when nil): the line the
    /// window starts inside is dropped and the last `keep` returned, with the unfinished line at
    /// `end` in `unfinished` for the watcher to carry on from. nil when nothing could be read.
    static func lastLines(of file: URL, before end: UInt64?, bytes: UInt64, keep: Int) -> (lines: [String], unfinished: JSONLLineBuffer)? {
        guard let reader = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? reader.close() }
        return lastLines(of: reader, before: end, bytes: bytes, keep: keep)
    }

    private static func lastLines(of reader: FileHandle, before end: UInt64?, bytes: UInt64, keep: Int) -> (lines: [String], unfinished: JSONLLineBuffer)? {
        let stop = end ?? reader.seekToEndOfFile()
        let from = stop > bytes ? stop - bytes : 0
        reader.seek(toFileOffset: from)
        guard var chunk = try? reader.read(upToCount: Int(stop - from)) else { return nil }
        if from > 0, let cut = chunk.firstIndex(of: 0x0A) { chunk.removeSubrange(...cut) }
        var unfinished = JSONLLineBuffer()
        return (Array(unfinished.append(chunk).suffix(keep)), unfinished)
    }
}
