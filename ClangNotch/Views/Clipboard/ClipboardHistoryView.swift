import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The list on the left, the picked item's preview on the right. Clicking a row copies it again
/// and shows it on the right.
struct ClipboardHistoryView: View {
    @ObservedObject var manager: ClipboardManager
    @Environment(\.notchTabCompact) private var compact

    @State private var pickedID: UUID?
    @State private var copiedID: UUID?
    @State private var copiedResetTask: Task<Void, Never>?

    /// Pinned first, each part newest first.
    private var orderedItems: [ClipboardItem] {
        manager.items.filter(\.isPinned) + manager.items.filter { !$0.isPinned }
    }

    /// The row last clicked, else the newest.
    private var picked: ClipboardItem? {
        orderedItems.first { $0.id == pickedID } ?? orderedItems.first { !$0.isPinned } ?? orderedItems.first
    }

    var body: some View {
        Group {
            if manager.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 22, weight: .light))
                        .foregroundColor(NotchPalette.ink.opacity(0.3))
                    Text(L("클립보드 기록 없음", "No clipboard history yet"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 10) {
                    list
                        .frame(width: 282)
                    if let picked {
                        ClipboardPreview(item: picked, copied: copiedID == picked.id, manager: manager)
                    }
                }
            }
        }
        .padding(.horizontal, 1)
        .padding(.top, 4)
        .padding(.bottom, compact ? 8 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 0.5)
            ScrollView(.vertical) {
                VStack(spacing: 3) {
                    ForEach(orderedItems) { item in
                        ClipboardRow(item: item, picked: item.id == picked?.id, manager: manager) {
                            manager.copyToClipboard(item)
                            pickedID = item.id
                            showCopied(item.id)
                        }
                    }
                }
                .padding(5)
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: manager.items)
            }
            .scrollIndicators(.never)
            .notchTabScroll()
        }
        .notchTile()
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(L("클립보드", "Clipboard"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
            Text(L("\(manager.items.count)개", "\(manager.items.count)"))
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundColor(NotchPalette.ink.opacity(0.64))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 1)
                .background(NotchPalette.ink.opacity(0.11), in: Capsule())
            Spacer(minLength: 0)
            if manager.items.contains(where: { !$0.isPinned }) {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { manager.clearUnpinned() }
                } label: {
                    Text(manager.items.contains(where: \.isPinned) ? L("고정 빼고 지우기", "Clear unpinned") : L("모두 지우기", "Clear all"))
                        .font(.system(size: 10.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.64))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 9)
    }

    private func showCopied(_ id: UUID) {
        copiedResetTask?.cancel()
        copiedID = id
        copiedResetTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            copiedID = nil
        }
    }
}

private struct ClipboardRow: View {
    let item: ClipboardItem
    let picked: Bool
    let manager: ClipboardManager
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                ClipboardIcon(item: item, size: 24, cornerRadius: 6)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(item.text)
                        .font(item.kind == .text ? .system(size: 11.5, weight: .medium, design: .monospaced)
                                                 : .system(size: 11.5, weight: .medium))
                        .foregroundColor(NotchPalette.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(item.isPinned ? L("고정됨", "Pinned") : clipboardTime(item.copiedAt))
                        .font(.system(size: 10))
                        .foregroundColor(NotchPalette.ink.opacity(0.44))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                if picked {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(NotchPalette.ink.opacity(0.22), lineWidth: 0.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(NotchPressButtonStyle())
        // Laid over the row, not nested in its button, so pin and delete never also copy the item.
        .overlay(alignment: .trailing) {
            if hovering && !picked {
                HStack(spacing: 4) {
                    miniButton(item.isPinned ? L("고정 해제", "Unpin") : L("고정", "Pin")) { manager.togglePin(item) }
                    miniButton(L("지우기", "Delete")) { manager.remove(item) }
                }
                .padding(.trailing, 9)
            }
        }
        .onHover { hovering = $0 }
    }

    private var background: Color {
        if picked { return NotchPalette.ink.opacity(0.15) }
        if hovering { return NotchPalette.ink.opacity(0.08) }
        return NotchPalette.ink.opacity(item.isPinned ? 0.06 : 0)
    }

    private func miniButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.88))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(NotchPalette.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPressButtonStyle())
    }
}

