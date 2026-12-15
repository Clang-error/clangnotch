import AppKit

@main
struct NowPlayingChecks {
    static func track(_ title: String, app: String = "com.apple.Music", playing: Bool = true) -> NowPlaying {
        NowPlaying(title: title, artist: "Artist", bundleID: app, appName: nil, isPlaying: playing, artwork: nil)
    }

    /// Two Safari tabs both playing, each reporting every 5 s (recorded 2026-12-09).
    static func holdChecks(_ t0: Date) {
        let safari = "com.apple.Safari"
        let bgm = track("BGM", app: safari), song = track("Checkpoint 2", app: safari)
        var hold = NowPlayingHold()
        var shown: NowPlaying? = nil
        func read(_ reading: NowPlaying, at seconds: Double) {
            if hold.shows(reading, over: shown, now: t0.addingTimeInterval(seconds)) { shown = reading }
        }
        read(bgm, at: 0)
        read(song, at: 1)
        precondition(shown?.key == song.key, "a new track takes over at once")
        var changes = 0
        for step in 0..<60 {
            let before = shown?.key
            read(step % 2 == 0 ? bgm : song, at: 2.5 + Double(step) * 2.5)
            if shown?.key != before { changes += 1 }
        }
        precondition(changes == 0, "two tabs taking turns switched the notch \(changes) times")

        read(track("Checkpoint 2", app: safari, playing: false), at: 200)
        read(bgm, at: 202)
        precondition(shown?.key == bgm.key, "the other tab shows once the shown one pauses")

        read(bgm, at: 300)
        read(track("Dream island", app: safari, playing: false), at: 301)
        precondition(shown?.key == bgm.key, "a paused tab doesn't push out one that plays")
        if let r = hold.release(over: shown, now: t0.addingTimeInterval(305)) { shown = r }
        precondition(shown?.key == bgm.key, "the held tab waits while the shown one may still report")
        if let r = hold.release(over: shown, now: t0.addingTimeInterval(309)) { shown = r }
        precondition(shown?.key == track("Dream island", app: safari).key && shown?.isPlaying == false,
                     "the shown tab closed without a pause: the held one shows once it has gone quiet")

        let next = track("Next song", app: safari)
        read(song, at: 400)
        read(bgm, at: 402)
        read(song, at: 405)
        read(next, at: 406)
        precondition(shown?.key == next.key, "a tab's next track shows at once")
        read(bgm, at: 407)
        precondition(shown?.key == next.key, "and the other tab still waits")
    }

