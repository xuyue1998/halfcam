import AVFoundation

final class Soundboard {
    static let shared = Soundboard()
    var enabled = true { didSet { if !enabled { silence() } } }
    var active = true { didSet { if !active { silence() } } }
    var ambientEnabled = true { didSet { if !ambientEnabled { stop("water") } } }
    private var players: [String: AVAudioPlayer] = [:]
    private var ticks: [AVAudioPlayer] = []
    private var tickIndex = 0
    private var preparedSession = false
    private var lastToothAt: TimeInterval = 0
    private var decay: Task<Void, Never>?
    private var fades: [String: Task<Void, Never>] = [:]
    private let levels: [String: Float] = [
        "shutter": 0.95, "wind": 0.56, "back": 0.44, "empty": 0.28,
        "tick": 0.19, "rewind": 0.32, "water": 0.29, "reveal": 0.56
    ]

    func preload() {
        guard enabled, active else { return }
        for name in ["shutter", "wind", "tick"] { prepare(name) }
    }

    private func prepare(_ name: String) {
        guard name == "tick" ? ticks.isEmpty : players[name] == nil,
              let url = Bundle.main.url(forResource: name, withExtension: "wav") else { return }
        if !preparedSession {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            preparedSession = true
        }
        for _ in 0..<(name == "tick" ? 4 : 1) {
            guard let player = try? AVAudioPlayer(contentsOf: url) else { continue }
            player.enableRate = name == "tick" || name == "rewind" || name == "back"
            if name == "rewind" || name == "water" { player.numberOfLoops = -1 }
            player.prepareToPlay()
            if name == "tick" { ticks.append(player) } else { players[name] = player }
        }
    }

    func tooth(speed: CGFloat, load: CGFloat = 0) {
        let now = ProcessInfo.processInfo.systemUptime
        guard active, now - lastToothAt >= 0.032 else { return }
        lastToothAt = now
        play("tick", rate: Float.random(in: 0.96...1.04) + Float(min(speed / 120, 0.12)))
        Haptics.shared.tooth(speed: speed, load: load)
    }

    func followRewind(speed: CGFloat) {
        guard active, enabled else { return }
        prepare("rewind")
        guard let player = players["rewind"] else { return }
        let rate = Float(min(1.65, 0.58 + speed / 15))
        if !player.isPlaying || fades["rewind"] != nil {
            play("rewind", rate: rate)
        }
        player.rate = rate
        player.setVolume(0.18 + rate * 0.10, fadeDuration: 0.045)
        decay?.cancel()
        decay = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            fadeOut("rewind")
        }
    }

    func play(_ name: String, rate: Float = 1) {
        guard active, enabled, name != "water" || ambientEnabled else { return }
        prepare(name)
        fades.removeValue(forKey: name)?.cancel()
        if name == "tick" {
            guard !ticks.isEmpty else { return }
            let player = ticks[tickIndex % ticks.count]
            tickIndex += 1
            player.volume = levels[name] ?? 0.2
            player.rate = rate
            player.currentTime = 0
            player.play()
            return
        }
        guard let player = players[name] else { return }
        let loop = player.numberOfLoops < 0
        if player.enableRate { player.rate = rate }
        player.volume = loop ? 0 : (levels[name] ?? 1)
        player.currentTime = 0
        player.play()
        if loop { player.setVolume(levels[name] ?? 0.3, fadeDuration: name == "water" ? 0.4 : 0.05) }
    }

    func fadeOut(_ name: String) {
        guard let player = players[name], player.isPlaying else { return }
        fades[name]?.cancel()
        let duration = name == "water" ? 0.3 : 0.08
        player.setVolume(0, fadeDuration: duration)
        fades[name] = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            stop(name)
        }
    }

    func stop(_ name: String) {
        if name == "rewind" { decay?.cancel() }
        fades.removeValue(forKey: name)?.cancel()
        players[name]?.stop()
        players[name]?.currentTime = 0
    }

    private func silence() {
        for name in players.keys { stop(name) }
        for tick in ticks { tick.stop() }
    }
}
