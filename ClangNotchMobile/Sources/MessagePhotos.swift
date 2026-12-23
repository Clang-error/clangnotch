import ImageIO
import PhotosUI
import SwiftUI

/// The photos that go with a message, over its words, each with its own ✕.
struct PhotoStrip: View {
    let photos: [PromptDraft.Photo]
    var remove: ((UUID) -> Void)?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(photos) { photo in
                    Thumbnail(data: photo.data)
                        .overlay(alignment: .topTrailing) {
                            if let remove {
                                Button { remove(photo.id) } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.6))
                                        .font(.title3)
                                        .frame(width: 32, height: 32)
                                        .frame(width: 44, height: 44, alignment: .topTrailing)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("사진 빼기", "Remove Photo"))
                            }
                        }
                }
            }
        }
    }

    private struct Thumbnail: View {
        let data: Data
        @State private var image: UIImage?

        var body: some View {
            Color.primary.opacity(0.08)
                .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .task { image = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 216, height: 216)) }
        }
    }
}

/// Picks photos for a session's message, no more than still fit.
struct PicksPhotos: ViewModifier {
    let link: MacLink
    let session: String
    @Binding var showing: Bool
    /// Some couldn't be read.
    let failed: () -> Void
    @State private var picked: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $showing, selection: $picked, maxSelectionCount: max(1, MobilePhoto.most - link.draft(session).photos.count),
                          selectionBehavior: .ordered, matching: .images)
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                Task {
                    var photos: [PromptDraft.Photo] = []
                    for item in items {
                        guard let data = try? await item.loadTransferable(type: Data.self), let photo = await PromptDraft.Photo.fitting(data) else { continue }
                        photos.append(photo)
                    }
                    link.attach(photos, to: session)
                    if photos.count < items.count { failed() }
                }
            }
    }
}

extension PromptDraft.Photo {
    /// As large as the agents look at, without where and when it was taken.
    static func fitting(_ data: Data) async -> PromptDraft.Photo? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 2000]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let size = CGSize(width: image.width, height: image.height)
            // On white: JPEG has no alpha.
            let flat = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
            }
            for quality in [0.85, 0.7, 0.5] {
                if let jpeg = flat.jpegData(compressionQuality: quality), jpeg.count <= MobilePhoto.maxBytes { return .init(data: jpeg) }
            }
            return nil
        }.value
    }

    static func pasted() async -> [PromptDraft.Photo] {
        var photos: [PromptDraft.Photo] = []
        for image in UIPasteboard.general.images ?? [] {
            if let data = image.pngData(), let photo = await fitting(data) { photos.append(photo) }
        }
        return photos
    }
}
