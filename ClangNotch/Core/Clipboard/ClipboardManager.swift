import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class ClipboardManager: ObservableObject {
    static let shared = ClipboardManager()

    @Published private(set) var items: [ClipboardItem] = []
    /// Each copy made in another app; our own writes don't count.
    let copied = PassthroughSubject<Void, Never>()

    private let pasteboard = NSPasteboard.general
    private var lastChangeCount: Int = -1
    private var timer: Timer?
    /// Saving waits for the pins on disk to be read back, or it would write the list without them.
    private var pinsLoaded = false
    private var savePending = false
    private var pinLoad = 0
    private var missingPinFiles = MissingPinFiles()
    private let maxItems = 20
    private let maxImageBytes = 50 * 1024 * 1024

    nonisolated static let imageFolder: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("com.clangerror.ClangNotch/Clipboard", isDirectory: true)
    }()

    /// Pinned items outlive the app: their list and their images.
    nonisolated static let pinFolder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/ClangNotch/Clipboard", isDirectory: true)
    private nonisolated static var pinList: URL { pinFolder.appendingPathComponent("pins.json") }

    struct SavedPin: Codable {
        let text: String
        let copiedAt: Date
        var files: [String]?
        /// A file name in `pinFolder`.
        var image: String?
        var imageType: String?
    }

    /// Saved pins with files that weren't there at the last load (a drive not mounted): written
    /// back as they were, or the next change to any pin would lose them.
    struct MissingPinFiles {
        /// Pins none of whose files were there: no row shows them.
        var pins: [SavedPin] = []
        /// Every path of a pin that shows only the files found, by its row.
        var paths: [ClipboardItem.ID: [String]] = [:]
    }

    private init() {
        if AppSettings.shared.enableClipboardHistory { start() }
    }

    // MARK: - Lifecycle

    func start() {
        guard timer == nil, !DemoMode.isActive else { return }
        lastChangeCount = pasteboard.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        loadPins()
    }

    /// Pins stay on disk and come back with the history.
    func stop() {
        timer?.invalidate()
        timer = nil
        items.filter { !$0.isPinned }.forEach(deleteImage)
        items = []
        pinLoad += 1
        pinsLoaded = false
        missingPinFiles = MissingPinFiles()
        savePending = false
    }

    func syncWithSettings() {
        if AppSettings.shared.enableClipboardHistory {
            start()
        } else {
            stop()
        }
    }

    /// Images from a previous run have no item any more; pinned ones live in `pinFolder`. Only
    /// for a copy that goes on running: another copy's history keeps its images there too.
    static func removeLeftoverImages() {
        try? FileManager.default.removeItem(at: imageFolder)
    }

    // MARK: - Polling

    private func poll() {
        let current = pasteboard.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current

        let types = pasteboard.types ?? []
        let typeStrings = types.map(\.rawValue)
        if typeStrings.contains("org.nspasteboard.TransientType") { return }
        // A password copied is still a copy: the orb says so, and the history leaves it out.
        if typeStrings.contains("org.nspasteboard.ConcealedType") {
            copied.send()
            return
        }

        // Only what the history can keep shows the orb, not an app's own format.
        let copiedAt = Date()
        if let item = readFiles(copiedAt: copiedAt) {
            add(item, remote: typeStrings.contains("com.apple.is-remote-clipboard"))
            return
        }
        let text = readText(copiedAt: copiedAt)
        let remote = typeStrings.contains("com.apple.is-remote-clipboard")
        if let type = [NSPasteboard.PasteboardType.png, .tiff].first(where: types.contains),
           text.map({ Self.onlyNamesPicture($0.text) }) ?? true,
           let data = pasteboard.data(forType: type), data.count <= maxImageBytes {
            // Decoding a large image took the notch's thread for a moment.
            Task.detached(priority: .userInitiated) {
                let image = Self.imageItem(data: data, type: type, copiedAt: copiedAt)
                await MainActor.run { [weak self] in
                    guard let self, self.timer != nil else {
                        if let file = image?.imageFile { try? FileManager.default.removeItem(at: file) }
                        return
                    }
                    if let item = image ?? text { self.add(item, remote: remote) }
                }
            }
            return
        }
        guard let text else { return }
        add(text, remote: remote)
    }

    private func add(_ item: ClipboardItem, remote: Bool) {
        let repeated = items.first.map { $0.text == item.text && $0.files == item.files && item.imageFile == nil } ?? false
        // Universal Clipboard can hand the same text over again every second: no copy here.
        if repeated, remote { return }
        copied.send()
        if repeated { return }
        // An image decoded off the main thread can land after a later copy.
        items.insert(item, at: items.firstIndex { $0.copiedAt < item.copiedAt } ?? items.count)
        if items.filter({ !$0.isPinned }).count > maxItems,
           let oldest = items.lastIndex(where: { !$0.isPinned }) {
            deleteImage(items[oldest])
            items.remove(at: oldest)
        }
    }

    /// Files first: Finder also puts their names on the pasteboard as text.
    private func readFiles(copiedAt: Date) -> ClipboardItem? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                                options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return nil }
        return ClipboardItem(text: Self.filesLabel(urls), copiedAt: copiedAt, kind: .files(urls))
    }

    private func readText(copiedAt: Date) -> ClipboardItem? {
        guard let text = pasteboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ClipboardItem(text: text, copiedAt: copiedAt)
    }

    /// A browser puts a copied picture's address beside it, some apps its file name. Any other text
    /// is the copy itself, and the picture only a rendering of it (a spreadsheet's cells).
    nonisolated static func onlyNamesPicture(_ text: String) -> Bool {
        let attachment = CharacterSet(charactersIn: "\u{FFFC}")
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines.union(attachment))
        if name.isEmpty { return true }
        guard name.rangeOfCharacter(from: .newlines.union(CharacterSet(charactersIn: "\t"))) == nil else { return false }
        if name.rangeOfCharacter(from: .whitespaces) == nil, let scheme = URL(string: name)?.scheme?.lowercased(),
           ["http", "https", "file", "data", "blob"].contains(scheme) { return true }
        return UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) ?? false
    }

    private nonisolated static func filesLabel(_ urls: [URL]) -> String {
        let names = urls.map(\.lastPathComponent)
        return names.count == 1 ? names[0] : L("\(names[0]) 외 \(names.count - 1)개", "\(names[0]) and \(names.count - 1) more")
    }

    private nonisolated static func imageItem(data: Data, type: NSPasteboard.PasteboardType, copiedAt: Date) -> ClipboardItem? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let size = pixelSize(source), let thumbnail = thumbnail(source) else { return nil }
        let folder = imageFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(UUID().uuidString + (type == .png ? ".png" : ".tiff"))
        guard (try? data.write(to: file)) != nil else { return nil }
        return ClipboardItem(text: imageLabel(size), copiedAt: copiedAt,
                             kind: .image(file: file, type: type, thumbnail: thumbnail))
    }

    private nonisolated static func imageLabel(_ size: CGSize) -> String {
        L("이미지 \(Int(size.width))×\(Int(size.height))", "Image \(Int(size.width))×\(Int(size.height))")
    }

    private nonisolated static func pixelSize(_ source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    /// At most 96 points a side, drawn at twice that for Retina; never decodes the whole image.
    private nonisolated static func thumbnail(_ source: CGImageSource) -> NSImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 192]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let pixels = CGSize(width: image.width, height: image.height)
        let scale = min(96 / max(pixels.width, pixels.height, 1), 1)
        return NSImage(cgImage: image, size: NSSize(width: max(1, pixels.width * scale), height: max(1, pixels.height * scale)))
    }

    private func deleteImage(_ item: ClipboardItem) {
        if let file = item.imageFile { try? FileManager.default.removeItem(at: file) }
    }

    // MARK: - Actions

    func copyToClipboard(_ item: ClipboardItem) {
        guard !DemoMode.isActive else { return }
        // An image whose file is gone leaves the pasteboard as it was.
        var image: Data?
        if let file = item.imageFile {
            guard let data = try? Data(contentsOf: file) else { return }
            image = data
        }
        pasteboard.clearContents()
        switch item.kind {
        case .text:
            pasteboard.setString(item.text, forType: .string)
        case .files(let urls):
            pasteboard.writeObjects(urls as [NSURL])
        case .image(_, let type, _):
            if let image { pasteboard.setData(image, forType: type) }
        }
        // So our own write doesn't appear as a new item.
        lastChangeCount = pasteboard.changeCount
    }

    func remove(_ item: ClipboardItem) {
        deleteImage(item)
        items.removeAll { $0.id == item.id }
        missingPinFiles.paths[item.id] = nil
        if item.isPinned { savePins() }
    }

    /// A pinned image moves to `pinFolder` and back to the cache when unpinned.
    func togglePin(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        var changed = items[index]
        changed.isPinned.toggle()
        if case .image(let file, let type, let thumbnail) = changed.kind {
            guard let moved = Self.move(file, to: changed.isPinned ? Self.pinFolder : Self.imageFolder) else { return }
            changed.kind = .image(file: moved, type: type, thumbnail: thumbnail)
        }
        items[index] = changed
        missingPinFiles.paths[item.id] = nil
        savePins()
    }

    // MARK: - Pins on disk

    private static func move(_ file: URL, to folder: URL) -> URL? {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = folder.appendingPathComponent(file.lastPathComponent)
        guard (try? files.moveItem(at: file, to: target)) != nil else { return nil }
        return target
    }

    private func savePins() {
        guard !DemoMode.isActive else { return }
        guard pinsLoaded else {
            savePending = true
            return
        }
        let pins = Self.savedPins(items, missing: missingPinFiles)
        let files = FileManager.default
        if pins.isEmpty {
            try? files.removeItem(at: Self.pinList)
            return
        }
        try? files.createDirectory(at: Self.pinFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(pins), (try? data.write(to: Self.pinList, options: .atomic)) != nil else { return }
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.pinList.path)
    }

    static func savedPins(_ items: [ClipboardItem], missing: MissingPinFiles) -> [SavedPin] {
        let shown = items.filter(\.isPinned).map { item -> SavedPin in
            var pin = SavedPin(text: item.text, copiedAt: item.copiedAt)
            switch item.kind {
            case .text: break
            case .files(let urls): pin.files = missing.paths[item.id] ?? urls.map(\.path)
            case .image(let file, let type, _):
                pin.image = file.lastPathComponent
                pin.imageType = type.rawValue
            }
            return pin
        }
        return (shown + missing.pins).sorted { $0.copiedAt > $1.copiedAt }
    }

    /// Off the main thread: each pinned image is read for its thumbnail.
    private func loadPins() {
        guard !DemoMode.isActive else { return }
        pinLoad += 1
        let load = pinLoad
        let started = Date()
        Task.detached(priority: .utility) {
            let (pins, missing) = Self.readPins(olderThan: started)
            await MainActor.run { [weak self] in
                guard let self, self.pinLoad == load else { return }
                self.items += pins
                self.missingPinFiles = missing
                self.pinsLoaded = true
                if self.savePending {
                    self.savePending = false
                    self.savePins()
                }
            }
        }
    }

    /// Images pinned since `olderThan` are not in the list yet and are left alone.
    private nonisolated static func readPins(olderThan started: Date) -> ([ClipboardItem], MissingPinFiles) {
        let files = FileManager.default
        var saved: [SavedPin] = []
        if let data = try? Data(contentsOf: pinList) {
            // A list that can't be read keeps its images: they may be all the user pinned.
            guard let list = try? JSONDecoder().decode([SavedPin].self, from: data) else { return ([], MissingPinFiles()) }
            saved = list
        }
        let kept = Set(saved.compactMap(\.image))
        // Images a pin no longer names (an unpin cut short by a quit).
        for name in (try? files.contentsOfDirectory(atPath: pinFolder.path)) ?? []
        where name != pinList.lastPathComponent && !kept.contains(name) {
            let file = pinFolder.appendingPathComponent(name)
            guard let created = (try? files.attributesOfItem(atPath: file.path))?[.creationDate] as? Date,
                  created < started else { continue }
            try? files.removeItem(at: file)
        }
        return restored(saved)
    }

    nonisolated static func restored(_ saved: [SavedPin]) -> ([ClipboardItem], MissingPinFiles) {
        let files = FileManager.default
        var missing = MissingPinFiles()
        let items = saved.compactMap { pin -> ClipboardItem? in
            if let name = pin.image, let type = pin.imageType {
                let file = pinFolder.appendingPathComponent(name)
                guard files.fileExists(atPath: file.path) else { return nil }
                let thumbnail = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { thumbnail($0) }
                    ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil) ?? NSImage()
                return ClipboardItem(text: pin.text, copiedAt: pin.copiedAt,
                                     kind: .image(file: file, type: NSPasteboard.PasteboardType(type), thumbnail: thumbnail), isPinned: true)
            }
            if let paths = pin.files {
                let urls = paths.map { URL(fileURLWithPath: $0) }.filter { files.fileExists(atPath: $0.path) }
                guard !urls.isEmpty else {
                    missing.pins.append(pin)
                    return nil
                }
                let item = ClipboardItem(text: filesLabel(urls), copiedAt: pin.copiedAt, kind: .files(urls), isPinned: true)
                if urls.count < paths.count { missing.paths[item.id] = paths }
                return item
            }
            return ClipboardItem(text: pin.text, copiedAt: pin.copiedAt, isPinned: true)
        }
        return (items, missing)
    }

    func clearUnpinned() {
        items.filter { !$0.isPinned }.forEach(deleteImage)
        items.removeAll { !$0.isPinned }
    }
}

// MARK: - Demo

extension ClipboardManager {
    func demoApply(_ items: [ClipboardItem]) {
        self.items = items
    }

    func demoAdd(_ item: ClipboardItem) {
        items.insert(item, at: 0)
    }
}
