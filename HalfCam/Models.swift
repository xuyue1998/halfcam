import Foundation

enum AppConst {
    static let capacity = 36
    static let tutorialCapacity = 2
    static let tutorialWaitSeconds: TimeInterval = 5
    static let advanceRadians: Double = .pi * 2
    static let capacities = [12, 24, 36, 54, 72]

    static func monthlySkipGrant(_ tier: MembershipTier) -> Int {
        switch tier {
        case .free: 1
        case .yearly: 3
        case .lifetime: 6
        }
    }

    static func waitRange(capacity: Int) -> ClosedRange<Int> {
        switch capacity {
        case 12: 8...16
        case 24: 12...22
        case 36: 18...30
        case 54: 22...36
        default: 28...44
        }
    }

    static func waitMinutes(capacity: Int, seed: Int64) -> Int {
        let range = waitRange(capacity: capacity)
        var rng = SeededRandom(UInt64(bitPattern: seed) ^ 0xD1)
        let span = range.upperBound - range.lowerBound + 1
        return range.lowerBound + Int(rng.unit() * Double(span))
    }

    static func waitDuration(capacity: Int, seed: Int64, tutorial: Bool) -> TimeInterval {
        if tutorial { return tutorialWaitSeconds }
        return TimeInterval(waitMinutes(capacity: capacity, seed: seed) * 60)
    }

    static func paperLimit(_ tier: MembershipTier) -> Int? {
        switch tier {
        case .free: 2
        case .yearly: 30
        case .lifetime: nil
        }
    }

    static func monthlyLimit(_ tier: MembershipTier) -> Int? {
        switch tier {
        case .free: 3
        case .yearly: 9
        case .lifetime: nil
        }
    }

    static func allowedCapacities(_ tier: MembershipTier) -> [Int] {
        switch tier {
        case .free: [12]
        case .yearly: [12, 24, 36]
        case .lifetime: capacities
        }
    }

    static func monthStamp(_ date: Date = .now) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM"
        return f.string(from: date)
    }
}

enum MembershipTier: String, CaseIterable, Identifiable, Codable {
    case free, yearly, lifetime
    var id: String { rawValue }
    var title: String {
        switch self {
        case .free: L("免费")
        case .yearly: L("年卡")
        case .lifetime: L("买断")
        }
    }
}

enum RollState: String, Codable {
    case shooting
    case needsRewind
    case canDevelop
    case waiting
    case developing
    case ready
}

enum GrainLevel: String, Codable, CaseIterable, Identifiable {
    case off, fine, medium, coarse, random
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: L("无")
        case .fine: L("细")
        case .medium: L("中")
        case .coarse: L("粗")
        case .random: L("随机")
        }
    }
    var amount: Float {
        switch self {
        case .off: 0
        case .fine: 0.45
        case .medium: 0.90
        case .coarse: 1.50
        case .random: 0
        }
    }

    func resolvedAmount(seed: Int64, frame: Int) -> Float {
        let base: Float
        if self == .random {
            var rng = SeededRandom(UInt64(bitPattern: seed) ^ 0x6F)
            let u = rng.unit()
            base = u < 0.30 ? GrainLevel.fine.amount : (u < 0.75 ? GrainLevel.medium.amount : GrainLevel.coarse.amount)
        } else {
            base = amount
        }
        guard base > 0 else { return 0 }
        var jitter = SeededRandom(UInt64(bitPattern: seed) &+ UInt64(frame) &* 17)
        return base * jitter.float(0.85, 1.15)
    }

    func resolvedSize(recipeSize: Float, seed: Int64, frame: Int) -> Float {
        var jitter = SeededRandom(UInt64(bitPattern: seed) &+ UInt64(frame) &* 31)
        return recipeSize * jitter.float(0.90, 1.10)
    }
}

enum DiffusionLevel: String, Codable, CaseIterable, Identifiable {
    case off, weak, strong
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: L("关")
        case .weak: L("弱")
        case .strong: L("强")
        }
    }
}

enum LeakLevel: String, Codable, CaseIterable, Identifiable {
    case off, occasional, wild
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: L("关")
        case .occasional: L("偶发")
        case .wild: L("任性")
        }
    }
    var probability: Double {
        switch self {
        case .off: 0
        case .occasional: 0.18
        case .wild: 0.55
        }
    }
}

struct Frame: Codable, Identifiable, Hashable {
    var id: UUID
    var index: Int
    var shotAt: Date
    // A fixed offset keeps the local date stable across travel and DST changes.
    var shotUTCOffset: Int?
    struct Position: Codable, Hashable, Sendable {
        let latitude: Double
        let longitude: Double
    }
    var position: Position?
    var imprintZone: TimeZone {
        shotUTCOffset.flatMap { TimeZone(secondsFromGMT: $0) } ?? .current
    }
    enum CaptureFormat: String, Codable {
        case proRAW = "ProRAW", heic = "HEIC", jpeg = "JPEG"

