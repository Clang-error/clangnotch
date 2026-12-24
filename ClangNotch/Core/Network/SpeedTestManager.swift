// Ping / download / upload measurement against Cloudflare's public speed endpoints.

import Foundation
import Combine
import Network

/// How much one test may move.
struct SpeedTestBudget: Equatable {
    static let uploadProbeBytes = 2 * 1024 * 1024

    let downloadBytes: Int
    /// The download ends at its bytes or this, whichever comes first.
    let downloadCap: TimeInterval
    let uploadSeconds: Double
    let uploadMaxBytes: Int

    /// `__down` rejects a byte count of 100 MB or more with a 403, so this asks for just under it.
    static let full = SpeedTestBudget(downloadBytes: 99_000_000, downloadCap: 8, uploadSeconds: 6, uploadMaxBytes: 64 * 1024 * 1024)
    /// For a data allowance. A download shorter than `SpeedProbe.shortestDownload` is no
    /// measurement, so its bytes still have to last that long on a fast 5G link.
    static let metered = SpeedTestBudget(downloadBytes: 25_000_000, downloadCap: 4, uploadSeconds: 3, uploadMaxBytes: 10 * 1024 * 1024)

    static func pick(hotspot: Bool, expensive: Bool) -> SpeedTestBudget { hotspot || expensive ? .metered : .full }

    func uploadBytes(probedMbps: Double) -> Int {
        min(max(Int(probedMbps * 1_000_000 / 8 * uploadSeconds), Self.uploadProbeBytes), uploadMaxBytes)
    }
}

enum SpeedTestPhase {
    case idle
    case ping
    case download
    case upload
    case finished
    case failed
}

@MainActor
final class SpeedTestManager: ObservableObject {
    static let shared = SpeedTestManager()

    @Published private(set) var phase: SpeedTestPhase = .idle
    /// Throughput of the transfer in flight, refreshed ~10x/s. 0 when nothing is moving.
    @Published private(set) var liveMbps: Double = 0
    @Published private(set) var latencyMs: Double?
    @Published private(set) var downloadMbps: Double?
    @Published private(set) var uploadMbps: Double?
    @Published private(set) var errorMessage: String?
    @Published private(set) var finishedAt: Date?
    /// The Cloudflare data centre that answers (its airport code, "ICN"), from the `colo` header.
    @Published private(set) var server: String?

    private let uploadURL = URL(string: "https://speed.cloudflare.com/__up")!
    private let pingURL = URL(string: "https://speed.cloudflare.com/__down?bytes=0")!

    private let resultLifetime: TimeInterval = 5 * 60

    private var runTask: Task<Void, Never>?
    private var clearTask: Task<Void, Never>?

    var isRunning: Bool {
        switch phase {
        case .ping, .download, .upload: return true
        case .idle, .finished, .failed: return false
        }
    }

    func start() {
        guard !isRunning else { return }
        runTask?.cancel()
        clearTask?.cancel()
        latencyMs = nil
        downloadMbps = nil
        uploadMbps = nil
        errorMessage = nil
        finishedAt = nil
        liveMbps = 0
        runTask = Task { [weak self] in
            // Cancelled before it began: run() would set the phase to ping and leave it there.
            guard !Task.isCancelled else { return }
            if DemoMode.isActive { await self?.runDemo() } else { await self?.run() }
        }
    }

    func cancel() {
        runTask?.cancel()
        runTask = nil
        liveMbps = 0
        phase = .idle
        scheduleClear()
    }

    private func run() async {
        phase = .ping
        let budget = await Self.budget()
        latencyMs = await measureLatency()
        guard !Task.isCancelled else { return }
        guard latencyMs != nil else {
            fail(L("연결 없음", "No connection"))
            return
        }

        phase = .download
        let download = URL(string: "https://speed.cloudflare.com/__down?bytes=\(budget.downloadBytes)")!
        downloadMbps = await measure(request: URLRequest(url: download), body: nil, cap: budget.downloadCap)
        guard !Task.isCancelled else { return }
        liveMbps = 0

        phase = .upload
        uploadMbps = await measureUpload(budget)
        guard !Task.isCancelled else { return }
        liveMbps = 0

        if downloadMbps == nil && uploadMbps == nil {
            fail(L("측정 실패", "Measurement failed"))
        } else {
            finishedAt = Date()
            phase = .finished
            scheduleClear()
        }
    }

