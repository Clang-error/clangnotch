import AVKit
import SwiftUI

/// The images and videos with a prompt or an answer: one across the column, several in a row to
/// swipe. A tap opens an image full screen, or fetches a video from the Mac and plays it.
struct MediaStrip: View {
    let images: [String]
    let videos: [String]
    /// A prompt's, on the right as its bubble is.
    let trailing: Bool
    let link: MacLink
    let session: String
    @State private var shown: ShownImage?

    var body: some View {
        Group {
            if images.count + videos.count == 1 {
                tiles(height: nil)
                    .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { tiles(height: 150) }
                }
                .defaultScrollAnchor(trailing ? .trailing : .leading)
                .scrollClipDisabled()
            }
        }
        .fullScreenCover(item: $shown) { ImageViewer(shown: $0) }
    }

    @ViewBuilder
    private func tiles(height: CGFloat?) -> some View {
        ForEach(images, id: \.self) { path in
            ImageTile(path: path, height: height, trailing: trailing, load: { await link.image(session, path: path) }) {
                shown = $0
            }
        }
        ForEach(videos, id: \.self) { path in
            VideoTile(path: path, height: height, trailing: trailing, link: link, session: session)
        }
    }
}

struct ShownImage: Identifiable {
    let path: String
    let image: UIImage
    var id: String { path }
}

enum MediaName {
    /// The file's name; nil for an image pasted into a prompt (`#<line>.<n>`), which has none.
    static func of(_ path: String) -> String? {
        path.hasPrefix("#") ? nil : (path as NSString).lastPathComponent
    }
}

/// The tile's frame: the picture as wide as it is up to `tallest` in a row of one, a grey
/// stand-in until it comes, and the name under it.
private struct MediaTile<Overlay: View>: View {
    let picture: UIImage?
    let height: CGFloat?
    let trailing: Bool
    let name: String?
    /// No spinner then: the symbol, if any, in the grey.
    let failed: Bool
    let failedSymbol: String?
    @ViewBuilder let overlay: () -> Overlay

    static var tallest: CGFloat { 300 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: trailing ? .trailing : .leading, spacing: 4) {
            Group {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFit()
                        .frame(maxHeight: height ?? Self.tallest)
                } else {
                    shape.fill(Color.primary.opacity(0.06))
                        .overlay {
                            if failed {
                                if let failedSymbol { Image(systemName: failedSymbol).foregroundStyle(.tertiary) }
                            } else {
                                ProgressView()
                            }
                        }
                        .frame(width: height.map { $0 * 1.4 }, height: height ?? 160)
                }
            }
            .overlay(content: overlay)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
            .frame(height: height)
            if let name {
                Text(name)
                    .supportText()
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: height.map { _ in 220 }, alignment: trailing ? .trailing : .leading)
            }
        }
    }
}

private struct ImageTile: View {
    let path: String
    let height: CGFloat?
    let trailing: Bool
    let load: () async -> UIImage?
    let open: (ShownImage) -> Void
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Button {
            if let image { open(ShownImage(path: path, image: image)) }
        } label: {
            MediaTile(picture: image, height: height, trailing: trailing, name: MediaName.of(path),
                      failed: failed, failedSymbol: "photo") { EmptyView() }
        }
        .buttonStyle(.plain)
        .task(id: path) {
            image = await load()
            failed = image == nil
        }
    }
}

/// A frame of the video with a play mark; a tap has the Mac send its phone-sized copy, then plays it.
private struct VideoTile: View {
    let path: String
    let height: CGFloat?
    let trailing: Bool
    let link: MacLink
    let session: String
    @State private var poster: UIImage?
    @State private var fetching = false
    @State private var failed = false
    @State private var playing: PlayingVideo?

    var body: some View {
        Button(action: play) {
            // The play mark stands in the grey until the frame comes, or if it never does.
            MediaTile(picture: poster, height: height, trailing: trailing, name: MediaName.of(path),
                      failed: true, failedSymbol: nil) {
                ZStack {
                    Circle().fill(Color.black.opacity(0.45)).frame(width: 48, height: 48)
                    if fetching {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: failed ? "exclamationmark.triangle.fill" : "play.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(fetching)
        .task(id: path) {
            poster = await link.poster(session, path: path)
        }
        .fullScreenCover(item: $playing) { VideoScreen(video: $0) }
    }

    private func play() {
        fetching = true
        failed = false
        Task {
            let file = await link.video(session, path: path)
            fetching = false
            if let file {
                playing = PlayingVideo(file: file, name: MediaName.of(path) ?? "")
            } else {
                failed = true
            }
        }
    }
}

private struct PlayingVideo: Identifiable {
    let file: URL
    let name: String
    var id: URL { file }
}

private struct VideoScreen: View {
    let video: PlayingVideo
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer

    init(video: PlayingVideo) {
        self.video = video
        _player = State(initialValue: AVPlayer(url: video.file))
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(video.name)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 36, height: 36).touchArea()
                }
                .accessibilityLabel(L("닫기", "Close"))
                .glassCapsule()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            VideoPlayer(player: player)
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .onAppear {
            // Heard with the ring switch off, as a video the person chose to play.
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            player.play()
        }
        .onDisappear { player.pause() }
    }
}

/// One image on black: pinch zooms where the fingers are, a zoomed image pans, double tap
/// zooms in there or back to fit.
private struct ImageViewer: View {
    let shown: ShownImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            ZoomableImage(image: shown.image)
                .ignoresSafeArea()
            HStack {
                Text(MediaName.of(shown.path) ?? L("붙인 사진", "Pasted image"))
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 36, height: 36).touchArea()
                }
                .accessibilityLabel(L("닫기", "Close"))
                .glassCapsule()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomingImageView { ZoomingImageView(image: image) }
    func updateUIView(_ view: ZoomingImageView, context: Context) {}
}

private final class ZoomingImageView: UIScrollView, UIScrollViewDelegate {
    private let imageView: UIImageView
    private var fittedTo: CGSize = .zero

    init(image: UIImage) {
        imageView = UIImageView(image: image)
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != fittedTo, bounds.width > 0, bounds.height > 0 {
            fittedTo = bounds.size
            zoomScale = 1
            let size = imageView.image?.size ?? .zero
            let fit = min(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
            imageView.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
            contentSize = imageView.frame.size
        }
        centre()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    /// The fitted image sits in the middle while it is smaller than the screen.
    private func centre() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard zoomScale == minimumZoomScale else {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let point = tap.location(in: imageView)
        let span = CGSize(width: bounds.width / 3, height: bounds.height / 3)
        zoom(to: CGRect(x: point.x - span.width / 2, y: point.y - span.height / 2,
                        width: span.width, height: span.height), animated: true)
    }
}