    static func main() {
        let t0 = Date()
        var p = NowPlayingCardPolicy()
        precondition(p.change(from: nil, to: track("A")) == .nothing, "the first reading seeds and drops nothing")

        let b = track("B")
        guard case .started(let keyB) = p.change(from: track("A"), to: b) else { preconditionFailure("a new track starts") }
        precondition(p.allowsCard(for: b, key: keyB, frontmostBundleID: nil, now: t0), "a new track drops a card")
        p.cardShown(for: b, at: t0)

        precondition(p.change(from: b, to: track("B", playing: false)) == .sameTrack, "pausing is the same track")
        guard case .started(let again) = p.change(from: track("B", playing: false), to: b) else { preconditionFailure("playing again starts") }
        precondition(!p.allowsCard(for: b, key: again, frontmostBundleID: nil, now: t0.addingTimeInterval(120)),
                     "the same track doesn't drop again within 10 minutes")
        precondition(p.allowsCard(for: b, key: again, frontmostBundleID: nil, now: t0.addingTimeInterval(11 * 60)),
                     "after 10 minutes it may")

        let c = track("C")
        precondition(p.allowsCard(for: c, key: c.key, frontmostBundleID: nil, now: t0.addingTimeInterval(5)),
                     "the next track in the same app drops a card even 5 s later")
        p.cardShown(for: c, at: t0.addingTimeInterval(5))
        precondition(p.allowsCard(for: b, key: b.key, frontmostBundleID: nil, now: t0.addingTimeInterval(8)),
                     "going back to the previous track drops a card")
        p.cardShown(for: b, at: t0.addingTimeInterval(8))
        let d = track("D")
        precondition(p.wouldAllowCard(for: d, key: d.key, frontmostBundleID: nil, now: t0.addingTimeInterval(9))
                     && p.wouldAllowCard(for: d, key: d.key, frontmostBundleID: nil, now: t0.addingTimeInterval(9)),
                     "asking ahead doesn't use the card up")
        precondition(!p.wouldAllowCard(for: d, key: d.key, frontmostBundleID: "com.apple.Music", now: t0.addingTimeInterval(9)),
                     "asking ahead sees the app in front")
        let other = track("Clip", app: "com.google.Chrome")
        precondition(!p.allowsCard(for: other, key: other.key, frontmostBundleID: nil, now: t0.addingTimeInterval(12)),
                     "another app within 20 s of the last card drops nothing")

        var q = NowPlayingCardPolicy()
        _ = q.change(from: nil, to: track("X"))
        let safari = track("Video", app: "com.apple.Safari")
        precondition(!q.allowsCard(for: safari, key: safari.key, frontmostBundleID: "com.apple.Safari", now: t0),
                     "not while the playing app is in front")

        precondition(!q.allowsCard(for: track("Y"), key: track("Z").key, frontmostBundleID: nil, now: t0),
                     "a key that no longer plays drops nothing")

        // Two sources taking turns every 3 s for 5 minutes: at most one card each.
        var r = NowPlayingCardPolicy()
        var old: NowPlaying? = nil
        _ = r.change(from: nil, to: track("seed"))
        old = track("seed")
        var cards = 0
        for step in 0..<100 {
            let now = t0.addingTimeInterval(Double(step) * 3)
            let new = step % 2 == 0 ? track("Song", app: "com.apple.Music") : track("Clip", app: "com.google.Chrome")
            if case .started(let key) = r.change(from: old, to: new),
               r.allowsCard(for: new, key: key, frontmostBundleID: nil, now: now.addingTimeInterval(1.2)) {
                r.cardShown(for: new, at: now.addingTimeInterval(1.2))
                cards += 1
            }
            old = new
        }
        precondition(cards <= 2, "alternating sources dropped \(cards) cards")

        holdChecks(t0)

        r.restart()
        precondition(r.change(from: nil, to: track("Other")) == .nothing, "a restart's first reading drops nothing")
        let picture = NSImage(size: NSSize(width: 1, height: 1))
        var withArt = track("Song"); withArt.artwork = picture
        precondition(track("Song", playing: false).keepingArtwork(of: withArt).artwork === picture,
                     "a reading of the same track without artwork keeps the picture")
        precondition(track("Next song").keepingArtwork(of: withArt).artwork == nil,
                     "another track doesn't inherit the picture")
        var fresh = track("Next song"); fresh.artwork = NSImage(size: NSSize(width: 2, height: 2))
        precondition(fresh.keepingArtwork(of: withArt).artwork === fresh.artwork, "its own artwork wins")

        var store = NowPlayingArtworkStore()
        withArt.accent = .systemPurple
        precondition(store.filling(withArt).artwork === picture, "a reading with artwork passes through")
        precondition(store.filling(track("Next song")).artwork == nil, "a track never seen with a picture has none")
        let back = store.filling(track("Song", playing: false))
        precondition(back.artwork === picture && back.accent == NSColor.systemPurple, "the track comes back with its picture")
        precondition(store.filling(track("Song", app: "com.apple.Safari")).artwork == nil, "the same title in another app is another track")
        var newer = track("Song"); newer.artwork = NSImage(size: NSSize(width: 3, height: 3))
        _ = store.filling(newer)
        precondition(store.filling(track("Song")).artwork === newer.artwork, "the newest picture replaces the one kept")
        for index in 0..<NowPlayingArtworkStore.limit {
            var other = track("Track \(index)"); other.artwork = NSImage(size: NSSize(width: 1, height: 1))
            _ = store.filling(other)
        }
        precondition(store.filling(track("Song")).artwork == nil, "only the last \(NowPlayingArtworkStore.limit) tracks are kept")
        precondition(store.filling(track("Track 0")).artwork != nil, "the oldest of those is still there")
        print("PASS: now playing card policy (seed, once per track, 20 s gap, app in front, alternating sources, artwork per track and for a track that comes back)")
    }
}
