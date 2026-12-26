import OSLog

/// Instruments → Points of Interest. Names only; no photo data, file paths or IDs.
enum PerformanceTrace {
    private static let poster = OSSignposter(
        subsystem: "com.xuyue.HalfCam",
        category: "Performance"
    )

    static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        poster.beginInterval(name, id: poster.makeSignpostID())
    }

    static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        poster.endInterval(name, state)
    }

    static func makeID() -> OSSignpostID {
        poster.makeSignpostID()
    }

    static func event(_ name: StaticString, id: OSSignpostID) {
        poster.emitEvent(name, id: id)
    }

    static func indexCache(hits: Int, encoded: Int) {
        poster.emitEvent("IndexCache", "hits=\(hits, privacy: .public) encoded=\(encoded, privacy: .public)")
    }

    static func shutterSensorOffset(_ milliseconds: Double, id: OSSignpostID) {
        poster.emitEvent("ShutterSensorTime", id: id, "from_touch_up_ms=\(milliseconds, privacy: .public)")
    }

    static func measure<Value>(_ name: StaticString, _ work: () throws -> Value) rethrows -> Value {
        let state = begin(name)
        defer { end(name, state) }
        return try work()
    }
}

// Compare adjacent display deadlines only while the reported cadence is stable.
// A refresh-rate change is not evidence that the app missed a frame.
struct FrameCadence {
    private var target: Double?
    private var interval: Double = 0

    mutating func missed(timestamp: Double, target next: Double) -> Int {
        let step = next - timestamp
        defer { target = next; interval = step }
        guard let target, step > 0, interval > 0, abs(step - interval) < interval * 0.15,
              timestamp > target else { return 0 }
        return Int(((timestamp - target) / interval).rounded())
    }
}

#if os(iOS)
import UIKit

@MainActor
extension CADisplayLink {
    func followScreen(_ screen: UIScreen? = nil) {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let source = screen ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }?.screen
        guard let maximum = source?.maximumFramesPerSecond, maximum > 60 else { return }
        preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: Float(maximum), preferred: Float(maximum))
    }
}

// No polling while idle. The run-loop observer measures busy spans excluding
// time asleep. A display callback is sampled only during a short interaction.
@MainActor final class InteractionMonitor: NSObject {
    enum Kind: String { case focus, shutter, advance, rewind, rack, page, envelope, album, settings, darkbox }
    static let shared = InteractionMonitor()
    private let poster = OSSignposter(subsystem: "com.xuyue.HalfCam", category: "Performance")
    private var observer: CFRunLoopObserver?
    private var busySince: CFTimeInterval?
    private var link: CADisplayLink?
    private var cadence = FrameCadence()
    private var deadline: CFTimeInterval = 0
    private var kind = Kind.page
    private var start: CFTimeInterval?

    func setActive(_ active: Bool) {
        if !active {
            if let observer { CFRunLoopObserverInvalidate(observer) }
            observer = nil
            busySince = nil
            stop()
            return
        }
        guard observer == nil else { return }
        let events = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, events, true, 0) { [weak self] _, event in
            MainActor.assumeIsolated { self?.observe(event) }
        }
        if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }

    private func observe(_ event: CFRunLoopActivity) {
        if event == .afterWaiting {
            busySince = CACurrentMediaTime()
        } else if let since = busySince {
            busySince = nil
            let ms = (CACurrentMediaTime() - since) * 1000
            if ms >= 100 { poster.emitEvent("MainRunLoopBusy", "ms=\(ms, privacy: .public)") }
        }
    }

    func begin(_ interaction: Kind, duration: Double = 0.4) {
        guard observer != nil else { return }
        kind = interaction
        let now = CACurrentMediaTime()
        start = now
        deadline = now + duration
        guard link == nil else { return }
        let display = CADisplayLink(target: self, selector: #selector(sample(_:)))
        display.followScreen()
        link = display
        display.add(to: .main, forMode: .common)
    }

    func extend(_ interaction: Kind) {
        if link == nil || interaction != kind { begin(interaction) }
        else { deadline = CACurrentMediaTime() + 0.4 }
    }

    @objc private func sample(_ display: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let start {
            self.start = nil
            poster.emitEvent("InputToDisplayCallback", "kind=\(self.kind.rawValue, privacy: .public) ms=\((now - start) * 1000, privacy: .public)")
        }
        let missed = cadence.missed(timestamp: display.timestamp, target: display.targetTimestamp)
        if missed > 0 {
            poster.emitEvent("FrameGap", "kind=\(self.kind.rawValue, privacy: .public) estimated_missed=\(missed, privacy: .public)")
        }
        if now >= deadline { stop() }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        start = nil
        cadence = FrameCadence()
    }
}

/// Drive only the coast. A fresh pan takes over at the last displayed position.
@MainActor final class DisplayCoast: NSObject {
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var duration: Double = 0
    private var update: ((CGFloat) -> Void)?

    func start(duration: Double, update: @escaping (CGFloat) -> Void) {
        guard duration > 0 else { update(1); return }
        self.duration = duration
        self.update = update
        startTime = CACurrentMediaTime()
        let display = CADisplayLink(target: self, selector: #selector(tick(_:)))
        display.followScreen()
        link = display
        display.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ display: CADisplayLink) {
        let progress = min(1, max(0, (display.targetTimestamp - startTime) / duration))
        let callback = update
        if progress == 1 { cancel() }
        callback?(progress)
    }

    func cancel() {
        link?.invalidate()
        link = nil
        update = nil
    }
}
#endif
