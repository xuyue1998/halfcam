import CoreHaptics
import UIKit

/// Only repeated crossings compete with each other. A shutter, lock or
/// error must never be dropped just because a dial moved a moment earlier.
struct HapticSteps {
    private var last: TimeInterval?

    mutating func accept(at time: TimeInterval, interval: TimeInterval, priority: Bool = false) -> Bool {
        if let last, !priority, time - last < interval { return false }
        last = time
        return true
    }

    static func focusBand(_ value: Float) -> Int {
        min(10, max(0, Int((value * 10).rounded())))
    }
}

final class Haptics {
    static let shared = Haptics()
    var enabled = true { didSet { if !enabled { clearPlayers() } } }
    var soft = false
    private var active = true
    private var rackSteps = HapticSteps()
    private var dialSteps = HapticSteps()
    private var gain: Float { soft ? 0.55 : 1 }

    private var engine: CHHapticEngine?
    private var supportsCH = false
    private var engineRunning = false
    private var players: [CHHapticPatternPlayer] = []
    private let impact = UIImpactFeedbackGenerator(style: .medium)
    private let light = UIImpactFeedbackGenerator(style: .light)

    static var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    func prepare() {
        guard enabled, active, engine == nil else { return }
        impact.prepare()
        light.prepare()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            supportsCH = false
            engineRunning = false
            engine = nil
            return
        }
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true
            engine.resetHandler = { [weak self] in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.clearPlayers()
                    self.engineRunning = false
                    if self.active && self.enabled { self.ensureRunning() }
                }
            }
            engine.stoppedHandler = { [weak self] reason in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.clearPlayers()
                    self.engineRunning = false
                    if reason == .engineDestroyed {
                        self.engine = nil
                        self.supportsCH = false
                    }
                }
            }
            try engine.start()
            self.engine = engine
            supportsCH = true
            engineRunning = true
        } catch {
            engine = nil
            supportsCH = false
            engineRunning = false
        }
    }

    // Let UIKit handle early touches while the camera preview warms up.
    func activate() {
        active = true
    }

    func resume() {
        guard enabled, active else { return }
        if engine == nil {
            prepare()
            return
        }
        impact.prepare()
        light.prepare()
        ensureRunning()
    }

    func suspend() {
        active = false
        clearPlayers()
    }

    func chrome() {
        guard enabled else { return }
        play(events: [transient(0.32, 0.55)], fallback: light, intensity: 0.32)
    }

    func cloth() {
        guard enabled else { return }
        play(events: [continuous(0.17, 0.12, 0.084, 0)], fallback: light, intensity: 0.12)
    }

    func tick() {
        guard enabled else { return }
        play(events: [transient(0.29, 0.76)], fallback: light, intensity: 0.29)
    }

    func tooth(speed: CGFloat, load: CGFloat) {
        guard enabled else { return }
        let t = Float(min(max(speed / 12, 0), 1))
        let intensity = 0.24 + t * 0.14 + Float(load) * 0.10
        let edge = 0.72 + Float(load) * 0.17 + t * 0.08
        play(events: [transient(intensity, edge)], fallback: light, intensity: CGFloat(intensity))
    }

    func rackStep() {
        guard enabled, active, rackSteps.accept(at: CACurrentMediaTime(), interval: 0.055) else { return }
        tick()
    }

    enum DialFeel { case standard, iso, shutter, aperture, focus }

    func dialStep(_ feel: DialFeel = .standard, zero: Bool = false) {
        guard enabled, active, dialSteps.accept(at: CACurrentMediaTime(), interval: 0.042, priority: zero) else { return }
        if zero { detent(zero: true); return }
        let pulse: (strength: Float, sharpness: Float)
        switch feel {
        case .standard: detent(); return
        case .iso: pulse = (0.47, 0.48)
        case .shutter: pulse = (0.39, 0.88)
        case .aperture: pulse = (0.31, 0.68)
        case .focus: pulse = (0.20, 0.34)
        }
        play(events: [transient(pulse.strength, pulse.sharpness)], fallback: light, intensity: CGFloat(pulse.strength))
    }

    func detent(zero: Bool = false) {
        guard enabled else { return }
        if zero {
            play(events: [transient(0.56, 0.52)], fallback: impact, intensity: 0.56)
        } else {
            play(events: [transient(0.40, 0.72)], fallback: light, intensity: 0.40)
        }
    }

    func cassetteSeat() {
        guard enabled else { return }
        play(events: [transient(0.38, 0.32), continuous(0.16, 0.12, 0.032, 0.004)],
             fallback: light, intensity: 0.36)
    }

    func leaderCatch() {
        guard enabled else { return }
        play(events: [transient(0.30, 0.84), transient(0.17, 0.61, 0.058),
                      transient(0.12, 0.37, 0.121)],
             fallback: light, intensity: 0.27)
    }

    func closeFilmBack() {
        guard enabled else { return }
        // Spring strike in doorLock.wav follows the pressure plate by 48 ms.
        play(events: [transient(0.56, 0.28), continuous(0.32, 0.12, 0.035),
                      transient(0.28, 0.78, 0.048)],
             fallback: impact, intensity: 0.57)
    }

    func latch() {
        guard enabled else { return }
        play(
            events: [
                transient(0.44, 0.44),
                continuous(0.22, 0.18, 0.04, 0.006)
            ],
            fallback: light,
            intensity: 0.44
        )
    }

    func paperFibre(_ tension: Float) {
        play(events: [transient(0.16 + 0.25 * tension, 0.67 + 0.24 * tension)],
             fallback: light, intensity: CGFloat(0.18 + 0.24 * tension))
    }

    func tearThrough() {
        play(events: [transient(0.92, 0.94), transient(0.52, 0.46, 0.018),
                      continuous(0.28, 0.48, 0.035, 0.008)],
             fallback: impact, intensity: 0.9)
    }

    func stampTicket() {
        play(events: [transient(1, 0.26), continuous(0.61, 0.12, 0.055),
                      transient(0.34, 0.45, 0.074)],
             fallback: impact, intensity: 1)
    }

    func pickupReady() {
        play(events: [transient(1, 0.25), continuous(0.62, 0.12, 0.07),
                      transient(0.88, 0.78, 0.16)],
             fallback: impact, intensity: 1)
    }

    func thud() {
        guard enabled else { return }
        play(events: [continuous(0.62, 0.18, 0.04)], fallback: impact, intensity: 0.55)
    }

    func focus() {
        guard enabled else { return }
        play(events: [transient(0.32, 0.40)], fallback: light, intensity: 0.32)
    }

    func advance(wear: Float = 0, tension: Float = 0.5, impactSpeed: Float = 0.5) {
        guard enabled else { return }
        let strike = 0.46 + tension * 0.16 + impactSpeed * 0.22 - 0.07 * wear
        play(
            events: [
                transient(strike, 0.84 + 0.13 * impactSpeed - 0.16 * wear),
                continuous(0.34 - 0.06 * wear, 0.38 - 0.06 * wear, 0.04, 0.012)
            ],
            fallback: impact,
            intensity: CGFloat(strike)
        )
    }

    func shutterRelease(wear: Float) {
        play(events: [transient(0.81 - 0.05 * wear, 0.94 - 0.12 * wear)],
             fallback: impact, intensity: 0.8 - 0.05 * CGFloat(wear))
    }

    func shutterCatch(wear: Float, delay: TimeInterval) {
        // Use one impact on devices without Core Haptics.
        play(events: [transient(0.53 - 0.09 * wear, 0.46 - 0.08 * wear, delay),
                      continuous(0.13, 0.18, 0.024, delay + 0.003)])
    }

    func empty() {
        guard enabled else { return }
        play(
            events: [
                transient(0.38, 0.16),
                continuous(0.18, 0.10, 0.045, 0.006)
            ],
            fallback: light,
            intensity: 0.25
        )
    }

    func rewindComplete() {
        // Tension drops before the leader hits the cassette. Align the second
        // impact with the main transient of the existing unspool take.
        play(events: [transient(0.33, 0.6), continuous(0.15, 0.12, 0.044, 0.01),
                      transient(0.54, 0.29, 0.073)],
             fallback: impact, intensity: 0.54)
    }

    func failure() {
        play(events: [transient(0.36, 0.28), transient(0.26, 0.24, 0.105)],
             fallback: light, intensity: 0.36)
    }

    func pour() {
        guard enabled else { return }
        play(events: [continuous(0.18, 0.10, 0.095), transient(0.16, 0.15, 0.13)],
             fallback: light, intensity: 0.19)
    }

    func stereoExposure(_ number: Int) {
        guard enabled else { return }
        let strength = 0.22 + 0.04 * Float(number)
        play(events: [transient(strength, 0.74)], fallback: light, intensity: CGFloat(strength))
    }

    func ejectPrint() {
        guard enabled else { return }
        play(events: [continuous(0.27, 0.32, 0.13), transient(0.42, 0.48, 0.17)],
             fallback: impact, intensity: 0.42)
    }

    func soakBubble() {
        guard enabled else { return }
        play(events: [transient(0.22, 0.18)], fallback: light, intensity: 0.18)
    }

    func swell() {
        guard enabled else { return }
        let duration: TimeInterval = 0.22
        let curve = CHHapticParameterCurve(
            parameterID: .hapticIntensityControl,
            controlPoints: [
                .init(relativeTime: 0, value: 0.25),
                .init(relativeTime: 0.08, value: 0.40),
                .init(relativeTime: duration, value: 0)
            ],
            relativeTime: 0
        )
        play(events: [continuous(1.0, 0.22, duration)], curves: [curve], fallback: impact, intensity: 0.55)
    }

    func pair() {
        guard enabled else { return }
        play(events: [transient(0.36, 0.48)], fallback: light, intensity: 0.36)
    }

    private func clearPlayers() {
        for player in players { try? player.stop(atTime: 0) }
        players.removeAll()
    }

    private func transient(_ intensity: Float, _ sharpness: Float, _ time: TimeInterval = 0) -> CHHapticEvent {
        CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: clamp(intensity * gain)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: clamp(sharpness))
            ],
            relativeTime: time
        )
    }

    private func continuous(_ intensity: Float, _ sharpness: Float, _ duration: TimeInterval, _ time: TimeInterval = 0) -> CHHapticEvent {
        CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: clamp(intensity * gain)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: clamp(sharpness))
            ],
            relativeTime: time,
            duration: duration
        )
    }

    @discardableResult
    private func ensureRunning() -> Bool {
        guard supportsCH, let engine else { return false }
        if engineRunning { return true }
        do {
            try engine.start()
            engineRunning = true
            return true
        } catch {
            engineRunning = false
            return false
        }
    }

    private func play(
        events: [CHHapticEvent],
        curves: [CHHapticParameterCurve] = [],
        fallback generator: UIImpactFeedbackGenerator? = nil,
        intensity: CGFloat = 0.18
    ) {
        guard enabled, active else { return }
        guard supportsCH, ensureRunning(), let engine else {
            if let generator { fallback(generator, intensity) }
            return
        }
        do {
            let pattern = try CHHapticPattern(events: events, parameterCurves: curves)
            let player = try engine.makePlayer(with: pattern)
            if players.count >= 8 {
                let old = players.removeFirst()
                try? old.stop(atTime: CHHapticTimeImmediate)
            }
            players.append(player)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            engineRunning = false
            players.removeAll()
            if let generator { fallback(generator, intensity) }
        }
    }

    private func fallback(_ generator: UIImpactFeedbackGenerator, _ intensity: CGFloat) {
        guard !supportsCH || !engineRunning else { return }
        generator.impactOccurred(intensity: min(1, max(0.01, intensity * CGFloat(gain))))
        generator.prepare()
    }

    private func clamp(_ value: Float) -> Float {
        min(1, max(0, value))
    }
}