        // The session only requests Apple ProRAW for raw captures.
        static func delivered(_ data: Data, isRaw: Bool) -> Self? {
            if isRaw { return .proRAW }
            if data.starts(with: [0xff, 0xd8]) { return .jpeg }
            if data.count >= 12, data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) { return .heic }
            return nil
        }
    }
    var captureFormat: CaptureFormat?
    struct Exposure: Codable, Hashable {
        let id: UUID
        var fileName: String
        let shotAt: Date
        let iso: Float?
        let shutter: Double?
        let lens: Float?
        var captureFormat: CaptureFormat? = nil
    }
    var secondExposure: Exposure?
    var fileName: String
    var posFileName: String?
    var thumbFileName: String?
    var leakStrength: Float
    var leakAngle: Float
    var leakHue: Float
    var developed: Bool
    var favorite: Bool? = nil
    var exported: Bool
    var exportedAssetIds: [String]
    var exportedPairAssetIds: [String]
    var iso: Float?
    var shutter: Double?
    var lens: Float?

    enum CodingKeys: String, CodingKey {
        case id, index, captureFormat, shotAt, shotUTCOffset, position, fileName, secondExposure, posFileName, thumbFileName
        case leakStrength, leakAngle, leakHue, developed, favorite, exported, exportedAssetIds, exportedPairAssetIds, iso, shutter, lens
    }

    init(
        id: UUID, index: Int, shotAt: Date, fileName: String,
        posFileName: String?, thumbFileName: String? = nil,
        leakStrength: Float, leakAngle: Float, leakHue: Float, developed: Bool,
        exported: Bool = false,
        exportedAssetIds: [String] = [],
        exportedPairAssetIds: [String] = [],
        iso: Float? = nil, shutter: Double? = nil, lens: Float? = nil
    ) {
        self.id = id
        self.index = index
        self.shotAt = shotAt
        self.fileName = fileName
        self.posFileName = posFileName
        self.thumbFileName = thumbFileName
        self.leakStrength = leakStrength
        self.leakAngle = leakAngle
        self.leakHue = leakHue
        self.developed = developed
        self.exported = exported
        self.exportedAssetIds = exportedAssetIds
        self.exportedPairAssetIds = exportedPairAssetIds
        self.iso = iso
        self.shutter = shutter
        self.lens = lens
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        index = try c.decode(Int.self, forKey: .index)
        shotAt = try c.decode(Date.self, forKey: .shotAt)
        position = try c.decodeIfPresent(Position.self, forKey: .position)
        shotUTCOffset = try c.decodeIfPresent(Int.self, forKey: .shotUTCOffset)
        fileName = try c.decode(String.self, forKey: .fileName)
        captureFormat = try c.decodeIfPresent(CaptureFormat.self, forKey: .captureFormat)
        secondExposure = try c.decodeIfPresent(Exposure.self, forKey: .secondExposure)
        posFileName = try c.decodeIfPresent(String.self, forKey: .posFileName)
        thumbFileName = try c.decodeIfPresent(String.self, forKey: .thumbFileName)
        leakStrength = try c.decode(Float.self, forKey: .leakStrength)
        leakAngle = try c.decode(Float.self, forKey: .leakAngle)
        leakHue = try c.decode(Float.self, forKey: .leakHue)
        developed = try c.decode(Bool.self, forKey: .developed)
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) == true ? true : nil
        exported = try c.decodeIfPresent(Bool.self, forKey: .exported) ?? false
        exportedAssetIds = try c.decodeIfPresent([String].self, forKey: .exportedAssetIds) ?? []
        exportedPairAssetIds = try c.decodeIfPresent([String].self, forKey: .exportedPairAssetIds) ?? []
        iso = try c.decodeIfPresent(Float.self, forKey: .iso)
        shutter = try c.decodeIfPresent(Double.self, forKey: .shutter)
        lens = try c.decodeIfPresent(Float.self, forKey: .lens)
    }
}

struct Roll: Codable, Identifiable, Hashable {
    var albumName: String?
    // Each stroke stores normalized x,y byte pairs, independent of display scale.
    var labelInk: [Data] = []
    var contactNotes: Data? = nil
    // Stable IDs keep the assignment independent of the display language.
    var assignmentID: String?
    var promptsPaused: Bool?
    var returnTicket: Bool?

    mutating func stampReturnTicket(alreadyIssued: Bool) {
        guard !alreadyIssued, !isTutorial, extraShots == 1, frames.count == shotCount,
              pendingExposure == nil else { return }
        returnTicket = true
    }

    var tailFrames = 0
    static func tail(for draw: Int) -> Int { draw < 70 ? 0 : draw < 90 ? 1 : 2 }
    var frameLimit: Int { capacity + tailFrames }
    // Reveal only exposures already made. Never show the random allowance.
    var extraShots: Int { max(0, shotCount - capacity) }
    var canTryAnotherFrame: Bool { canRewind && canWind }
    var canRewind: Bool {
        (state == .shooting || state == .needsRewind) && shotCount >= capacity && pendingExposure == nil
    }
    var counter: String {
        guard leaderConsumed else { return "00" }
        let index = shotCount + (armed ? 1 : 0)
        return index > capacity ? "+\(index - capacity)" : String(format: "%02d", index)
    }

    static func normalizedName(_ value: String) -> String? {
        let single = value.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return single.isEmpty ? nil : String(single.prefix(36))
    }
    var id: UUID
    var filmId: String
    var iso: Int
    var capacity: Int
    var shotCount: Int
    var state: RollState
    var grain: GrainLevel
    var leak: LeakLevel
    var diffusion: DiffusionLevel
    var dateStamp: Bool
    var paperId: String
    var cameraFilter: String
    var rollSeed: Int64
    var loadedAt: Date
    var rewindAt: Date?
    var developedAt: Date?
    var developReadyAt: Date?
    // Historical receipt only. Never grants a ticket when a roll is restored.
    var expressSeconds: Int?
    var leaderConsumed: Bool
    var armed: Bool
    var frames: [Frame]
    var isTutorial: Bool

    // An unfinished MX pair owns a negative, but does not consume a frame.
    var pendingExposure: Frame?
    var capturedFrames: [Frame] { frames + (pendingExposure.map { [$0] } ?? []) }

    mutating func finishFrame() {
        pendingExposure = nil
        shotCount = frames.count
        armed = false
        if isFull { state = .needsRewind }
    }

    var remaining: Int { max(0, capacity - shotCount) }
    var isFull: Bool { shotCount >= frameLimit }

    func allowsEarlyUnload(strict: Bool) -> Bool {
        pendingExposure == nil && !canRewind && !strict && !isTutorial && state == .shooting && !isFull
    }
    var progress: Double { min(1, Double(shotCount) / Double(max(1, capacity))) }
    var canWind: Bool { state == .shooting && !armed && !isFull }
    var canShoot: Bool { state == .shooting && armed && !isFull }
    var waitRemaining: TimeInterval {
        guard let developReadyAt else { return 0 }
        return max(0, developReadyAt.timeIntervalSinceNow)
    }
    var isWaitReady: Bool { state == .waiting && waitRemaining <= 0 }

