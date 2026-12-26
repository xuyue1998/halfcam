import zlib
import Foundation

// Only fixed events and catalog values can reach the ingestion API.
enum UsageEvent: String, CaseIterable {
    case app_open
    case guide_start
    case guide_skip
    case camera_allowed
    case camera_denied
    case trial_load
    case trial_wind
    case trial_first
    case trial_full
    case trial_rewind
    case trial_submit
    case trial_collect
    case trial_ready
    case trial_export
    case roll_load
    case roll_wind
    case roll_first
    case roll_full
    case roll_rewind
    case roll_submit
    case roll_collect
    case roll_ready
    case roll_export
    case wind_missed
    case shot_failed
    case paywall_view
    case purchase_start
    case purchase_verified
    case purchase_cancel
    case purchase_pending
    case purchase_error
    case guide_pause
    case guide_resume
    case guide_exit
    case wind_reverse
    case wind_short
    case wind_repeat
    case roll_early
    case roll_one
    case roll_two
    case roll_three
    case express_used
    case notify_open
    case strict_off
    case mx_saved
    case raw_saved
    case stereo_saved
    case share_open
    case export_pair
    case export_single
}

@MainActor
final class UsageAnalytics {
    enum Source: String { case stereo, loader, settings, other }
    static let shared = UsageAnalytics()
    static let introductionKey = "halfcam.usage.introduction"
    static let consentKey = "halfcam.usage.optIn.v1"
    private let defaults: UserDefaults
    private let worker: UsageOutbox
    private var lastBackground = Date.distantPast
    private var sessionID = 0
    private var enabled: Bool { defaults.bool(forKey: Self.consentKey) }

    init(defaults: UserDefaults = .standard, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.defaults = defaults
        worker = UsageOutbox(defaults: defaults, session: session)
    }

    func finishIntroduction() {
        guard let choice = defaults.object(forKey: Self.introductionKey) as? Bool else { return }
        defaults.removeObject(forKey: Self.introductionKey)
        if defaults.object(forKey: Self.consentKey) == nil { consent(choice) }
    }

    func consent(_ on: Bool) {
        guard on != enabled || defaults.object(forKey: Self.consentKey) == nil else { return }
        defaults.set(on, forKey: Self.consentKey)
        worker.reset()
        sessionID = 0
        if on { foreground() }
    }

    private func foreground() {
        guard enabled else { return }
        if sessionID == 0 || Date().timeIntervalSince(lastBackground) > 300 {
            sessionID = Int(Date().timeIntervalSince1970 * 1000)
        }
        lastBackground = .distantFuture
        record(.app_open)
    }

    func activate() {
        if lastBackground != .distantFuture { foreground() }
    }

    func background() {
        lastBackground = Date()
        if enabled { worker.background() }
    }

    func setBusy(_ busy: Bool) { worker.setBusy(busy) }

    func record(_ event: UsageEvent, film: String? = nil, body: String? = nil, capacity: Int? = nil,
                source: Source? = nil, yearly: Bool? = nil) {
        guard enabled else { return }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        if sessionID == 0 { sessionID = now }
        var props = ["environment": "production"]
        props["film"] = film
        props["body"] = body
        props["capacity"] = capacity.map(String.init)
        props["source"] = source?.rawValue
        if let yearly { props["plan"] = yearly ? "yearly" : "lifetime" }
        worker.enqueue(event, props: props, time: now, sessionID: sessionID)
    }

    #if ANALYTICS_TEST
    func drain() { worker.drain() }
    #endif
}

// Only the serial utility queue touches mutable outbox state. Reset is a barrier
// so an opt-out cannot be followed by a stale write or a previous upload's ack.
private final class UsageOutbox: @unchecked Sendable {
    private let queue = DispatchQueue(label: "halfcam.usage", qos: .utility)
    private let defaults: UserDefaults
    private let session: URLSession
    private let queueKey = "halfcam.usage.queue"
    private let idKey = "halfcam.usage.install"
    private let countKey = "halfcam.usage.rolls"
    private let consentKey = "halfcam.usage.optIn.v1"
    private var pending: [[String: Any]] = []
    private var upload: URLSessionDataTask?
    private var timer: DispatchWorkItem?
    private var checkpoint: DispatchWorkItem?
    private var retry = 0
    private var busy = false
    private var limit = 20
    private var generation = 0
    private var enabled: Bool { defaults.bool(forKey: consentKey) }

    init(defaults: UserDefaults, session: URLSession) {
        self.defaults = defaults
        self.session = session
        queue.async { [self] in
            guard enabled else { return }
            pending = defaults.array(forKey: queueKey) as? [[String: Any]] ?? []
            prune()
            save()
            schedule()
        }
    }

    #if ANALYTICS_TEST
    func drain() { queue.sync { save() } }
    #endif

