import AVFoundation

final class Soundboard {
    static let shared = Soundboard()
    var enabled = true { didSet { if !enabled { silence() } } }
    var active = true { didSet { if !active { silence() } } }
    var ambientEnabled = true { didSet { if !ambientEnabled { stop("water"); stop("pour") } } }
    private var players: [String: AVAudioPlayer] = [:]
    private var lastTake: [String: Int] = [:]
    private var lastPlayed: [String: TimeInterval] = [:]
    private let counts = [
        "perforation": 4, "release": 4, "shutter": 5, "tick": 9, "wind": 4, "empty": 2, "back": 2,
        "dial": 4, "lever": 2, "paper": 4, "cloth": 3, "turn": 3, "feed": 2
    ]
    private let spacing: [String: TimeInterval] = [
        "turn": 0.14, "cloth": 0.14, "dial": 0.042, "paper": 0.105, "lever": 0.065, "empty": 0.09
    ]
    private var preparedSession = false
    private var lastToothAt: TimeInterval = 0
    private var decay: Task<Void, Never>?
    private var rewindDeadline: TimeInterval = 0
    private var fades: [String: Task<Void, Never>] = [:]
    private let levels: [String: Float] = [
        "cassetteSeat": 0.26, "leaderDraw": 0.047, "takeUp": 0.17, "doorLock": 0.43,
        "release": 0.66, "shutter": 0.84, "cloth": 0.085, "wind": 0.49, "back": 0.44,
        "empty": 0.23, "tick": 0.135, "rewind": 0.17, "water": 0.06, "pour": 0.115, "reveal": 0.22,
        "paper": 0.125, "turn": 0.092, "feed": 0.16, "unspool": 0.215, "lever": 0.23,
        "dial": 0.15, "stamp": 0.34, "lid": 0.33, "eject": 0.24, "unlatch": 0.34, "receipt": 0.18,
        "perforation": 0.146, "ticketSnap": 0.55, "assembly": 0.62
    ]

    private func key(_ name: String, _ index: Int) -> String {
        index == 0 ? name : name + String(index + 1)
    }

    func preload() {
        guard enabled, active else { return }
        // Spread setup over multiple run-loop turns. A cold tap only prepares its chosen take.
        Task { @MainActor in
            let names = ["release", "shutter", "wind", "tick"]
            for index in 0..<(counts.values.max() ?? 1) {
                for name in names where index < (counts[name] ?? 1) {
                    guard enabled, active else { return }
                    prepare(name, index)
                    await Task.yield()
                }
            }
        }
    }

    private func prepare(_ name: String, _ index: Int = 0) {
        let resource = key(name, index)
        guard players[resource] == nil else { return }
        if !preparedSession {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                preparedSession = true
            } catch { return }
        }
        guard let url = Bundle.main.url(forResource: resource, withExtension: "wav"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.enableRate = ["perforation", "cloth", "release", "paper", "wind", "shutter", "tick", "rewind"].contains(name)
        if name == "rewind" || name == "water" { player.numberOfLoops = -1 }
        player.prepareToPlay()
        players[resource] = player
    }

    private func nextTake(_ name: String) -> Int {
        let count = counts[name] ?? 1
        guard count > 1 else { return 0 }
        guard let last = lastTake[name] else { return Int.random(in: 0..<count) }
        return (last + Int.random(in: 1..<count)) % count
    }

    func tooth(speed: CGFloat, load: CGFloat = 0) {
        let now = ProcessInfo.processInfo.systemUptime
        guard active, now - lastToothAt >= 0.032 else { return }
        lastToothAt = now
        play("tick", rate: Float(1.04 - 0.08 * load + min(speed / 120, 0.12)))
        Haptics.shared.tooth(speed: speed, load: load)
    }

    func followRewind(speed: CGFloat, load: CGFloat) {
        guard active, enabled else { return }
        prepare("rewind")
        guard let player = players["rewind"] else { return }
        let rate = Float(min(1.65, 0.67 - load * 0.14 + speed / 15))
        fades.removeValue(forKey: "rewind")?.cancel()
        if !player.isPlaying {
            play("rewind", rate: rate)
        }
        player.rate = rate
        player.setVolume(0.045 + Float(load) * 0.065 + rate * 0.058, fadeDuration: 0.045)
        // One idle timer per stroke, even when coalesced touches arrive at 240 Hz.
        rewindDeadline = ProcessInfo.processInfo.systemUptime + 0.1
        guard decay == nil else { return }
        decay = Task { @MainActor in
            while !Task.isCancelled {
                let remaining = rewindDeadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 { break }
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            decay = nil
            fadeOut("rewind")
        }
    }

    @MainActor func prepareInsertion() async {
        for name in ["unlatch", "cassetteSeat", "leaderDraw", "takeUp", "doorLock"] {
            guard enabled, active, !Task.isCancelled else { return }
            prepare(name)
            await Task.yield()
        }
    }

    func prepareTicket() {
        guard active, enabled else { return }
        for take in 0..<(counts["perforation"] ?? 1) { prepare("perforation", take) }
        prepare("ticketSnap")
        prepare("stamp")
    }

    func play(_ name: String, rate: Float = 1, delay: TimeInterval = 0, strength: Float = 1) {
        guard active, enabled, ambientEnabled || (name != "water" && name != "pour") else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Keep peripheral controls out of the two shutter transients.
        if name == "dial" || name == "lever" {
            let lastExposure = max(lastPlayed["release"] ?? 0, lastPlayed["shutter"] ?? 0)
            if now - lastExposure < 0.105 { return }
        }
        let elapsed = now - (lastPlayed[name] ?? 0)
        if let gap = spacing[name], elapsed < gap { return }
        let index = nextTake(name)
        let resource = key(name, index)
        prepare(name, index)
        guard let player = players[resource] else { return }
        fades.removeValue(forKey: resource)?.cancel()
        lastTake[name] = index
        lastPlayed[name] = now
        let gain: Float
        if name == "tick" {
            // As the ratchet speeds up, reduce energy per tooth to keep the train quiet.
            gain = Float(min(1, max(0.68, (elapsed / 0.075).squareRoot())))
        } else {
            gain = elapsed < 0.22 && spacing[name] != nil ? 0.66 : 1
        }
        let loop = player.numberOfLoops < 0
        if player.enableRate { player.rate = rate }
        player.volume = loop ? 0 : (levels[name] ?? 0.15) * gain * strength
        // The bath is much shorter than the bed. Avoid replaying the same few bubbles.
        player.currentTime = name == "water" ? Double.random(in: 0...max(0, player.duration - 4)) : 0
        if delay > 0 { player.play(atTime: player.deviceCurrentTime + delay) }
        else { player.play() }
        if loop { player.setVolume(levels[name] ?? 0.3, fadeDuration: name == "water" ? 0.4 : 0.05) }
    }

    func fadeOut(_ name: String) {
        if name == "rewind" { decay?.cancel(); decay = nil }
        for i in 0..<(counts[name] ?? 1) { fadePlayer(key(name, i)) }
    }

    private func fadePlayer(_ name: String) {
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
        if name == "rewind" { decay?.cancel(); decay = nil }
        fades.removeValue(forKey: name)?.cancel()
        players[name]?.stop()
        players[name]?.currentTime = 0
    }

    private func silence() {
        for name in players.keys { stop(name) }
    }
}