    enum CodingKeys: String, CodingKey {
        case assignmentID, promptsPaused, returnTicket
        case tailFrames, contactNotes, labelInk, albumName, id, filmId, iso, capacity, shotCount, state, grain, leak, diffusion, dateStamp
        case paperId, cameraFilter
        case rollSeed, loadedAt, rewindAt, developedAt, developReadyAt, expressSeconds, leaderConsumed, armed, frames, pendingExposure
        case isTutorial
    }

    init(
        id: UUID, filmId: String, iso: Int, capacity: Int, shotCount: Int, state: RollState,
        grain: GrainLevel, leak: LeakLevel, diffusion: DiffusionLevel, dateStamp: Bool,
        paperId: String = "", cameraFilter: String = "",
        rollSeed: Int64, loadedAt: Date, rewindAt: Date?, developedAt: Date?,
        developReadyAt: Date? = nil,
        leaderConsumed: Bool, armed: Bool, frames: [Frame],
        isTutorial: Bool = false
    ) {
        self.id = id
        self.filmId = filmId
        self.iso = iso
        self.capacity = capacity
        self.shotCount = shotCount
        self.state = state
        self.grain = grain
        self.leak = leak
        self.diffusion = diffusion
        self.dateStamp = dateStamp
        self.paperId = paperId
        self.cameraFilter = cameraFilter
        self.rollSeed = rollSeed
        self.loadedAt = loadedAt
        self.rewindAt = rewindAt
        self.developedAt = developedAt
        self.developReadyAt = developReadyAt
        self.leaderConsumed = leaderConsumed
        self.armed = armed
        self.frames = frames
        self.isTutorial = isTutorial
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        albumName = try c.decodeIfPresent(String.self, forKey: .albumName).flatMap(Self.normalizedName)
        filmId = try c.decode(String.self, forKey: .filmId)
        iso = try c.decode(Int.self, forKey: .iso)
        capacity = try c.decode(Int.self, forKey: .capacity)
        shotCount = try c.decode(Int.self, forKey: .shotCount)
        state = try c.decode(RollState.self, forKey: .state)
        grain = try c.decode(GrainLevel.self, forKey: .grain)
        leak = try c.decode(LeakLevel.self, forKey: .leak)
        diffusion = try c.decodeIfPresent(DiffusionLevel.self, forKey: .diffusion) ?? .off
        dateStamp = try c.decode(Bool.self, forKey: .dateStamp)
        paperId = try c.decodeIfPresent(String.self, forKey: .paperId) ?? ""
        cameraFilter = try c.decodeIfPresent(String.self, forKey: .cameraFilter) ?? ""
        rollSeed = try c.decode(Int64.self, forKey: .rollSeed)
        loadedAt = try c.decode(Date.self, forKey: .loadedAt)
        rewindAt = try c.decodeIfPresent(Date.self, forKey: .rewindAt)
        developedAt = try c.decodeIfPresent(Date.self, forKey: .developedAt)
        developReadyAt = try c.decodeIfPresent(Date.self, forKey: .developReadyAt)
        if let saved = try c.decodeIfPresent(Int.self, forKey: .expressSeconds), saved > 0, saved <= Int32.max {
            expressSeconds = saved
        }
        leaderConsumed = try c.decode(Bool.self, forKey: .leaderConsumed)
        armed = try c.decode(Bool.self, forKey: .armed)
        frames = try c.decode([Frame].self, forKey: .frames)
        pendingExposure = try c.decodeIfPresent(Frame.self, forKey: .pendingExposure)
        isTutorial = try c.decodeIfPresent(Bool.self, forKey: .isTutorial) ?? false
        assignmentID = try c.decodeIfPresent(String.self, forKey: .assignmentID)
        promptsPaused = try c.decodeIfPresent(Bool.self, forKey: .promptsPaused)
        if !isTutorial, shotCount > capacity, frames.count == shotCount {
            returnTicket = try c.decodeIfPresent(Bool.self, forKey: .returnTicket)
        }
        tailFrames = try c.decodeIfPresent(Int.self, forKey: .tailFrames) ?? 0
        if let notes = try c.decodeIfPresent(Data.self, forKey: .contactNotes), notes.count <= 196608 { contactNotes = notes }
        labelInk = try c.decodeIfPresent([Data].self, forKey: .labelInk) ?? []
        guard (0...2).contains(tailFrames), tailFrames == 0 || (!isTutorial && AppConst.capacities.contains(capacity)),
              labelInk.count <= 128, labelInk.allSatisfy({ (2...4096).contains($0.count) && $0.count.isMultiple(of: 2) }),
              labelInk.reduce(0, { $0 + $1.count }) <= 32768 else {
            throw DecodingError.dataCorruptedError(forKey: .tailFrames, in: c, debugDescription: "Invalid roll metadata")
        }
    }
}

struct SeededRandom {
    var state: UInt64
    init(_ seed: UInt64) {
        state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double {
        Double(next() % 1_000_000) / 1_000_000
    }
    mutating func float(_ a: Float, _ b: Float) -> Float {
        a + Float(unit()) * (b - a)
    }
}

enum FocusStop: Int, Codable, CaseIterable, Identifiable {
    case near, meter, three, inf
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .near: "0.5m"
        case .meter: "1m"
        case .three: "3m"
        case .inf: "∞"
        }
    }
    var lens: Float {
        switch self {
        case .near: 0.15
        case .meter: 0.40
        case .three: 0.70
        case .inf: 1.0
        }
    }
}

enum ISOStop: Int, CaseIterable, Identifiable {
    case iso50 = 50
    case iso100 = 100
    case iso200 = 200
    case iso400 = 400
    case iso800 = 800
    case iso1600 = 1600
    case iso3200 = 3200
    var id: Int { rawValue }
    var title: String { "\(rawValue)" }
}

enum ShutterSpeed: Int, Codable, CaseIterable, Identifiable {
    case s1, s2, s4, s8, s15, s30, s60, s125, s250, s500, s1000
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .s1: "1"
        case .s2: "2"
        case .s4: "4"
        case .s8: "8"
        case .s15: "15"
        case .s30: "30"
        case .s60: "60"
        case .s125: "125"
        case .s250: "250"
        case .s500: "500"
        case .s1000: "1000"
        }
    }
    var denominator: Int32 {
        switch self {
        case .s1: 1
        case .s2: 2
        case .s4: 4
        case .s8: 8
        case .s15: 15
        case .s30: 30
        case .s60: 60
        case .s125: 125
        case .s250: 250
        case .s500: 500
        case .s1000: 1000
        }
    }
}