    func reset() {
        queue.sync {
            generation += 1
            timer?.cancel()
            timer = nil
            checkpoint?.cancel()
            checkpoint = nil
            upload?.cancel()
            upload = nil
            pending.removeAll()
            retry = 0
            limit = 20
            for key in [idKey, queueKey, countKey] { defaults.removeObject(forKey: key) }
        }
    }

    func setBusy(_ value: Bool) {
        queue.async { [self] in
            busy = value
            if !busy { schedule() }
        }
    }

    func background() {
        queue.async { [self] in
            guard enabled else { return }
            save()
            if retry == 0 { flush() }
        }
    }

    private func prune() {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let valid = (now - 604_800_000)...(now + 60_000)
        pending.removeAll { !valid.contains($0["time"] as? Int ?? 0) || $0["insert_id"] as? String == nil }
        if pending.count > 500 { pending.removeFirst(pending.count - 500) }
    }

    private func save() {
        checkpoint?.cancel()
        checkpoint = nil
        guard enabled else { return }
        defaults.set(pending, forKey: queueKey)
    }

    func enqueue(_ event: UsageEvent, props: [String: String], time: Int, sessionID: Int) {
        queue.async { [self] in
            guard enabled else { return }
            let id: String
            if let current = defaults.string(forKey: idKey) { id = current }
            else { id = UUID().uuidString; defaults.set(id, forKey: idKey) }
            var events = [event]
            if event == .roll_load {
                let count = max(0, defaults.integer(forKey: countKey))
                let milestones: [UsageEvent] = [.roll_one, .roll_two, .roll_three]
                if count < milestones.count {
                    events.append(milestones[count])
                    defaults.set(count + 1, forKey: countKey)
                }
            }
            for item in events {
                let timestamp = max(time, (pending.last?["time"] as? Int ?? 0) + 1)
                pending.append(["device_id": id, "event_type": item.rawValue, "time": timestamp,
                                "session_id": sessionID, "insert_id": UUID().uuidString, "platform": "iOS",
                                "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                                "event_properties": props])
            }
            if pending.count > 500 { pending.removeFirst(pending.count - 500) }
            if event == .roll_load { save() }
            else if checkpoint == nil {
                let item = DispatchWorkItem { [weak self] in self?.save() }
                checkpoint = item
                queue.asyncAfter(deadline: .now() + .milliseconds(250), execute: item)
            }
            schedule()
        }
    }

    private func schedule() {
        guard enabled, timer == nil, upload == nil, !pending.isEmpty, !busy || retry > 0 else { return }
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        timer = work
        queue.asyncAfter(deadline: .now() + .seconds(retry > 0 ? retry : 30), execute: work)
    }

    private func flush() {
        timer?.cancel()
        timer = nil
        guard enabled, upload == nil else { return }
        if busy { retry = 0; return }
        prune()
        save()
        guard !pending.isEmpty else { return }
        #if (DEBUG || targetEnvironment(simulator)) && !ANALYTICS_TEST
        pending.removeAll()
        save()
        #else
        #if ANALYTICS_TEST
        let ingestionKey = "test"
        #else
        guard let ingestionKey = Bundle.main.object(forInfoDictionaryKey: "AmplitudeAPIKey") as? String,
              !ingestionKey.isEmpty else {
            pending.removeAll()
            save()
            return
        }
        #endif
        let batch = Array(pending.prefix(limit))
        let ids = Set(batch.compactMap { $0["insert_id"] as? String })
        var request = URLRequest(url: URL(string: "https://api2.amplitude.com/2/httpapi")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Public ingestion key only. Never ship the project secret.
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "api_key": ingestionKey, "events": batch
        ]) else { return }
        if data.count >= 1024, let compressed = Self.gzip(data), compressed.count < data.count {
            request.httpBody = compressed
            request.setValue("gzip", forHTTPHeaderField: "Content-Encoding")
        } else { request.httpBody = data }
        let owner = generation
        let sessionTask = session.dataTask(with: request) { [weak self] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let ok = status == 200 && json?["events_ingested"] as? Int == ids.count
            guard let self else { return }
            self.queue.async {
                guard owner == self.generation, self.enabled else { return }
                self.upload = nil
                if ok || ((status == 400 || status == 413) && ids.count == 1) {
                    self.pending.removeAll { ids.contains($0["insert_id"] as? String ?? "") }
                    self.save()
                    self.retry = 0
                    self.limit = 20
                } else if status == 400 || status == 413 {
                    self.limit = max(1, ids.count / 2)
                    self.retry = 1
                } else {
                    self.retry = min(900, max(status == 429 ? 30 : 10, self.retry * 2))
                }
                self.schedule()
            }
        }
        guard enabled else { return }
        upload = sessionTask
        sessionTask.resume()
        #endif
    }

    private static func gzip(_ input: Data) -> Data? {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_BEST_SPEED, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        var output = Data(count: Int(deflateBound(&stream, uLong(input.count))))
        let status = input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(src.count)
                stream.next_out = dst.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(dst.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        return status == Z_STREAM_END ? output.prefix(Int(stream.total_out)) : nil
    }
}
