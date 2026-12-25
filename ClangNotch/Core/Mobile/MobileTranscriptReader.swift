import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A page of a session's conversation for ClangNotch Mobile (`POST /transcript`), read from the
/// end of its file back: the person's prompts, the agent's words, its questions, and the tools it
/// ran by name and short argument, with the start of a command and of what an edit changed
/// (`MobileFileChanges`). Never a tool's output.
enum MobileTranscriptReader {
    enum Source: Sendable {
        /// Append-only JSONL: `before` is the offset a line starts at.
        case claude(URL), codex(URL)
        /// `agy` rewrites the whole file at step boundaries, so offsets move: `before` is a step index.
        case gemini(URL)
    }

    /// Prompts, answers and questions per page.
    static let pageMessages = 20
    /// What a page reads at most before it comes back short: tool results and images run to megabytes.
    static let scanLimit = 24 << 20
    /// The page's text, well under the phone's 1 MiB reply.
    static let textLimit = 240_000
    static let itemTextLimit = 30_000
    private static let chunk = 256 << 10

    /// nil when the file can't be read.
    static func page(_ source: Source, before: Int?) -> MobileTranscript? {
        switch source {
        case .claude(let file):
            var results = ToolResults()
            return offsetPage(file, before: before) { claudeItems($0, id: $1, results: &results) }
        case .codex(let file):
            var results = ToolResults()
            return offsetPage(file, before: before) { codexItems($0, id: $1, results: &results) }
        case .gemini(let file):
            return geminiPage(file, before: before)
        }
    }

    /// What came of the calls further up: a file is read from its end, so a result comes first.
    private struct ToolResults {
        var failed: Set<String> = []
        /// Claude's edits: their `toolUseResult`.
        var edits: [String: Any] = [:]
    }

    // MARK: Paging

    private struct Taker {
        var items: [MobileTranscriptItem] = []
        var messages = 0
        var text = 0

        /// Takes a line's items unless the page is full; false to stop before this line.
        mutating func take(_ new: [MobileTranscriptItem]) -> Bool {
            let newMessages = new.filter { $0.kind != .tool }.count
            let newText = new.reduce(0) { $0 + MobileTranscriptReader.size($1) }
            if newMessages > 0, messages >= MobileTranscriptReader.pageMessages { return false }
            if !items.isEmpty, text + newText > MobileTranscriptReader.textLimit { return false }
            items.insert(contentsOf: new, at: 0)
            messages += newMessages
            text += newText
            return true
        }
    }

    private static func size(_ item: MobileTranscriptItem) -> Int {
        item.text.utf8.count + (item.detail?.utf8.count ?? 0) + (item.command?.utf8.count ?? 0)
            + (item.changes ?? []).reduce(0) { $0 + $1.path.utf8.count + $1.lines.reduce(0) { $0 + $1.utf8.count } }
    }