/// Missing values are automatic. Store the shutter denominator rather than
/// an enum ordinal so a future dial reordering cannot change the exposure.
struct ManualSettings: Codable, Equatable {
    var iso: Int?
    var shutterDenominator: Int32?
    var lens: Float?
    var aperture: Float?
    var ev: Float
}

/// A lesson temporarily borrows the camera, never the paid roll or its quota.
/// The roll itself remains in the normal library, including its armed frame.
struct ParkedCamera: Codable, Equatable {
    let rollID: UUID?
    let manual: ManualSettings?
    let ev: Float
    let flash: Bool
    let zoom: Double
}

// The photo index and paper wallet are separate atomic files. The cumulative
// target can be applied again after a crash without spending a second sheet.
struct PaperDebit: Codable, Equatable {
    let grant: String
    let writer: String
    let total: Int
}

struct PersistStore: Codable, Equatable {
    var returnTicketIssued: Bool? = nil
    var pendingRollRemovals: [UUID]? = nil
    var rolls: [Roll]
    var currentRollId: UUID?
    var flashOn: Bool
    var soundOn: Bool
    var hapticOn: Bool
    var softHaptics: Bool?
    var ambientSound: Bool?
    var proRAW: Bool?
    // Legacy stores wrote false even when the user never touched the switch.
    var proRAWDefaultOn: Bool? = nil
    var prefersProRAW: Bool { proRAWDefaultOn == true ? (proRAW ?? true) : true }
    var hasSeenHint: Bool
    var hasSeenBlackHint: Bool?
    var hasSeenDarkboxHint: Bool?
    var hasSeenAlbumHint: Bool?
    var hasSeenEVHint: Bool?
    var hasSeenFlashHint: Bool?
    var hasSeenManualHint: Bool?
    var hasSeenRewindHint: Bool?
    var hasSeenExportHint: Bool?
    var hasSeenKeepHint: Bool?
    var autoExportPrints: Bool?
    var manualMode: Bool?
    var manualSettings: ManualSettings? = nil
    var strictMode: Bool?
    var hasCompletedOnboarding: Bool?
    var tutorialMaskDismissed: Bool?
    var guideRollID: UUID? = nil
    var parkedCamera: ParkedCamera? = nil
    var showsGrid: Bool? = nil
    var lensLock: Bool? = nil
    var autoMacro: Bool? = nil
    var stereoPrinted: Set<UUID>? = nil
    var stereoUsed: Int? = nil
    var pendingPaperDebits: [PaperDebit]? = nil
    var ticketReceipts: [String: Int]? = nil
    var loadsThisMonth: Int?
    var loadMonthStamp: String?
    var skipTickets: Int? = nil
    var skipGranted: Int? = nil
    var skipPurchased: Int? = nil
    var skipGrantQuota: Int? = nil
    var skipCloudUpdatedAt: TimeInterval? = nil
    var ticketJournal: TicketJournal? = nil
}

struct SkipCloudLedger: Codable, Equatable {
    var skipPurchased: Int
    var skipGranted: Int
    var skipGrantQuota: Int
    var loadMonthStamp: String
    var updatedAt: TimeInterval
    var ticketReceipts: [String: Int]? = nil
}

// Each installation writes its own KVS key. Only the opening balance comes
// from a dated, pre-journal snapshot. Never sum two copies of that balance.
struct TicketJournal: Codable, Equatable {
    static let prefix = "halfcam.tickets.v2."

    struct Entry: Codable, Equatable {
        let sequence: Int
        let delta: Int
    }

    struct Part: Codable, Equatable {
        var opening: SkipCloudLedger?
        var entries: [String: Entry] = [:]
        var month = ""
        var quota = 0
        var used = 0

        mutating func merge(_ other: Part) {
            if var incoming = other.opening {
                if let prior = opening {
                    let newer = incoming.updatedAt > prior.updatedAt ? incoming : prior
                    let older = incoming.updatedAt > prior.updatedAt ? prior : incoming
                    incoming = newer
                    // Pre-sync installs have no date. Retain the larger starting
                    // credit once, never add both copies or replay old receipts.
                    if older.updatedAt == 0 {
                        incoming.skipPurchased = max(older.skipPurchased, newer.skipPurchased)
                    }
                    var receipts = newer.ticketReceipts ?? [:]
                    receipts.merge(older.ticketReceipts ?? [:], uniquingKeysWith: min)
                    incoming.ticketReceipts = receipts.isEmpty ? nil : receipts
                }
                opening = incoming
            }
            // A verified purchase or refund can be delivered on multiple devices.
            entries.merge(other.entries) { a, b in
                a.sequence != b.sequence ? (a.sequence < b.sequence ? a : b) : (a.delta <= b.delta ? a : b)
            }
            if month < other.month { month = other.month; quota = 0; used = 0 }
            if month == other.month {
                quota = max(quota, other.quota)
                used = max(used, other.used)
            }
        }

        var valid: Bool {
            guard (0...6).contains(quota), (0...6).contains(used) else { return false }
            for (key, event) in entries {
                guard key.count > 1, (1...1_000_000_000).contains(event.sequence) else { return false }
                switch key.first {
                case "+": guard (1...50000).contains(event.delta) else { return false }
                case "-": guard (-50000 ... -1).contains(event.delta) else { return false }
                case "s": guard event.delta == -1 else { return false }
                default: return false
                }
            }
            guard let opening else { return true }
            return (0...100_000_000).contains(opening.skipPurchased)
                && (0...6).contains(opening.skipGranted) && (0...6).contains(opening.skipGrantQuota)
        }
    }

    private(set) var parts: [String: Part] = [:]
    var writer = UUID().uuidString
    var key: String { Self.prefix + writer }
    var own: Part { parts[writer] ?? Part() }

    mutating func importLegacy(_ ledger: SkipCloudLedger) {
        let incoming = Part(opening: ledger)
        guard incoming.valid else { return }
        parts[writer, default: Part()].merge(incoming)
    }

