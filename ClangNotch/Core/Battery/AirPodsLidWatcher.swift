import CoreBluetooth
import IOBluetooth

/// Reads the BLE "proximity" advertisement (Apple type 0x07) of an open AirPods case. The Mac
/// hands our own pairs' frames over with their last 16 bytes decrypted, a stranger's as sent.
/// Scanning nonstop measured about 4.5% of a core, so it runs in windows (`cycle`).
@MainActor
final class AirPodsLidWatcher: NSObject, CBCentralManagerDelegate {
    static let shared = AirPodsLidWatcher()

    private override init() {
        super.init()
        // A pair proven before this launch is taken to be around until an hour shows otherwise.
        heard = owners.mapValues { _ in Date() }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let settings = AppSettings.shared
                let enabled = settings.enableAirPodsDropdown && settings.enableBattery
                guard enabled != AirPodsLidWatcher.shared.lastEnabled else { return }
                AirPodsLidWatcher.shared.lastEnabled = enabled
                AirPodsLidWatcher.shared.reevaluate()
                if !enabled { AirPodsDropdown.shared.dismiss() }
            }
        }
    }
    private var lastEnabled = true

    private struct Paired { let address: String; let productID: UInt16 }

    private var central: CBCentralManager?
    private var candidates: [Paired] = []
    private var scanning = false
    private var cycleWork: DispatchWorkItem?
    private static let scanSeconds: TimeInterval = 1
    private static let pauseSeconds: TimeInterval = 2
    private let queue = DispatchQueue(label: "AirPodsLidWatcher", qos: .utility)

    /// Kept per peripheral, not per pair: another pair of our model passes the fingerprint, and
    /// its frames mixed into ours turned a lid we had just shut back into an open one.
    private struct Sighting {
        let address: String
        var at: Date
        var lidShut = false
        /// Buds in an ear; 1 for a Max on a head.
        var inEar: Int
        /// Buds out of the case.
        var out = 0
        var leftIn = false
        var rightIn = false
        var openSeenAt: Date?
        /// Most buds in the ears since the lid last moved or a bud left or went back into the case.
        var wornPeak = 0
    }
    private var sightings: [UUID: Sighting] = [:]

    /// The peripheral proven to be each pair, by address. A stranger's identifier changes with
    /// its address.
    private var owners: [String: UUID] = (UserDefaults.standard.dictionary(forKey: AirPodsLidWatcher.ownersKey)
        as? [String: String] ?? [:]).compactMapValues(UUID.init)
    private static let ownersKey = "airPodsPeripheralIDs"
    /// When each pair's tail last read as ours, by address. Kept across launches, so a stranger
    /// can't pass by fingerprint before our pair first speaks.
    private var readAt: [String: Date] = UserDefaults.standard.dictionary(forKey: AirPodsLidWatcher.readAtKey)
        as? [String: Date] ?? [:]
    private static let readAtKey = "airPodsTailReadAt"
    private var readSavedAt = Date.distantPast
    /// A pair that hasn't read for this long is told by fingerprint again: should the Mac stop
    /// decrypting its frames, the card would otherwise never drop for it.
    private static let readLapse: TimeInterval = 7 * 86400
    private var heard: [String: Date] = [:]
    /// An opening with the connection right behind it proves the peripheral.
    private var openings: [UUID: (address: String, at: Date)] = [:]
    private var connections: [String: Date] = [:]
    /// Max last known off the head, for a frame from a peripheral with no sighting of its own.
    private var takenOff: Set<String> = []

    /// Ours read -51…-78 at the desk; another Pro 2 in the room read -92…-104.
    private static let nearRSSI = -82

    private var slow = false
    private static let slowPauseSeconds: TimeInterval = 9

    func reevaluate() {
        guard AppPermissions.bluetoothAnswered else { return }
        let settings = AppSettings.shared
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).compactMap { device -> Paired? in
            guard let address = device.addressString else { return nil }
            let productID = unsafeBitCast(device, to: BTBatteryDevice.self).productID
            return AirPodsArt.kind(for: productID) != nil ? Paired(address: address, productID: productID) : nil
        }
        let enabled = settings.enableAirPodsDropdown && settings.enableBattery && !DemoMode.isActive
        candidates = enabled ? paired : []
        // Keep listening until every one of our AirPods is connected and fully worn. Only a proven
        // peripheral's word counts: a stranger's worn pair would stop the scan for ours.
        let connected = Set((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .filter { $0.isConnected() }.compactMap(\.addressString))
        let needsScan = enabled && paired.contains { p in
            guard connected.contains(p.address) else { return true }
            guard AirPodsArt.kind(for: p.productID) == .headphones else { return said(p.address)?.inEar != 2 }
            // Only the scan sees a Max coming off, which matters while its card stays up.
            return said(p.address)?.inEar != 1 || !settings.airPodsDropdownAutoHide
        }
        if candidates.isEmpty {
            stop()
            return
        }
        // Fully worn, the scan slows but never stops: stopped, a bud going back into the case went
        // unseen and the next opening dropped no card.
        let wasSlow = slow
        slow = !needsScan
        if wasSlow, !slow, !scanning {
            cycleWork?.cancel()
            cycleWork = nil
        }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: queue)
        } else {
            cycle()
        }
    }

    private func stop() {
        cycleWork?.cancel()
        cycleWork = nil
        if scanning { central?.stopScan() }
        scanning = false
    }

    /// Nonstop while a case of ours stands open and just after one connects, so the lid shutting
    /// or a Max going on shows within a frame instead of the next 1 s window.
    private var listensNonstop: Bool {
        if Self.traceAll { return true }
        if let at = lastConnection, Date().timeIntervalSince(at) < 15 { return true }
        guard let at = lastOpening, Date().timeIntervalSince(at) < 60 else { return false }
        return sightings.values.contains { !$0.lidShut && Date().timeIntervalSince($0.at) < 4 }
    }
    private var lastOpening: Date?

    /// An opening case sends frames fast for several seconds, so a 2 s gap still catches it
    /// (2 s on / 8 s off missed openings).
    private func cycle() {
        guard let central, central.state == .poweredOn, !candidates.isEmpty, cycleWork == nil else { return }
        // Without duplicates a scan reports our pair once (both buds share one peripheral), so
        // a nonstop scan has to allow them.
        let nonstop = listensNonstop
        central.scanForPeripherals(withServices: nil,
                                   options: nonstop ? [CBCentralManagerScanOptionAllowDuplicatesKey: true] : nil)
        scanning = true
        let pause = DispatchWorkItem { [weak self] in
            guard let self, self.scanning else { return }
            if self.listensNonstop {
                self.cycleWork = nil
                self.cycle()
                return
            }
            central.stopScan()
            self.scanning = false
            let resume = DispatchWorkItem { [weak self] in self?.cycleWork = nil; self?.cycle() }
            self.cycleWork = resume
            DispatchQueue.main.asyncAfter(deadline: .now() + (self.slow ? Self.slowPauseSeconds : Self.pauseSeconds),
                                          execute: resume)
        }
        cycleWork = pause
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scanSeconds, execute: pause)
    }

    // MARK: - CBCentralManagerDelegate

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let on = central.state == .poweredOn
        DispatchQueue.main.async { MainActor.assumeIsolated { on ? self.cycle() : self.stop() } }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi: NSNumber) {
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              data.count >= 11, data[0] == 0x4C, data[1] == 0x00, data[2] == 0x07,
              rssi.intValue >= Self.nearRSSI, rssi.intValue < 0 else { return }
        let bytes = [UInt8](data)
        let id = peripheral.identifier
        DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(bytes, from: id) } }
    }

    // MARK: - Matching

    private func handle(_ b: [UInt8], from id: UUID) {
        let model = UInt16(b[5]) | UInt16(b[6]) << 8
        if AirPodsArt.kind(for: model) == .headphones {
            handleHeadphones(b, model: model, from: id)
            return
        }
        let left = Int(b[8] >> 4), right = Int(b[8] & 0x0F), caseTenths = Int(b[9] & 0x0F)
        // The proven peripheral needs no fingerprint: its levels may have moved since
        // BatteryManager last read them.
        let fits: (Paired) -> Bool = { $0.productID == model && self.matches($0.address, left, right, caseTenths) }
        let (read, guessed) = claim(b, model: model, from: id)
        guard let ours = read
                ?? guessed.first(where: { owners[$0.address] == id })
                ?? guessed.first(where: { proven($0.address) == nil && fits($0) })
                ?? guessed.first(where: fits)
        else { return }

        // b[10] bit 3: lid shut (32/33 open → 3B/3C shut). b[7] 0x02: some bud is in an ear.
        let address = ours.address
        // b[7] 0x20 clear: the left bud speaks, and its level is the high nibble of b[8].
        let leftSpeaking = b[7] & 0x20 == 0
        // Which buds are out of the case comes from the charging flags in b[9]'s high nibble, from
        // the sender's side: 0x2 it is charging, 0x1 the other is. A bud out of the case while
        // some bud is in an ear counts as in.
        // With a bud out and the lid shut, the case is out of the buds' reach: the case level
        // nibble reads 0xF, the charging flags say nothing (8F) and the lid bit stays clear. Each
        // bud's own ear bits are still right then: 0x02 it is in an ear, 0x08 the other is.
        let caseOutOfReach = b[9] & 0x0F == 0x0F
        let anyInEar = b[7] & 0x02 != 0
        let flags = b[9] >> 4
        // A bud speaking while the case is out of reach is out of it; the other is out if it is
        // in an ear, else taken to be in the case.
        let thisOut = caseOutOfReach ? true : flags & 0x2 == 0
        let otherOut = caseOutOfReach ? b[7] & 0x08 != 0 : flags & 0x1 == 0
        let leftTenths = leftSpeaking ? Int(b[8] >> 4) : Int(b[8] & 0x0F)
        let rightTenths = leftSpeaking ? Int(b[8] & 0x0F) : Int(b[8] >> 4)
        // With the case out of reach a bud left in it can't be heard: its level reads F. 0x20 still
        // orders the levels then, but doesn't say which bud sends, so a lone F names the bud in
        // the case.
        let unheard = caseOutOfReach && (leftTenths == 0xF) != (rightTenths == 0xF)
        let leftOut = unheard ? leftTenths != 0xF : leftSpeaking ? thisOut : otherOut
        let rightOut = unheard ? rightTenths != 0xF : leftSpeaking ? otherOut : thisOut
        let now = Date()
        if let read { routes[read.address] = (Array(b[17...19]), now) }
        let before = sightings[id]
        // A frame after 10 s of silence is a fresh opening even if the closing frames were missed.
        let silent = before.map { now.timeIntervalSince($0.at) > 10 } ?? true
        let wasShut = silent ? true : before?.lidShut ?? true
        let outNow = (leftOut ? 1 : 0) + (rightOut ? 1 : 0)
        // With a bud out, only frames whose lid byte reads 3x/5x carry the lid: the bud in the case
        // sends 1x, with no lid in it, and keeps sending for a few seconds after the lid shuts.
        // 8F also lingers 1–2 s after an opening, so it only means shut 3 s past the last open
        // frame. With both buds out no bud is in the case to reach it: 8F with the lid open, so
        // the lid stays as last known.
        let carriesLid = outNow == 0 || b[10] & 0x60 != 0
        let openSeenAt = carriesLid && b[10] & 0x08 == 0 ? now : silent ? nil : before?.openSeenAt
        let lidShut: Bool
        if carriesLid {
            lidShut = b[10] & 0x08 != 0
        } else if caseOutOfReach && outNow < 2 {
            lidShut = openSeenAt.map { now.timeIntervalSince($0) >= 3 } ?? true || wasShut
        } else {
            // No word on the lid: as it was, and after a silence taken as shut.
            lidShut = wasShut
        }
        let inEarCount = caseOutOfReach ? (b[7] & 0x02 != 0 ? 1 : 0) + (b[7] & 0x08 != 0 ? 1 : 0)
            : anyInEar ? outNow : 0
        // The first frame after a silence only tells how they're worn now.
        let wasInEar = silent ? inEarCount : before?.inEar ?? 0
        let moved = !silent && before?.out != outNow
        // Only more buds in the ears than at any time since the lid last moved, or since a bud left
        // or went back into the case, count as one going in: a bud taken out of an ear and put
        // back must not drop the card again.
        let wornBefore = silent || moved || lidShut != wasShut ? wasInEar : before?.wornPeak ?? wasInEar
        remember(id, Sighting(address: address, at: now, lidShut: lidShut, inEar: inEarCount, out: outNow,
                              leftIn: !leftOut, rightIn: !rightOut, openSeenAt: openSeenAt,
                              wornPeak: max(wornBefore, inEarCount)))

        trace(b, id: id, leftSpeaking: leftSpeaking, out: outNow, inEar: inEarCount, lidShut: lidShut)
        let closing = lidShut && !wasShut
        // After a silence only a frame that carries the lid says it is open.
        let lidOpened = !lidShut && wasShut && (inEarCount == 0 || !silent || carriesLid)
        let signal = !closing && (inEarCount > wornBefore || lidOpened)
        if signal { opened(id, address, at: now) }
        // The second bud going in drops nothing: the card that's up folds soon (`setBothWorn`).
        let opening = signal && inEarCount < 2
        if closing || opening { traceNote(closing ? "→ fold (lid shut)" : "→ drop") }
        guard acts(id, for: address) else { return }

        if moved { AirPodsDropdown.shared.keepAlive(address: address) }
        let wornChanged = (inEarCount == 2) != (wasInEar == 2)
        // While checking in slowly a frame can come after a silence, which hides the change.
        if wornChanged || (slow && inEarCount < 2) { reevaluate() }
        if wornChanged { AirPodsDropdown.shared.setBothWorn(inEarCount == 2, address: address) }
        if closing {
            AirPodsDropdown.shared.caseClosed(address: address)
            return
        }
        let earsChanged = !silent && inEarCount != wasInEar
        // A card the connection alone dropped was drawn as the pair; this frame says how it is worn.
        let awaited = AirPodsDropdown.shared.awaitsFrame(address: address)
        if awaited, !opening, playsElsewhere(address) {
            traceNote("→ fold (plays elsewhere)")
            AirPodsDropdown.shared.caseClosed(address: address)
            return
        }
        guard opening || earsChanged || moved || awaited else { return }
        if awaited { traceNote("→ the connection's card follows") }
        let side = inEarCount == 1 ? (leftOut ? "L" : "R") : nil
        let level = side == nil ? min(left, right) : side == "L" ? leftTenths : rightTenths
        // The case's own charging is flag 0x4: B7 off the charger, F7 on it.
        let caseCharging = flags & 0x4 != 0
        AirPodsDropdown.shared.caseOpened(address: address, productID: model, level: tenths(level),
                                          caseLevel: tenths(caseTenths), side: side,
                                          sides: (tenths(leftTenths), tenths(rightTenths)),
                                          charging: (!leftOut, !rightOut, caseCharging), drops: opening)
    }

    // MARK: - Frame trace

    /// `defaults write com.clangerror.ClangNotch airPodsFrameTrace -bool true`: each new frame of
    /// our pair, and how it was read, to ~/Library/Logs/ClangNotch/airpods-frames.log. Only the
    /// installed app hears the advertisements.
    private var lastTraced: [Bool: [UInt8]] = [:]
    /// `airPodsFrameTraceAll` as well: every frame, with the peripheral, and the scan runs nonstop.
    private static var traceAll: Bool { UserDefaults.standard.bool(forKey: "airPodsFrameTraceAll") }

    private func trace(_ b: [UInt8], id: UUID, leftSpeaking: Bool, out: Int, inEar: Int, lidShut: Bool) {
        guard UserDefaults.standard.bool(forKey: "airPodsFrameTrace") else { return }
        // The counter bytes past 11 change every frame; the state is in 7…10.
        let state = Array(b.prefix(11))
        if !Self.traceAll {
            guard lastTraced[leftSpeaking] != state else { return }
        }
        lastTraced[leftSpeaking] = state
        let hex = b.map { String(format: "%02X", $0) }.joined(separator: " ")
        let read = "out=\(out) inEar=\(inEar) lidShut=\(lidShut)"
        let peripheral = Self.traceAll ? "\(id.uuidString.prefix(4)) " : ""
        appendTrace("\(peripheral)\(leftSpeaking ? "L" : "R") b7=\(String(format: "%02X", b[7])) b8=\(String(format: "%02X", b[8])) b9=\(String(format: "%02X", b[9])) b10=\(String(format: "%02X", b[10])) \(read) | \(hex)")
    }

    private func traceNote(_ text: String) {
        guard UserDefaults.standard.bool(forKey: "airPodsFrameTrace") else { return }
        appendTrace(text)
    }

    private func appendTrace(_ text: String) {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClangNotch")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("airpods-frames.log")
        let time = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()
            .secondFraction(.fractional(2)))
        let line = "\(time) \(text)\n"
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }

    // MARK: - Whose frames

    /// `read`: our pair, when its tail reads. Otherwise `guessed`: the pairs of its model whose
    /// tail hasn't read lately, still told by fingerprint.
    private func claim(_ b: [UInt8], model: UInt16, from id: UUID) -> (read: Paired?, guessed: [Paired]) {
        let now = Date()
        let mine = candidates.filter { $0.productID == model }
        if Self.levelsRead(b) {
            // Bytes 20…22 are the end of the pair's Bluetooth address, or zeros. Zeros don't say
            // which of two pairs of one model it is: then the pair this peripheral was bound to.
            let ending = Array(b[20...22])
            let ours = mine.first { Self.ending(of: $0.address) == ending }
                ?? (ending == [0, 0, 0] ? (mine.count == 1 ? mine.first : mine.first { owners[$0.address] == id }) : nil)
            if let ours {
                tailRead(ours.address, from: id, at: now)
                return (ours, [])
            }
        }
        return (nil, mine.filter { readAt[$0.address].map { now.timeIntervalSince($0) > Self.readLapse } ?? true })
    }

    /// The tail's bytes 14…16 are the two buds' and the case's levels in percent (0x80 while
    /// charging, FF for one that isn't there), so their tens are the plain tenths of bytes 8 and
    /// 9. A stranger's tail is ciphertext: with the address bytes as well, none passes by chance.
    private static func levelsRead(_ b: [UInt8]) -> Bool {
        guard b.count >= 23 else { return false }
        let fine = b[14...16].map { $0 == 0xFF ? 0xFF : $0 & 0x7F }
        guard fine.allSatisfy({ $0 == 0xFF || $0 <= 100 }) else { return false }
        let plain = [b[8] >> 4, b[8] & 0x0F, b[9] & 0x0F].map { $0 == 0xF ? 0xF : min($0, 10) }
        return fine.map { $0 == 0xFF ? 0xF : $0 / 10 }.sorted() == plain.sorted()
    }

    /// "aa-bb-cc-11-22-33" → 11 22 33.
    private static func ending(of address: String) -> [UInt8] {
        address.split(whereSeparator: { $0 == "-" || $0 == ":" }).suffix(3).compactMap { UInt8($0, radix: 16) }
    }

    private func tailRead(_ address: String, from id: UUID, at now: Date) {
        // Written when a pair first reads, and hourly after: frames come several a second.
        let first = readAt[address] == nil
        readAt[address] = now
        if first || now.timeIntervalSince(readSavedAt) > 3600 {
            readSavedAt = now
            UserDefaults.standard.set(readAt, forKey: Self.readAtKey)
        }
        heard[address] = now
        guard owners[address] != id else { return }
        owners[address] = id
        UserDefaults.standard.set(owners.mapValues(\.uuidString), forKey: Self.ownersKey)
    }

    private func remember(_ id: UUID, _ sighting: Sighting) {
        if sightings[id] == nil {
            let proven = Set(owners.values)
            sightings = sightings.filter { proven.contains($0.key) || sighting.at.timeIntervalSince($0.value.at) < 600 }
        }
        sightings[id] = sighting
        if owners[sighting.address] == id { heard[sighting.address] = sighting.at }
    }

    /// Only while the pair has given a sign within the hour (a shut case by the Mac speaks every
    /// few minutes). Longer than that and the pair is elsewhere, or the proof was a stranger's
    /// after all: the fingerprint decides again.
    private func proven(_ address: String) -> UUID? {
        guard let id = owners[address], let at = heard[address], Date().timeIntervalSince(at) < 3600 else { return nil }
        return id
    }

    private func said(_ address: String) -> Sighting? {
        proven(address).flatMap { sightings[$0] }
    }

    /// Before a pair's peripheral is proven the fingerprint decides; after, only that peripheral.
    private func acts(_ id: UUID, for address: String) -> Bool {
        proven(address).map { $0 == id } ?? true
    }

    private func opened(_ id: UUID, _ address: String, at now: Date) {
        openings = openings.filter { now.timeIntervalSince($0.value.at) < 10 }
        openings[id] = (address, now)
        lastOpening = now
        prove(address)
    }

    func connected(address: String) {
        connections[address] = Date()
        prove(address)
        // A Max put on connects at once, and its "on" frame was then up to a scan window late:
        // listen nonstop for a while, starting now.
        lastConnection = Date()
        traceNote("connected")
        if !scanning {
            cycleWork?.cancel()
            cycleWork = nil
            cycle()
        }
    }
    private var lastConnection: Date?

    private func prove(_ address: String) {
        guard let connection = connections[address] else { return }
        // The opening comes first and the connection a few seconds behind (2.5 s measured); the
        // scan can hand the opening over up to 3 s late.
        let near = openings.filter {
            $0.value.address == address && (-10.0...3.0).contains($0.value.at.timeIntervalSince(connection))
        }
        // The one already proven opened too, or gave a sign just now: it stays, and the opening
        // was a stranger's that happened to fall in these seconds.
        if let current = owners[address],
           near[current] != nil || heard[address].map({ Date().timeIntervalSince($0) <= 10 }) == true { return }
        // Two openings in the same seconds: no telling which was ours. A later connection will.
        guard near.count == 1, let id = near.keys.first else { return }
        owners[address] = id
        heard[address] = Date()
        UserDefaults.standard.set(owners.mapValues(\.uuidString), forKey: Self.ownersKey)
    }

    /// Bytes 17…19 of a tail that reads: the end of the address of the device the pair plays to.
    private var routes: [String: (ending: [UInt8], at: Date)] = [:]
    private static let macEnding = IOBluetoothHostController.default()?.addressAsString().map(ending(of:))

    /// The pair plays to another device. The Mac's automatic switching then connects to it in the
    /// background every few minutes, without taking the audio.
    func playsElsewhere(_ address: String) -> Bool {
        guard let route = routes[address], Date().timeIntervalSince(route.at) <= 60,
              route.ending != [0, 0, 0], let mac = Self.macEnding, mac.count == 3 else { return false }
        return route.ending != mac
    }

    func caseShut(_ address: String) -> Bool {
        guard let last = said(address), Date().timeIntervalSince(last.at) <= 10 else { return false }
        return last.lidShut && last.out == 0
    }

    /// Buds out of a case last known shut: nothing will close the lid on the card, so it folds
    /// by itself (`AirPodsDropdown`).
    func wornWithLidShut(_ address: String) -> Bool {
        guard let last = said(address), Date().timeIntervalSince(last.at) <= 30 else { return false }
        return last.lidShut && last.out > 0
    }

    /// A bud in the case, or a Max on its cable (both sides alike). nil without a word in the
    /// last 30 s, so silence is never taken for "not charging" or "charging".
    func charging(_ address: String) -> (left: Bool, right: Bool)? {
        guard let last = said(address), Date().timeIntervalSince(last.at) <= 30 else { return nil }
        if let cable = maxCharging[address] { return (cable, cable) }
        return (last.leftIn, last.rightIn)
    }

    /// The buds disconnected: the next opening counts again. Only a lid just seen shut on both
    /// buds is kept, so a connection that comes straight back drops nothing.
    func forget(address: String) {
        let now = Date()
        sightings = sightings.filter {
            $0.value.address != address
                || ($0.value.lidShut && $0.value.out == 0 && now.timeIntervalSince($0.value.at) <= 10)
        }
        // The scan was off while they were worn, so the pair went unheard without having left.
        if owners[address] != nil, !scanning, cycleWork == nil { heard[address] = now }
        // Max disconnect once taken off and put down; the next frame is a putting-on.
        if candidates.contains(where: { $0.address == address && AirPodsArt.kind(for: $0.productID) == .headphones }) {
            takenOff.insert(address)
        }
    }

    /// AirPods Max have no lid but advertise whenever they're out of the Smart Case. Status bit
    /// 0x02 is on while they're on the head: 0x20 → 0x23 / 0x2B on, 0x29 / 0x21 off, 0x20 put
    /// down. Not the low bit: it stays on for seconds after they come off (0x29). Byte 11 is the
    /// colour code.
    private func handleHeadphones(_ b: [UInt8], model: UInt16, from id: UUID) {
        let (read, guessed) = claim(b, model: model, from: id)
        guard b.count > 11, let ours = read ?? guessed.first else { return }
        let address = ours.address
        let acting = acts(id, for: address)
        let worn = b[7] & 0x02 != 0
        let was = sightings[id].map { $0.inEar == 1 } ?? (acting && takenOff.contains(address) ? false : nil)
        if acting {
            if worn { takenOff.remove(address) } else { takenOff.insert(address) }
        }
        let now = Date()
        remember(id, Sighting(address: address, at: now, inEar: worn ? 1 : 0))
        let putOn = worn && was == false
        if putOn { opened(id, address, at: now) }
        trace(b, id: id, leftSpeaking: true, out: 0, inEar: worn ? 1 : 0, lidShut: false)
        guard acting else { return }
        if putOn { traceNote("→ drop (Max on)") }

        AirPodsDropdown.shared.knownColors[address] = b[11]
        if was != worn { reevaluate() }
        // Out of the Smart Case a Max stays connected, so no disconnection comes to fold the card.
        if was == true, !worn { AirPodsDropdown.shared.caseClosed(address: address) }
        // A card that's up follows the cable; plugging in drops nothing by itself.
        let charging = Self.onCable(b, read: read != nil)
        let chargingChanged = maxCharging[address].map { $0 != charging } ?? false
        let cableChanged = maxCharging[address] != charging
        maxCharging[address] = charging
        if cableChanged { BatteryManager.shared.refreshFast() }
        guard putOn || chargingChanged else { return }
        let nibbles = [Int(b[8] >> 4), Int(b[8] & 0x0F)].filter { $0 != 0xF }
        let level = nibbles.max().flatMap(tenths)
        AirPodsDropdown.shared.caseOpened(address: address, productID: model, level: level, caseLevel: nil,
                                          sides: (level, level), charging: (charging, charging, false),
                                          drops: putOn)
    }

    private var maxCharging: [String: Bool] = [:]

    /// A Max on its cable: the tail's level byte carries 0x80 while charging (26 → A6), while the
    /// case byte stays 8F. Without a tail that reads, its high nibble dropping 0x8 is all there is.
    static func onCable(_ b: [UInt8], read: Bool) -> Bool {
        read ? b[14] != 0xFF && b[14] & 0x80 != 0 : (b[9] >> 4) & 0x8 == 0
    }

    /// A Max on its cable, by a frame within the last 30 s; nil for buds or without a word.
    func maxOnCable(_ address: String) -> Bool? {
        guard let last = said(address), Date().timeIntervalSince(last.at) <= 30 else { return nil }
        return maxCharging[address]
    }

    /// Some pair's tail hasn't read lately, so `matches` tells it and needs its levels kept fresh
    /// in the case too.
    var tellsByLevels: Bool {
        candidates.contains { pair in
            AirPodsArt.kind(for: pair.productID) != .headphones
                && (readAt[pair.address].map { Date().timeIntervalSince($0) > Self.readLapse } ?? true)
        }
    }

    /// Plain tenths against BatteryManager's last levels, a tenth either way. 0xF means unknown.
    private func matches(_ address: String, _ left: Int, _ right: Int, _ caseTenths: Int) -> Bool {
        guard let device = BatteryManager.shared.devices.first(where: { $0.id == address }) else { return true }
        let known = Dictionary(device.parts.map { ($0.label, $0.percent) }, uniquingKeysWith: { a, _ in a })
        func close(_ tenthsValue: Int, _ percent: Int?) -> Bool {
            guard tenthsValue != 0xF, let percent else { return true }
            return abs(min(tenthsValue, 10) - min(percent / 10, 10)) <= 1
        }
        // Left and right swap places depending on which bud is primary.
        let sides = (close(left, known["L"]) && close(right, known["R"])) || (close(left, known["R"]) && close(right, known["L"]))
        return sides && close(caseTenths, known["케이스"])
    }

    private func tenths(_ value: Int) -> Int? { value == 0xF ? nil : min(value, 10) * 10 }
}
