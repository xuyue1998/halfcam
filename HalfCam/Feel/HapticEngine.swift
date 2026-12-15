import CoreHaptics
import UIKit

final class Haptics {
    static let shared = Haptics()
    var enabled = true { didSet { if !enabled { clearPlayers() } } }
    var soft = false
    private var active = true
    private var gain: Float { soft ? 0.55 : 1 }

    private var engine: CHHapticEngine?
    private var supportsCH = false
    private var engineRunning = false
    private var players: [CHHapticPatternPlayer] = []
    private let impact = UIImpactFeedbackGenerator(style: .medium)
    private let light = UIImpactFeedbackGenerator(style: .soft)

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
                    self?.clearPlayers()
                    self?.engineRunning = false
                    self?.ensureRunning()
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

    func resume() {
        active = true
        guard enabled else { return }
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
        play(events: [transient(0.10, 0.38)], fallback: light, intensity: 0.10)
    }

    func tick() {
        guard enabled else { return }
        play(events: [transient(0.12, 0.32)], fallback: light, intensity: 0.12)
    }

    func tooth(speed: CGFloat, load: CGFloat) {
        guard enabled else { return }
        let t = Float(min(max(speed / 12, 0), 1))
        let intensity = 0.15 + t * 0.15 + Float(load) * 0.1
        play(events: [transient(intensity, 0.88 + t * 0.08)], fallback: light, intensity: CGFloat(intensity))
    }

    func detent(zero: Bool = false) {
        guard enabled else { return }
        if zero {
            play(events: [transient(0.45, 0.52)], fallback: impact, intensity: 0.45)
        } else {
            play(events: [transient(0.25, 0.72)], fallback: light, intensity: 0.25)
        }
    }

    func latch() {
        guard enabled else { return }
        play(
            events: [
                transient(0.28, 0.32),
                continuous(0.22, 0.18, 0.04, 0.006)
            ],
            fallback: light,
            intensity: 0.28
        )
    }

    func thud() {
        guard enabled else { return }
        play(events: [continuous(0.62, 0.18, 0.04)], fallback: impact, intensity: 0.55)
    }

    func focus() {
        guard enabled else { return }
        play(events: [transient(0.14, 0.36)], fallback: light, intensity: 0.14)
    }

    func advance() {
        guard enabled else { return }
        play(
            events: [
                transient(0.65, 0.95),
                continuous(0.34, 0.38, 0.04, 0.012)
            ],
            fallback: impact,
            intensity: 0.65
        )
    }

    func shutter() {
        guard enabled else { return }
        play(
            events: [
                transient(0.9, 0.95),
                transient(0.46, 0.42, 0.024)
            ],
            fallback: impact,
            intensity: 0.9
        )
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
        play(events: [transient(0.70, 0.32), continuous(0.24, 0.12, 0.06, 0.01)],
             fallback: impact, intensity: 0.7)
    }

    func failure() {
        play(events: [transient(0.36, 0.28), transient(0.26, 0.24, 0.105)],
             fallback: light, intensity: 0.36)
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
        play(events: [transient(0.28, 0.55)], fallback: light, intensity: 0.28)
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
    }

    private func clamp(_ value: Float) -> Float {
        min(1, max(0, value))
    }
}