    mutating func receive(_ values: [String: Any]) {
        for (key, value) in values where key.hasPrefix(Self.prefix) {
            let id = String(key.dropFirst(Self.prefix.count))
            guard UUID(uuidString: id)?.uuidString == id, let data = value as? Data,
                  let part = try? JSONDecoder().decode(Part.self, from: data), part.valid else { continue }
            parts[id, default: Part()].merge(part)
        }
    }

    mutating func grant(month: String, quota: Int) {
        parts[writer, default: Part()].merge(Part(month: month, quota: quota))
    }

    // A logical sequence preserves causal order even if a phone's clock is wrong.
    private mutating func append(_ key: String, delta: Int) {
        let sequence = parts.values.reduce(0) { max($0, $1.entries.values.map(\.sequence).max() ?? 0) } + 1
        parts[writer, default: Part()].entries[key] = Entry(sequence: sequence, delta: delta)
    }

    mutating func record(_ count: Int, transaction: String?) {
        append((count > 0 ? "+" : "-") + (transaction ?? UUID().uuidString), delta: count)
    }

    mutating func spend(roll: UUID, free: Bool, month: String) {
        if free {
            grant(month: month, quota: 0)
            parts[writer, default: Part()].used += 1
        } else {
            append("s" + roll.uuidString, delta: -1)
        }
    }

    func balance(month: String) -> SkipCloudLedger {
        var combined = Part()
        var used = 0
        // Stable ordering breaks ties between legacy snapshots.
        for key in parts.keys.sorted() {
            guard let part = parts[key] else { continue }
            combined.merge(part)
            if part.month == month { used += part.used }
        }
        let base = combined.opening
        var paid = base?.skipPurchased ?? 0
        var receipts = base?.ticketReceipts ?? [:]
        let sameMonth = base?.loadMonthStamp == month
        let legacyQuota = sameMonth ? base?.skipGrantQuota ?? 0 : 0
        let quota = max(legacyQuota, combined.month == month ? combined.quota : 0)
        if sameMonth { used += max(0, legacyQuota - (base?.skipGranted ?? 0)) }
        for (key, event) in combined.entries.sorted(by: {
            ($0.value.sequence, $0.key) < ($1.value.sequence, $1.key)
        }) {
            let id = String(key.dropFirst())
            switch key.first {
            case "+":
                guard receipts[id] == nil else { continue }
                receipts[id] = event.delta
            case "-":
                guard receipts[id] != 0 else { continue }
                receipts[id] = 0
            case "s": break
            default: continue
            }
            paid = max(0, paid + event.delta)
        }
        return SkipCloudLedger(skipPurchased: paid, skipGranted: max(0, quota - used),
                               skipGrantQuota: quota, loadMonthStamp: month,
                               updatedAt: base?.updatedAt ?? 0, ticketReceipts: receipts)
    }
}

// One unit of wear corresponds to one exposure. Less frequent controls
// have their own usage curves, independent of the shutter counter.
enum CameraUse: String, CaseIterable {
    case advance, rewind, mode, mx, latch

    var weight: Int {
        switch self {
        case .advance: 1
        case .rewind: 36
        case .mode: 8
        case .mx: 12
        case .latch: 24
        }
    }
}

struct FinishWear: Equatable {
    let tier: MembershipTier
    let seed: UInt64
    let level: Double
    var contacts: [Int] = []
    var toothTravel: [Int] = []
    var measuredStarts: [Int] = []
    var pressureGrid: [Int] = []
    var vertical: Double = 0
    var oil: Double = 0
    var drag: Double = 0
    var slideWear: Double = 0

    func lacquerWear(cell: Int) -> Double {
        guard pressureGrid.indices.contains(cell) else { return 0 }
        return min(level, Self.depth(36 + min(25_000, pressureGrid[cell]) * 3))
    }
    var thumb: Double = 0
    var windingSide: Double = 0
    var oxidation: Double = 0
    var dust: Double = 0

    // In local wheel coordinates, sector zero starts at the right edge.
    static func sector(_ angle: Double) -> Int {
        let wrapped = angle.truncatingRemainder(dividingBy: 2 * .pi)
        return (Int((wrapped * 4 / .pi).rounded()) + 8) % 8
    }

    // Centred on the actual 18 grooves. UIKit angles start at three o'clock.
    static func tooth(_ angle: Double) -> Int {
        let turn = angle.truncatingRemainder(dividingBy: 2 * .pi)
        return (Int(((turn + .pi / 2) * 9 / .pi).rounded()) + 18) % 18
    }

    // Permanent loss follows cumulative local travel. Changing grip can move the
    // brightest reflection, but cannot restore paint on a previously worn tooth.
    func abrasion(at angle: Double) -> Double {
        guard level > 0 else { return 0 }
        var dose = 0.0
        for (sector, count) in contacts.enumerated() where count > 0 {
            let d = angle - Double(sector) * .pi / 4
            // Keep the eight-way grip statistic, but only estimate abrasion for
            // starts which do not already contribute a measured contact patch.
            let measured = measuredStarts.indices.contains(sector) ? measuredStarts[sector] : 0
            dose += Double(max(0, count - measured)) * pow((1 + cos(d)) / 2, 14)
        }
        if toothTravel.count == 18 {
            let i = Self.tooth(angle)
            let neighbors = Double(toothTravel[(i + 17) % 18]) + Double(toothTravel[(i + 1) % 18])
            dose += (Double(toothTravel[i]) + 0.26 * neighbors) * 0.028
        }
        let local = Self.depth(36 + Int(min(100_000, dose * 1.45)))
        return 0.14 * level + 0.86 * min(level, local)
    }

    func pressure(at angle: Double, fallback: Double) -> Double {
        let broad = sectorPressure(at: angle, fallback: fallback)
        guard toothTravel.count == 18, let peak = toothTravel.max(), peak > 0 else { return broad }
        let i = Self.tooth(angle)
        let adjacent = toothTravel[(i + 17) % 18] + toothTravel[(i + 1) % 18]
        let local = (Double(toothTravel[i]) + 0.32 * Double(adjacent)) / Double(peak)
        // A few new turns cannot erase years of coarser history.
        let travel = Double(toothTravel.reduce(0, +)) / 100
        let blend = 0.76 * travel / (40 + travel + 0.06 * Double(contacts.reduce(0, +)))
        return broad + (0.18 + 0.82 * min(1, local) - broad) * blend
    }