    private static func budget() async -> SpeedTestBudget {
        let paths = AsyncStream<Bool> { found in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { found.yield($0.isExpensive); found.finish() }
            found.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .userInitiated))
        }
        let expensive = await paths.first { _ in true } ?? false
        NetworkInfoManager.shared.refresh()
        return .pick(hotspot: AppSettings.shared.isTetherHotspot(NetworkInfoManager.shared.ssid), expensive: expensive)
    }

    private func fail(_ message: String) {
        errorMessage = message
        liveMbps = 0
        phase = .failed
        scheduleClear()
    }

    private func scheduleClear() {
        clearTask?.cancel()
        clearTask = Task { [weak self, resultLifetime] in
            do { try await Task.sleep(for: .seconds(resultLifetime)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            latencyMs = nil
            downloadMbps = nil
            uploadMbps = nil
            errorMessage = nil
            finishedAt = nil
            phase = .idle
        }
    }

    /// Timed to the server's acknowledgement, not the last byte handed to the socket: the kernel
    /// accepts megabytes before they reach the wire, which reports roughly double the real rate.
    /// So the payload has to fit the link, and a short probe sizes the real one.
    private func measureUpload(_ budget: SpeedTestBudget) async -> Double? {
        guard let probed = await upload(bytes: SpeedTestBudget.uploadProbeBytes, cap: 20) else { return nil }
        guard !Task.isCancelled else { return probed }

        return await upload(bytes: budget.uploadBytes(probedMbps: probed), cap: 30) ?? probed
    }

    private func upload(bytes: Int, cap: TimeInterval) async -> Double? {
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return await measure(request: request, body: Data(count: bytes), cap: cap, endsAtCompletion: true)
    }

    private func measure(
        request: URLRequest,
        body: Data?,
        cap: TimeInterval,
        endsAtCompletion: Bool = false
    ) async -> Double? {
        let probe = SpeedProbe { [weak self] mbps in
            Task { @MainActor in self?.liveMbps = mbps }
        }
        return await probe.run(request: request, body: body, cap: cap, endsAtCompletion: endsAtCompletion)
    }

    /// The fastest of five round trips: the first pays for DNS/TLS, the rest carry queue noise.
    /// One empty request to learn which data centre would run the test.
    func findServer() {
        guard !isRunning else { return }
        if DemoMode.isActive { server = "ICN"; return }
        var request = URLRequest(url: pingURL)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 5
        Task { [weak self] in
            guard let (_, response) = try? await URLSession.shared.data(for: request) else { return }
            self?.noteServer(response)
        }
    }

    private func noteServer(_ response: URLResponse) {
        guard let colo = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "colo"), !colo.isEmpty,
              colo != server else { return }
        server = colo
    }

    private func measureLatency() async -> Double? {
        var request = URLRequest(url: pingURL)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 5

        var best: Double?
        for _ in 0..<5 {
            guard !Task.isCancelled else { break }
            let started = CFAbsoluteTimeGetCurrent()
            guard let (_, response) = try? await URLSession.shared.data(for: request) else { continue }
            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
            noteServer(response)
            best = min(best ?? ms, ms)
        }
        return best
    }
}