    private static func offsetPage(_ file: URL, before: Int?,
                                   parse: (Data, String) -> [MobileTranscriptItem]) -> MobileTranscript? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let end = before.map { UInt64(max(0, $0)) }.map { min($0, size) } ?? size
        var taker = Taker()
        var earliest = end
        let whole = lines(handle, before: end) { line, start in
            guard taker.take(parse(line, String(start))) else { return false }
            earliest = start
            return true
        }
        return MobileTranscript(items: taker.items, before: whole ? nil : Int(earliest))
    }

    private static func geminiPage(_ file: URL, before: Int?) -> MobileTranscript? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var taker = Taker()
        var earliest: Int?
        // No read limit: lines at or past `before` are passed over, and stopping among them
        // would hand back the same place.
        let whole = lines(handle, before: size, limit: .max) { line, _ in
            guard let step = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let index = step["step_index"] as? Int else { return true }
            if let before, index >= before { return true }
            guard taker.take(geminiItems(step, index: index)) else { return false }
            earliest = index
            return true
        }
        let start = whole || earliest == 0
        return MobileTranscript(items: taker.items, before: start ? nil : earliest ?? before)
    }

    /// Hands `body` the file's lines before `end`, newest first, with the offset each starts at,
    /// until it says stop or `limit` bytes are read. True once the first line was handed and taken.
    private static func lines(_ handle: FileHandle, before end: UInt64, limit: Int = scanLimit,
                              _ body: (Data, UInt64) -> Bool) -> Bool {
        var position = end
        var pending = Data()
        var scanned = 0
        var handed = false
        while position > 0 {
            if handed, scanned >= limit { return false }
            // Growing with an unfinished line, so a long one isn't copied over and over.
            let size = min(UInt64(max(chunk, pending.count)), position)
            position -= size
            guard (try? handle.seek(toOffset: position)) != nil,
                  let piece = try? handle.read(upToCount: Int(size)), piece.count == Int(size) else { return false }
            scanned += piece.count
            pending = piece + pending
            var lineEnd = pending.endIndex
            while let newline = pending[pending.startIndex..<lineEnd].lastIndex(of: UInt8(ascii: "\n")) {
                let line = pending[pending.index(after: newline)..<lineEnd]
                if !line.isEmpty {
                    guard body(Data(line), position + UInt64(pending.distance(from: pending.startIndex, to: newline) + 1)) else {
                        return false
                    }
                    handed = true
                }
                lineEnd = newline
            }
            pending = Data(pending[pending.startIndex..<lineEnd])
        }
        return pending.isEmpty || body(pending, 0)
    }

    // MARK: Lines

    private static func clipped(_ text: String) -> String {
        text.count > itemTextLimit ? String(text.prefix(itemTextLimit)) + "…" : text
    }

    private static func item(_ id: String, _ kind: MobileTranscriptItem.Kind, _ text: String,
                             detail: String? = nil, options: [MobileTranscriptItem.Option]? = nil, at: Date?) -> MobileTranscriptItem {
        MobileTranscriptItem(id: id, kind: kind, text: clipped(text), detail: detail, options: options, at: at)
    }

    private static func answer(_ id: String, _ text: String, cwd: String?, at: Date?) -> MobileTranscriptItem {
        var answer = item(id, .answer, text, at: at)
        answer.images = mediaPaths(in: text, cwd: cwd, imagePatterns, limit: imagesPerItem)
        answer.videos = mediaPaths(in: text, cwd: cwd, videoPatterns, limit: videosPerItem)
        answer.documents = MobileDocuments.named(in: text, cwd: cwd)
        return answer
    }

    /// The person's words with the files they name and the images pasted into the line.
    private static func prompt(_ id: String, _ text: String, pasted: Int, cwd: String?, at: Date?) -> MobileTranscriptItem {
        let text = pasted > 0 ? PromptText.unmarked(PromptText.unpasted(text)) : PromptText.unpasted(text)
        var prompt = item(id, .prompt, text, at: at)
        let named = mediaPaths(in: text, cwd: cwd, imagePatterns, limit: imagesPerItem) ?? []
        let images = named + (0..<pasted).map { "#\(id).\($0)" }
        prompt.images = images.isEmpty ? nil : Array(images.prefix(imagesPerItem))
        prompt.videos = mediaPaths(in: text, cwd: cwd, videoPatterns, limit: videosPerItem)
        prompt.documents = MobileDocuments.named(in: text, cwd: cwd)
        return prompt
    }

    /// What `SendUserFile` handed the person, with its caption; nil when none of it is an image,
    /// a video or a document on this Mac.
    private static func sentFiles(_ id: String, _ input: Any?, at: Date?) -> MobileTranscriptItem? {
        guard let input = input as? [String: Any], let files = input["files"] as? [String] else { return nil }
        let found = files.compactMap { resolved($0, cwd: nil) }
        let images = found.filter { matches($0, imageExtensions) }.prefix(imagesPerItem)
        let videos = found.filter { matches($0, videoExtensions) }.prefix(videosPerItem)
        let documents = MobileDocuments.existing(files, cwd: nil)
        guard !images.isEmpty || !videos.isEmpty || documents != nil else { return nil }
        var sent = item(id, .answer, (input["caption"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), at: at)
        sent.images = images.isEmpty ? nil : Array(images)
        sent.videos = videos.isEmpty ? nil : Array(videos)
        sent.documents = documents
        return sent
    }

    // MARK: Images and videos

    static let imageExtensions = "png|jpe?g|gif|webp|heic"
    static let videoExtensions = "mov|mp4|m4v"
    static let imagesPerItem = 6
    static let videosPerItem = 4
    private static let imagePatterns = patterns(imageExtensions)
    private static let videoPatterns = patterns(videoExtensions)

    /// A quoted path (`@"…"` as an attached file is written) or inline code, either of which may
    /// hold spaces; then a bare path, up to where its extension ends.
    private static func patterns(_ extensions: String) -> [NSRegularExpression] {
        ["\"([^\"\\n]+\\.(?:\(extensions)))\"",
         "`([^`\\n]+\\.(?:\(extensions)))`",
         "([^\\s`'\"()<>\\[\\]{}|,]+?\\.(?:\(extensions)))(?![A-Za-z0-9_])"]
            .map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    }

    /// The files of a kind a text names that are on this Mac; a relative path counts from `cwd`.
    static func mediaPaths(in text: String, cwd: String?, _ patterns: [NSRegularExpression], limit: Int) -> [String]? {
        let whole = NSRange(text.startIndex..., in: text)
        var found: [String] = []
        for pattern in patterns {
            for match in pattern.matches(in: text, range: whole) {
                guard let range = Range(match.range(at: 1), in: text),
                      let path = resolved(String(text[range]), cwd: cwd), !found.contains(path) else { continue }
                found.append(path)
                if found.count == limit { return found }
            }
        }
        return found.isEmpty ? nil : found
    }

    /// The file a written path means, if it is one on this Mac.
    static func resolved(_ written: String, cwd: String?) -> String? {
        var path = written
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? path }
        if path.hasPrefix("~") {
            path = (path as NSString).expandingTildeInPath
        } else if !path.hasPrefix("/") {
            guard let cwd else { return nil }
            path = (cwd as NSString).appendingPathComponent(path)
        }
        path = (path as NSString).standardizingPath
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue else { return nil }
        return path
    }

    static func matches(_ path: String, _ extensions: String) -> Bool {
        (path as NSString).pathExtension.range(of: "^(\(extensions))$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Under the phone's 1 MiB reply with room for the headers.
    static let imageReplyLimit = 900_000

    /// A JPEG of an image file, scaled for a phone; nil for anything that isn't a readable image.
    static func jpeg(_ path: String) -> Data? {
        let file = URL(fileURLWithPath: path)
        guard matches(path, imageExtensions),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= 64 << 20,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return jpeg(source)
    }

    private static func jpeg(_ source: CGImageSource) -> Data? {
        for (side, quality) in [(1600, 0.75), (1100, 0.6), (700, 0.5)] {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: side]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let data = jpeg(image, quality: quality) else { return nil }
            if data.count <= imageReplyLimit { return data }
        }
        return nil
    }

    static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        guard let image = opaque(image) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// A pasted image (`#<line>.<n>`), read back from its line: Claude Code keeps it as a base64
    /// block, Codex as a data URL.
    static func pastedJPEG(_ key: String, in source: Source) -> Data? {
        let parts = key.dropFirst().split(separator: ".")
        guard key.hasPrefix("#"), parts.count == 2, let offset = UInt64(parts[0]), let index = Int(parts[1]) else { return nil }
        let file: URL
        switch source {
        case .claude(let url), .codex(let url): file = url
        case .gemini: return nil
        }
        guard let line = line(in: file, at: offset),
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        let blocks = (json["message"] as? [String: Any])?["content"] as? [[String: Any]]
            ?? (json["payload"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        let pasted = blocks.compactMap(pastedBase64)
        guard index < pasted.count, let data = Data(base64Encoded: pasted[index]),
              let image = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return jpeg(image)
    }

    /// The base64 of a pasted image block.
    private static func pastedBase64(_ block: [String: Any]) -> String? {
        switch block["type"] as? String {
        case "image":
            guard let source = block["source"] as? [String: Any], source["type"] as? String == "base64" else { return nil }
            return source["data"] as? String
        case "input_image":
            guard let url = block["image_url"] as? String, url.hasPrefix("data:image/"),
                  let comma = url.firstIndex(of: ",") else { return nil }
            return String(url[url.index(after: comma)...])
        default:
            return nil
        }
    }

    /// The line that starts at `offset`, up to 64 MB.
    private static func line(in file: URL, at offset: UInt64) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil else { return nil }
        var line = Data()
        while line.count < 64 << 20 {
            guard let piece = try? handle.read(upToCount: chunk), !piece.isEmpty else { return line.isEmpty ? nil : line }
            if let newline = piece.firstIndex(of: UInt8(ascii: "\n")) {
                return line + piece[piece.startIndex..<newline]
            }
            line += piece
        }
        return nil
    }

    /// JPEG has no alpha: a transparent image goes on white rather than black.
    private static func opaque(_ image: CGImage) -> CGImage? {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    private static func questions(_ list: [AgentInputQuestion], id: String, at: Date?) -> [MobileTranscriptItem] {
        list.enumerated().map { index, question in
            item("\(id).q\(index)", .question, question.question, options: question.options.map {
                MobileTranscriptItem.Option(label: $0.label, detail: $0.description.isEmpty ? nil : $0.description)
            }, at: at)
        }
    }

    private static func claudeItems(_ line: Data, id: String, results: inout ToolResults) -> [MobileTranscriptItem] {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              json["isSidechain"] as? Bool != true, json["isCompactSummary"] as? Bool != true else { return [] }
        let at = (json["timestamp"] as? String).flatMap(ClaudeLine.date)
        if json["type"] as? String == "attachment" {
            return midTurnPrompt(json["attachment"] as? [String: Any]).map { [item(id, .prompt, $0, at: at)] } ?? []
        }
        guard let message = json["message"] as? [String: Any] else { return [] }
        switch json["type"] as? String {
        case "user":
            if let answer = questionAnswer(json["toolUseResult"]) { return [item(id, .prompt, answer, at: at)] }
            guard ClaudeUserLineSource(line: json) == .person else { return [] }
            let content = message["content"]
            let blocks = content as? [[String: Any]] ?? []
            let done = blocks.filter { $0["type"] as? String == "tool_result" }
            for result in done {
                guard let call = result["tool_use_id"] as? String else { continue }
                if result["is_error"] as? Bool == true { results.failed.insert(call) }
                if done.count == 1, let edit = json["toolUseResult"] as? [String: Any], edit["structuredPatch"] != nil { results.edits[call] = edit }
            }
            guard done.isEmpty else { return [] }
            let words = content as? String
                ?? blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            let text = PromptText.skill(in: words) ?? words
            return shownPrompt(id, text, shown: ClaudeTurnReader.shownPrompt(text),
                               pasted: blocks.filter { pastedBase64($0) != nil }.count, cwd: json["cwd"] as? String, at: at)
        case "assistant":
            let blocks = message["content"] as? [[String: Any]] ?? []
            return blocks.enumerated().flatMap { [results] index, block -> [MobileTranscriptItem] in
                let blockID = "\(id).\(index)"
                switch block["type"] as? String {
                case "text":
                    let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, !text.contains("[Request interrupted") else { return [] }
                    return [answer(blockID, text, cwd: json["cwd"] as? String, at: at)]
                case "thinking":
                    // The terminal's Claude Code keeps some of its short lines between tools here and
                    // leaves its real thinking empty. The desktop app puts long summaries of it here.
                    let text = (block["thinking"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard json["entrypoint"] as? String == "cli", !text.isEmpty else { return [] }
                    return [answer(blockID, text, cwd: json["cwd"] as? String, at: at)]
                case "tool_use":
                    guard let name = block["name"] as? String else { return [] }
                    if name == "SendUserFile", let sent = sentFiles(blockID, block["input"], at: at) { return [sent] }
                    if name == ClaudeTurnReader.questionTool {
                        return questions(ClaudeInputRequest(id: blockID, input: block["input"]).questions, id: blockID, at: at)
                    }
                    let tool = ClaudeToolExecution(id: blockID, toolName: name, argument: nil, startTime: .distantPast)
                    var used = item(blockID, .tool, tool.displayName, detail: ClaudeToolExecution.argument(from: block["input"]), at: at)
                    used.command = MobileFileChanges.command(claude: block["input"])
                    let call = block["id"] as? String ?? ""
                    if !results.failed.contains(call) {
                        used.changes = MobileFileChanges.claude(name, block["input"], result: results.edits[call], cwd: json["cwd"] as? String)
                        used.documents = MobileDocuments.written(by: name, block["input"], changes: nil, cwd: json["cwd"] as? String)
                    }
                    return [used]
                default:
                    return []
                }
            }
        default:
            return []
        }
    }

    /// The prompt as the agent's own reader shows it; an image pasted with no words still shows.
    private static func shownPrompt(_ id: String, _ text: String, shown: String?, pasted: Int,
                                    cwd: String?, at: Date?) -> [MobileTranscriptItem] {
        if let shown { return [prompt(id, shown, pasted: pasted, cwd: cwd, at: at)] }
        guard pasted > 0, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return [prompt(id, "", pasted: pasted, cwd: cwd, at: at)]
    }

    /// A prompt typed while the agent worked: Claude Code keeps it as a `queued_command`
    /// attachment, with no user line of its own.
    private static func midTurnPrompt(_ attachment: [String: Any]?) -> String? {
        guard let attachment, attachment["type"] as? String == "queued_command",
              (attachment["origin"] as? [String: Any])?["kind"] as? String == "human" else { return nil }
        let prompt = attachment["prompt"]
        let text = prompt as? String
            ?? (prompt as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
        return ClaudeTurnReader.shownPrompt(text)
    }

    /// An answered AskUserQuestion's picks, said as the person's own bubble: one line per
    /// question, in the order asked.
    private static func questionAnswer(_ result: Any?) -> String? {
        guard let result = result as? [String: Any], let answers = result["answers"] as? [String: Any],
              let asked = result["questions"] as? [[String: Any]] else { return nil }
        let lines = asked.compactMap { question -> String? in
            guard let text = question["question"] as? String else { return nil }
            switch answers[text] {
            case let label as String: return label
            case let labels as [String]: return labels.joined(separator: ", ")
            default: return nil
            }
        }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func codexItems(_ line: Data, id: String, results: inout ToolResults) -> [MobileTranscriptItem] {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              json["type"] as? String == "response_item",
              let payload = json["payload"] as? [String: Any] else { return [] }
        let at = (json["timestamp"] as? String).flatMap(ClaudeLine.date)
        switch payload["type"] as? String {
        case "message":
            let parts = payload["content"] as? [[String: Any]] ?? []
            switch payload["role"] as? String {
            case "user":
                let text = parts.compactMap { $0["text"] as? String }.filter { !isImageTag($0) }.joined()
                if let answer = codexAnswer(text) { return [item(id, .prompt, answer, at: at)] }
                return shownPrompt(id, text, shown: CodexTurnReader.shownPrompt(text),
                                   pasted: parts.filter { pastedBase64($0) != nil }.count, cwd: nil, at: at)
            case "assistant":
                let text = parts.compactMap { ["output_text", "text"].contains($0["type"] as? String) ? $0["text"] as? String : nil }
                    .joined().trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? [] : [answer(id, text, cwd: nil, at: at)]
            default:
                return []
            }
        case "function_call", "custom_tool_call":
            guard let name = payload["name"] as? String else { return [] }
            let input = payload["arguments"] as? String ?? payload["input"] as? String ?? ""
            if name == "request_user_input" || name == "request_user_input_async" {
                let request = CodexInputRequest(id: id, input: input, isAsync: name == "request_user_input_async")
                return questions(request?.questions ?? [], id: id, at: at)
            }
            var used = item(id, .tool, name, detail: CodexTurnReader.argument(of: input), at: at)
            used.command = MobileFileChanges.command(codex: name, input)
            if !results.failed.contains(payload["call_id"] as? String ?? "") {
                used.changes = MobileFileChanges.codex(name, input)
                used.documents = MobileDocuments.written(by: name, try? JSONSerialization.jsonObject(with: Data(input.utf8)),
                                                         changes: used.changes, cwd: nil)
            }
            return [used]
        case "function_call_output", "custom_tool_call_output":
            let said = payload["output"] as? String
                ?? (payload["output"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            if said.contains("apply_patch verification failed"), let call = payload["call_id"] as? String { results.failed.insert(call) }
            // An answer sent from the notch rides the hook's refusal of the next tool call.
            guard let output = payload["output"] as? String, let answer = codexAnswer(output) else { return [] }
            return [item(id, .prompt, answer, at: at)]
        default:
            return []
        }
    }

    /// The Codex app's `<image name=[Image #1] path="…">` and `</image>` parts around a pasted
    /// image: the image itself is shown, so its path would show it twice.
    private static func isImageTag(_ text: String) -> Bool {
        text == "</image>" || text.range(of: #"^<image\b[^>]*>$"#, options: .regularExpression) != nil
    }

    /// The picks in a `request_user_input_async` reply, which the Codex app and the notch both
    /// send as this tag around a JSON list, one line per question.
    private static func codexAnswer(_ text: String) -> String? {
        guard let open = text.range(of: "<send_user_message_question_reply>"),
              let close = text.range(of: "</send_user_message_question_reply>", range: open.upperBound..<text.endIndex),
              let list = try? JSONSerialization.jsonObject(with: Data(text[open.upperBound..<close.lowerBound].utf8)) as? [[String: Any]]
        else { return nil }
        let lines = list.compactMap { $0["answer"] as? String }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func geminiItems(_ step: [String: Any], index: Int) -> [MobileTranscriptItem] {
        let id = "s\(index)"
        let at = (step["created_at"] as? String).flatMap(GeminiTranscript.date)
        let content = (step["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch step["type"] as? String {
        case "USER_INPUT":
            let prompt = GeminiTranscript.userRequest(content)
            return prompt.isEmpty ? [] : [item(id, .prompt, prompt, at: at)]
        case "SYSTEM_MESSAGE":
            return GeminiTranscript.sentMessage(content).map { [item(id, .prompt, $0, at: at)] } ?? []
        case "PLANNER_RESPONSE":
            var items = content.isEmpty ? [] : [answer(id, content, cwd: nil, at: at)]
            let calls = step["tool_calls"] as? [[String: Any]] ?? []
            for (number, call) in calls.enumerated() {
                guard let name = call["name"] as? String else { continue }
                var used = item("\(id).\(number)", .tool, name,
                                detail: GeminiTranscript.argument(of: call["args"] as? [String: Any] ?? [:]), at: at)
                used.documents = MobileDocuments.written(by: name, call["args"], changes: nil, cwd: nil)
                items.append(used)
            }
            return items
        default:
            return []
        }
    }
}