    private func sectorPressure(at angle: Double, fallback: Double) -> Double {
        let peak = contacts.max() ?? 0
        guard peak > 0 else { return fallback }
        let polish = contacts.enumerated().reduce(0.0) { accumulated, item in
            let distance = angle - Double(item.offset) * .pi / 4
            return accumulated + pow((cos(distance) + 1) / 2, 12) * Double(item.element) / Double(peak)
        }
        let blend = min(1, Double(contacts.reduce(0, +)) / 40)
        return fallback * (1 - blend) + (0.20 + 0.80 * min(1, polish)) * blend
    }

    // First roll stays pristine. Slow the rate of change on older bodies.
    static func depth(_ count: Int) -> Double {
        guard count > 36 else { return 0 }
        let stages: [(Int, Double)] = [(36, 0), (200, 0.13), (600, 0.29), (1600, 0.5),
                                      (3600, 0.73), (7200, 0.94)]
        for (a, b) in zip(stages, stages.dropFirst()) where count <= b.0 {
            return a.1 + (b.1 - a.1) * Double(count - a.0) / Double(b.0 - a.0)
        }
        return 1 - 0.06 * exp(-Double(count - 7200) / 7200)
    }
}

// Each installation publishes only its own contribution. Never send a combined
// total back to another device: replaying a notification must be idempotent.
struct BodyContribution: Codable, Equatable {
    static let prefix = "halfcam.wear.v1."
    let series: String
    let values: [String: Int]
    var key: String { Self.prefix + series }
    var revision: Int { values["_revision", default: 0] }
    var joined: Int { values["_joined", default: 0] }

    static let allowed: Set<String> = {
        var fields: Set<String> = ["_revision", "_joined"]
        for tier in MembershipTier.allCases {
            let t = tier.rawValue
            for prefix in ["", "first.", "service.", "pairs.", "priorWind.", "ev.up.", "ev.down.", "_epoch.", "left.", "right.", "middle.", "since.", "wipe.", "cleanBase."] {
                fields.insert(prefix + t)
            }
            for key in BodyHistory.contactKeys(t) { fields.insert(key) }
            for zone in BodySurface.allCases {
                fields.insert(zone.wipe(t))
                fields.insert(zone.base(t))
            }
            for action in CameraUse.allCases { fields.insert("use." + t + "." + action.rawValue) }
            for sector in 0..<8 { fields.insert("wheel." + t + "." + String(sector)) }
        }
        return fields
    }()

    var valid: Bool {
        guard series.utf8.count == 14, series.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }),
              joined > 0, revision > 0,
              values.allSatisfy({ Self.allowed.contains($0.key) && (0...9_999_999_999_999).contains($0.value) })
        else { return false }
        return MembershipTier.allCases.allSatisfy { tier in
            let shots = values[tier.rawValue, default: 0]
            return values["service." + tier.rawValue, default: 0] <= shots &&
                values["pairs." + tier.rawValue, default: 0] <= shots
        }
    }

    static func decode(_ data: Data, key: String) -> BodyContribution? {
        guard data.count <= 8192, let record = try? JSONDecoder().decode(Self.self, from: data),
              record.key == key, record.valid else { return nil }
        return record
    }
}

enum BodySurface: String, CaseIterable {
    case shutter, wheel, plate
    func wipe(_ t: String) -> String { "cloth." + rawValue + "." + t }
    func base(_ t: String) -> String { "base." + rawValue + "." + t }
    func dirt(_ t: String) -> String { "residue." + rawValue + "." + t }
}

struct BodyHistory {
    static func contactKeys(_ t: String) -> [String] {
        let teeth = (0..<18).map { "tooth.\(t).\($0)" }
        let pads = (0..<9).map { "pad.\(t).\($0)" }
        let starts = (0..<8).map { "measured.\(t).\($0)" }
        return teeth + pads + starts
    }

    private let defaults: UserDefaults
    private let installation: String
    private var local: [String: Int]
    private var counts: [String: Int]
    private var peers: [String: BodyContribution] = [:]
    private var serialRoot: String

    // One locally minted series per installation. No device or account identifiers.
    func serial(_ tier: MembershipTier) -> String {
        let finish: String
        switch tier {
        case .free: finish = "S"
        case .yearly: finish = "B"
        case .lifetime: finish = "G"
        }
        return "II-" + finish + "-" + serialRoot
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let key = "halfcam.bodySeries"
        if let saved = defaults.string(forKey: key), !saved.isEmpty {
            installation = saved
        } else {
            let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
            installation = String((0..<14).map { _ in alphabet[Int.random(in: alphabet.indices)] })
            defaults.set(installation, forKey: key)
        }
        serialRoot = installation
        local = defaults.dictionary(forKey: "halfcam.shutters") as? [String: Int] ?? [:]
        counts = local
        rebuild()
    }

    var contribution: BodyContribution {
        BodyContribution(series: installation, values: local)
    }

    mutating func join(at date: Date = Date()) {
        guard local["_joined"] == nil else { return }
        local["_joined"] = Int(date.timeIntervalSince1970 * 1000)
        saveLocal()
    }

    mutating func detach() {
        peers.removeAll()
        serialRoot = installation
        rebuild()
    }