/// One timed transfer. The counters are only touched on URLSession's single-width delegate
/// queue; the lock guards what `stop()` reaches from the cancelling side.
final class SpeedProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shortestDownload: TimeInterval = 0.3
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionTask?
    private var stopped = false
    private var continuation: CheckedContinuation<Double?, Never>?
    private var endsAtCompletion = false
    private var bytes: Int64 = 0
    private var startedAt: CFAbsoluteTime = 0
    private var lastByteAt: CFAbsoluteTime = 0
    private var lastEmitAt: CFAbsoluteTime = 0
    /// (timestamp, cumulative bytes) for the trailing window the live figure uses.
    private var samples: [(at: CFAbsoluteTime, bytes: Int64)] = []
    private let liveWindow: TimeInterval = 2
    /// Long enough for the kernel's send buffer to fill and the trailing window to slide past that burst.
    private let liveWarmup: TimeInterval = 2.5

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
        super.init()

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }

    /// Mbps for the transfer, or nil if the server refused it or too little moved to mean anything.
    /// `endsAtCompletion` stops the clock when the server acknowledges (uploads). Such a transfer
    /// has to finish on its own: hitting `cap` aborts it with no usable measurement.
    func run(request: URLRequest, body: Data?, cap: TimeInterval, endsAtCompletion: Bool = false) async -> Double? {
        self.endsAtCompletion = endsAtCompletion
        let task = body.map { session.uploadTask(with: request, from: $0) }
            ?? session.dataTask(with: request)
        lock.withLock { self.task = task }

        let capTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(cap))
            self?.stop()
        }
        defer { capTask.cancel() }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Double?, Never>) in
                continuation = cont
                task.resume()
            }
        } onCancel: {
            stop()
        }
    }

    private func stop() {
        lock.lock()
        let task = self.task
        let wasStopped = stopped
        stopped = true
        lock.unlock()

        guard !wasStopped else { return }
        task?.cancel()
    }

    /// A trailing window, not the whole transfer: an upload's callbacks outrun the wire until the
    /// kernel's send buffer fills, and a cumulative average would stay stuck at that inflated figure.
    private var windowedMbps: Double {
        guard let oldest = samples.first, lastByteAt > oldest.at else { return 0 }
        return Double(bytes - oldest.bytes) * 8 / (lastByteAt - oldest.at) / 1_000_000
    }

    /// Delegate queue only. The clock starts at the first callback, so DNS/TLS setup isn't counted.
    private func record(_ count: Int64) {
        let now = CFAbsoluteTimeGetCurrent()
        bytes += count
        lastByteAt = now

        guard startedAt > 0 else {
            startedAt = now
            lastEmitAt = now
            samples = [(now, bytes)]
            return
        }

        samples.append((now, bytes))
        while samples.count > 1, now - samples[0].at > liveWindow { samples.removeFirst() }

        // An upload's first callbacks are the socket buffer filling, several times the real rate.
        guard !endsAtCompletion || now - startedAt >= liveWarmup else { return }
        guard now - lastEmitAt >= 0.1 else { return }
        lastEmitAt = now
        onProgress(windowedMbps)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        record(Int64(data.count))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        record(bytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // A cancel from the time cap is a download's normal end. An acknowledgement-timed upload
        // either completed or isn't a measurement, and gets no 0.3 s floor: on a fast link the
        // 2 MB probe acknowledges in ~0.2 s.
        let elapsed = (endsAtCompletion ? CFAbsoluteTimeGetCurrent() : lastByteAt) - startedAt
        let accepted = (task.response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        let usable = accepted && startedAt > 0 && bytes > 0
            && (endsAtCompletion ? (error == nil && elapsed > 0) : elapsed > Self.shortestDownload)
        let result: Double? = usable ? Double(bytes) * 8 / elapsed / 1_000_000 : nil

        let cont = continuation
        continuation = nil
        session.finishTasksAndInvalidate()
        cont?.resume(returning: result)
    }
}

// MARK: - Demo

extension SpeedTestManager {
    fileprivate func runDemo() async {
        phase = .ping
        try? await Task.sleep(for: .milliseconds(700))
        latencyMs = 12
        phase = .download
        for step in 1...24 {
            guard !Task.isCancelled else { return }
            liveMbps = 486 * (1 - pow(0.86, Double(step))) + Double(step % 3) * 6
            try? await Task.sleep(for: .milliseconds(110))
        }
        downloadMbps = 482
        liveMbps = 0
        phase = .upload
        for step in 1...18 {
            guard !Task.isCancelled else { return }
            liveMbps = 214 * (1 - pow(0.82, Double(step))) + Double(step % 2) * 4
            try? await Task.sleep(for: .milliseconds(110))
        }
        uploadMbps = 211
        liveMbps = 0
        finishedAt = Date()
        phase = .finished
    }
}