/// The right side: what the picked item holds, large, and its pin and delete.
private struct ClipboardPreview: View {
    let item: ClipboardItem
    let copied: Bool
    let manager: ClipboardManager
    @Environment(\.notchTabCompact) private var compact

    /// The picked picture at preview size, read from its file (the row's thumbnail is 96 px).
    @State private var image: NSImage?

    private var kindName: String {
        switch item.kind {
        case .text: L("텍스트", "Text")
        case .files: L("파일", "File")
        case .image: L("이미지", "Image")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            HStack {
                Text(L("미리보기", "Preview"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.44))
                Spacer(minLength: 0)
                if copied {
                    Label(L("복사됨", "Copied"), systemImage: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.green.opacity(0.34), lineWidth: 0.5))
                        .transition(.opacity)
                }
            }
            .frame(height: 18)
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .notchWell()
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.isPinned ? L("고정됨 · \(kindName)", "Pinned · \(kindName)")
                                   : "\(clipboardTime(item.copiedAt)) · \(kindName)")
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.44))
            }
            HStack(spacing: 7) {
                action(item.isPinned ? L("고정 해제", "Unpin") : L("고정", "Pin")) { manager.togglePin(item) }
                action(L("지우기", "Delete")) { manager.remove(item) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .notchTile()
        .animation(.smooth(duration: 0.2), value: copied)
        .task(id: item.id) {
            image = nil
            guard let file = item.pictureFile else { return }
            image = await Task.detached(priority: .userInitiated) { downsampledPicture(file, maxPixels: 640) }.value
        }
    }

    @ViewBuilder
    private var stage: some View {
        switch item.kind {
        case .image:
            if let image = image ?? item.thumbnail {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .padding(10)
            }
        case .text:
            ScrollView(.vertical) {
                Text(item.text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(NotchPalette.ink.opacity(0.88))
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
                    .padding(11)
            }
            .scrollIndicators(.never)
        case .files(let urls):
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .padding(10)
            } else {
                fileIcons(urls)
            }
        }
    }

    private func fileIcons(_ urls: [URL]) -> some View {
        VStack(spacing: 8) {
            ClipboardIcon(item: item, size: compact ? 40 : 56, cornerRadius: 0)
            if urls.count > 1 {
                Text(L("파일 \(urls.count)개", "\(urls.count) files"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.6))
            }
        }
    }

    private func action(_ title: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.9))
                .frame(maxWidth: .infinity)
                .frame(height: 29)
                .background(NotchPalette.ink.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(NotchPalette.ink.opacity(0.12), lineWidth: 0.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPressButtonStyle())
    }
}

/// A row's or the preview's icon: the picture's thumbnail (a copied picture file's too), a file's
/// icon, or a symbol for text.
private struct ClipboardIcon: View {
    let item: ClipboardItem
    let size: CGFloat
    let cornerRadius: CGFloat

    @State private var picture: NSImage?

    var body: some View {
        Group {
            if let thumbnail = picture ?? item.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: picture != nil || item.imageFile != nil ? .fill : .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                Image(systemName: item.isPinned ? "pin" : "text.alignleft")
                    .font(.system(size: size * 0.45, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.85))
                    .frame(width: size, height: size)
                    .background(NotchPalette.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        }
        .task(id: item.id) {
            // An image item already carries its thumbnail; a picture file only has its icon.
            guard item.imageFile == nil, let file = item.pictureFile else { return }
            picture = await Task.detached(priority: .utility) { downsampledPicture(file, maxPixels: 96) }.value
        }
    }
}

private extension ClipboardItem {
    /// The picture to preview: an image item's file, or a single copied picture file.
    var pictureFile: URL? {
        if let imageFile { return imageFile }
        guard let urls = files, urls.count == 1,
              UTType(filenameExtension: urls[0].pathExtension)?.conforms(to: .image) == true else { return nil }
        return urls[0]
    }
}

/// Decoded at most `maxPixels` on its long side, at 2x.
private func downsampledPicture(_ file: URL, maxPixels: Int) -> NSImage? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: maxPixels,
          ] as CFDictionary)
    else { return nil }
    return NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
}

private func clipboardTime(_ date: Date) -> String {
    let seconds = Int(-date.timeIntervalSinceNow)
    if seconds < 60 { return L("방금", "now") }
    if seconds < 3600 { return L("\(seconds / 60)분 전", "\(seconds / 60)m ago") }
    return L("\(seconds / 3600)시간 전", "\(seconds / 3600)h ago")
}