    mutating func merge(_ incoming: [BodyContribution]) {
        guard local["_joined"] != nil else { return }
        for item in incoming where item.valid {
            if item.series == installation {
                // A restored backup can be older than this installation's own cloud record.
                if item.revision > contribution.revision { local = item.values }
            } else if item.revision > (peers[item.series]?.revision ?? 0) {
                peers[item.series] = item
            }
        }
        serialRoot = ([contribution] + peers.values).min {
            ($0.joined, $0.series) < ($1.joined, $1.series)
        }?.series ?? installation
        var changed = false
        for tier in MembershipTier.allCases {
            let epoch = "_epoch." + tier.rawValue
            let latest = peers.values.map { $0.values[epoch, default: 0] }.max() ?? 0
            if latest > local[epoch, default: 0] {
                resetLocal(tier)
                local[epoch] = latest
                changed = true
            }
            let t = tier.rawValue
            let wipe = "wipe." + t
            let generation = local[epoch, default: 0]
            let latestWipe = peers.values.filter { $0.values[epoch, default: 0] == generation }
                .map { $0.values[wipe, default: 0] }.max() ?? 0
            if latestWipe > local[wipe, default: 0] {
                clearCloth(t)
                local[wipe] = latestWipe
                local["cleanBase." + t] = local[t, default: 0]
                changed = true
            }
            for zone in BodySurface.allCases {
                let field = zone.wipe(t)
                let latest = peers.values.lazy.map(\.values).filter {
                    $0[epoch, default: 0] == generation && $0[wipe, default: 0] == latestWipe
                }.map { $0[field, default: 0] }.max() ?? 0
                if latestWipe == local[wipe, default: 0], latest > local[field, default: 0] {
                    local[field] = latest
                    local[zone.base(t)] = local[t, default: 0]
                    changed = true
                }
            }
        }
        if changed { saveLocal() }
        else {
            if defaults.dictionary(forKey: "halfcam.shutters") as? [String: Int] != local {
                defaults.set(local, forKey: "halfcam.shutters")
            }
            rebuild()
        }
    }

    private mutating func saveLocal() {
        if local["_joined"] != nil { local["_revision", default: 0] += 1 }
        defaults.set(local, forKey: "halfcam.shutters")
        rebuild()
    }

    private mutating func rebuild() {
        counts = local
        for tier in MembershipTier.allCases {
            let t = tier.rawValue
            for zone in BodySurface.allCases {
                counts[zone.dirt(t)] = Self.sinceCleaning(local, t, zone)
            }
            if let start = Self.startDay(local, t) { counts["since." + t] = start }
        }
        for item in peers.values {
            let other = item.values
            for tier in MembershipTier.allCases {
                let t = tier.rawValue
                for k in [t, "pairs." + t, "priorWind." + t] {
                    counts[k, default: 0] += other[k, default: 0]
                }
                let first = "first." + t
                if let date = other[first] { counts[first] = min(counts[first] ?? date, date) }
                // Old offline counters still contribute to the lifetime totals. Only
                // contact data from the latest refinishing generation may affect wear.
                let epoch = "_epoch." + t
                if other[epoch, default: 0] < local[epoch, default: 0] {
                    counts["service." + t, default: 0] += other[t, default: 0]
                    counts["priorWind." + t, default: 0] += other[key(tier, .advance), default: 0]
                    continue
                }
                if other["wipe." + t, default: 0] == local["wipe." + t, default: 0] {
                    for zone in BodySurface.allCases where other[zone.wipe(t), default: 0] == local[zone.wipe(t), default: 0] {
                        counts[zone.dirt(t), default: 0] += Self.sinceCleaning(other, t, zone)
                    }
                }
                if let start = Self.startDay(other, t) {
                    counts["since." + t] = min(start, counts["since." + t] ?? start)
                }
                for prefix in ["service.", "ev.up.", "ev.down.", "left.", "middle.", "right."] {
                    if let value = other[prefix + t] { counts[prefix + t, default: 0] += value }
                }
                for action in CameraUse.allCases {
                    let k = key(tier, action)
                    counts[k, default: 0] += other[k, default: 0]
                }
                for k in Self.contactKeys(t) {
                    if let value = other[k] { counts[k, default: 0] += value }
                }
                for sector in 0..<8 {
                    let k = "wheel." + t + "." + String(sector)
                    counts[k, default: 0] += other[k, default: 0]
                }
            }
        }
    }

    private static func sinceCleaning(_ v: [String: Int], _ t: String, _ zone: BodySurface) -> Int {
        let base = v[zone.base(t)] ?? v["cleanBase." + t] ?? v["service." + t] ?? 0
        return max(0, v[t, default: 0] - base)
    }

    private static func startDay(_ v: [String: Int], _ t: String) -> Int? {
        if let start = v["since." + t] { return start }
        guard v["service." + t] == nil else { return nil }
        return v["first." + t].map { $0 / 86400 }
    }

    private mutating func clearCloth(_ t: String) {
        for zone in BodySurface.allCases {
            local.removeValue(forKey: zone.wipe(t))
            local.removeValue(forKey: zone.base(t))
        }
    }

    mutating func wipe(_ zone: BodySurface, on tier: MembershipTier) {
        let t = tier.rawValue
        guard finish(tier, surface: zone).dust > 0 else { return }
        local[zone.wipe(t), default: 0] += 1
        local[zone.base(t)] = local[t, default: 0]
        saveLocal()
    }

    mutating func clean(_ tier: MembershipTier) {
        let t = tier.rawValue
        guard finish(tier).dust > 0 else { return }
        clearCloth(t)
        local["wipe." + t, default: 0] += 1
        local["cleanBase." + t] = local[t, default: 0]
        saveLocal()
    }

    // Value-only copy for inspection. Preserve the serial and never write service history.
    var factoryPreview: BodyHistory {
        var copy = self
        copy.counts = [:]
        return copy
    }

    var total: Int { MembershipTier.allCases.reduce(0) { $0 + shots($1) } }
    func shots(_ tier: MembershipTier) -> Int { counts[tier.rawValue, default: 0] }
    func wear(_ tier: MembershipTier) -> Int { shots(tier) - counts["service." + tier.rawValue, default: 0] }
    private func key(_ tier: MembershipTier, _ action: CameraUse) -> String {
        "use.\(tier.rawValue).\(action.rawValue)"
    }

    func finish(_ tier: MembershipTier, _ action: CameraUse? = nil, now: Date = Date(), surface: BodySurface? = nil) -> FinishWear {
        let age = wear(tier)
        let uses = action.map { counts[key(tier, $0), default: 0] } ?? age
        let weighted = Double(max(0, uses)) * Double(action?.weight ?? 1)
        // Prevent a jump on frame 37 even if a control was used heavily.
        let ramp = min(1, max(0, Double(age) - 36) / 164)
        let depth = action == nil ? FinishWear.depth(age) : ramp * FinishWear.depth(Int(min(100_000, weighted)))
        let seed = serial(tier).utf8.reduce(UInt64(71)) { ($0 &* 131) &+ UInt64($1) }
        var result = FinishWear(tier: tier, seed: seed, level: depth)
        if (action == nil || action == .advance) && depth > 0 {
            let t = tier.rawValue
            let day = Int(now.timeIntervalSince1970 / 86400)
            let days = max(0, day - (counts["since." + t] ?? day))
            result.oxidation = (1 - exp(-Double(days) / 270)) * min(1, depth * 3)
            let region = surface ?? (action == .advance ? BodySurface.wheel : nil)
            let residue = region.map { counts[$0.dirt(t), default: 0] }
                ?? BodySurface.allCases.map { counts[$0.dirt(t), default: 0] }.max() ?? 0
            let use = Double(residue)
            result.oil = min(1, depth * 3) * (1 - exp(-use / 75))
            result.dust = min(1, depth * 4) * (1 - exp(-use / 420))
            let left = counts["left." + t, default: 0], right = counts["right." + t, default: 0]
            result.thumb = Double(right - left) / Double(max(32, left + right + counts["middle." + t, default: 0]))
        }
        if action == .advance && depth > 0 {
            result.measuredStarts = (0..<8).map { counts["measured.\(tier.rawValue).\($0)", default: 0] }
            result.toothTravel = (0..<18).map { counts["tooth.\(tier.rawValue).\($0)", default: 0] }
            result.contacts = (0..<8).map { counts["wheel.\(tier.rawValue).\($0)", default: 0] }
        }
        return result
    }

    func gripFinish(_ tier: MembershipTier) -> FinishWear {
        var result = finish(tier)
        let bins = finish(tier, .advance).contacts
        if bins.count == 8 {
            let bias = bins[7] + bins[0] + bins[1] - bins[3] - bins[4] - bins[5]
            result.windingSide = Double(bias) / Double(max(40, bins.reduce(0, +)))
        }
        return result
    }

    func shutterFinish(_ tier: MembershipTier) -> FinishWear {
        var result = finish(tier, surface: .shutter)
        let grid = (0..<9).map { counts["pad.\(tier.rawValue).\($0)", default: 0] }
        result.pressureGrid = grid
        result.vertical = Double(grid.suffix(3).reduce(0, +) - grid.prefix(3).reduce(0, +)) / Double(max(32, grid.reduce(0, +)))
        let up = counts["ev.up." + tier.rawValue, default: 0]
        let down = counts["ev.down." + tier.rawValue, default: 0]
        // Opposite EV strokes cancel direction, but both abrade the paint.
        result.slideWear = min(result.level, 1 - exp(-Double(up + down) / 85))
        result.drag = Double(up - down) / Double(max(40, up + down))
        return result
    }

    mutating func dragEV(_ tier: MembershipTier, upward: Bool) {
        local[(upward ? "ev.up." : "ev.down.") + tier.rawValue, default: 0] += 1
        saveLocal()
    }

    func firstShot(_ tier: MembershipTier) -> Date? {
        counts["first." + tier.rawValue].map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    func advances(_ tier: MembershipTier) -> Int {
        counts["priorWind." + tier.rawValue, default: 0] + counts[key(tier, .advance), default: 0]
    }

    func doubles(_ tier: MembershipTier) -> Int {
        counts["pairs." + tier.rawValue, default: 0]
    }

    func serviced(_ tier: MembershipTier) -> Bool {
        counts["service." + tier.rawValue] != nil
    }

    mutating func advance(_ tier: MembershipTier, sector: Int?, travel: [Int] = []) {
        if travel.count == 18 {
            for (i, units) in travel.enumerated() where units > 0 {
                local["tooth.\(tier.rawValue).\(i)", default: 0] += min(100, units)
            }
        }
        if let sector, (0..<8).contains(sector) {
            local["wheel.\(tier.rawValue).\(sector)", default: 0] += 1
            if travel.count == 18 {
                local["measured.\(tier.rawValue).\(sector)", default: 0] += 1
            }
        }
        touch(.advance, on: tier)
    }

    mutating func touch(_ action: CameraUse, on tier: MembershipTier) {
        local[key(tier, action), default: 0] += 1
        saveLocal()
    }

    mutating func record(_ tier: MembershipTier, at date: Date = Date(), completedMX: Bool = false, zone: Int? = nil) {
        let t = tier.rawValue
        if Self.startDay(local, t) == nil {
            local["since." + t] = Int(date.timeIntervalSince1970 / 86400)
        }
        if let zone, (0..<9).contains(zone) {
            local["pad.\(t).\(zone)", default: 0] += 1
            local[["left.", "middle.", "right."][zone % 3] + t, default: 0] += 1
        }
        if local[tier.rawValue, default: 0] == 0 { local["first." + tier.rawValue] = Int(date.timeIntervalSince1970) }
        if completedMX { local["pairs." + tier.rawValue, default: 0] += 1 }
        local[tier.rawValue, default: 0] += 1
        saveLocal()
    }
    mutating func polish(_ tier: MembershipTier) {
        resetLocal(tier)
        if local["_joined"] != nil { local["_epoch." + tier.rawValue, default: 0] += 1 }
        saveLocal()
    }

    private mutating func resetLocal(_ tier: MembershipTier) {
        let t = tier.rawValue
        clearCloth(t)
        for k in Self.contactKeys(t) { local.removeValue(forKey: k) }
        local["priorWind." + t, default: 0] += local[key(tier, .advance), default: 0]
        for sector in 0..<8 { local.removeValue(forKey: "wheel." + t + "." + String(sector)) }
        for direction in ["ev.up.", "ev.down."] { local.removeValue(forKey: direction + t) }
        for action in CameraUse.allCases { local.removeValue(forKey: key(tier, action)) }
        for field in ["left.", "middle.", "right.", "since.", "wipe.", "cleanBase."] {
            local.removeValue(forKey: field + t)
        }
        local["service." + t] = local[t, default: 0]
    }
}
