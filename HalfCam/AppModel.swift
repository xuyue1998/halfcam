import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Observation
import Photos
import UIKit

/// Only derived previews of finished, readable prints are eligible for removal.
struct LibraryStorage: Sendable {
    var total: Int64 = 0
    var originals: Int64 = 0
    var prints: Int64 = 0
    var previews: Int64 = 0
    var removed: Int64 = 0

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func measure(root: URL, rolls: [Roll], clear: Bool) -> Self {
        var originals = Set<String>(), prints = Set<String>()
        var candidates = [String: String]()
        for roll in rolls {
            let prefix = roll.id.uuidString + "/"
            for frame in roll.capturedFrames {
                originals.insert(prefix + frame.fileName)
                if let second = frame.secondExposure { originals.insert(prefix + second.fileName) }
                guard let name = frame.posFileName, !name.contains("/"), !name.isEmpty else { continue }
                let printKey = prefix + name
                prints.insert(printKey)
                guard roll.state == .ready, frame.developed else { continue }
                candidates[printKey + ".p360.jpg"] = name
                if let thumb = frame.thumbFileName, thumb == String(format: "%03d_thm.jpg", frame.index) {
                    candidates[prefix + thumb] = name
                    candidates[prefix + thumb + ".p360.jpg"] = name
                }
            }
        }
        var result = Self()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles]) else { return result }
        var verified = [String: Bool]()
        for case let url as URL in files {
            guard let info = try? url.resourceValues(forKeys: keys),
                  info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            let bytes = Int64(info.fileSize ?? 0)
            result.total += bytes
            let dir = url.deletingLastPathComponent()
            guard files.level == 3, dir.deletingLastPathComponent().lastPathComponent == "rolls" else { continue }
            let key = dir.lastPathComponent + "/" + url.lastPathComponent
            if originals.contains(key) { result.originals += bytes; continue }
            if prints.contains(key) { result.prints += bytes; continue }
            guard let name = candidates[key] else { continue }
            if clear {
                let printKey = dir.lastPathComponent + "/" + name
                if verified[printKey] == nil {
                    let source = dir.appendingPathComponent(name)
                    verified[printKey] = DevelopFiles(directory: dir, ticket: 0).canRebuildPreview(from: source)
                }
                if verified[printKey] == true, (try? FileManager.default.removeItem(at: url)) != nil {
                    result.total -= bytes
                    result.removed += bytes
                    continue
                }
            }
            result.previews += bytes
        }
        return result
    }
}

final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()

    private let previews = NSCache<NSString, UIImage>()
    private let displays = NSCache<NSString, UIImage>()
    private let negatives = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inflight: [String: Inflight] = [:]
    private var nextGeneration = 0
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private let imageWork = BoundedWorkQueue(name: "halfcam.images", maximumConcurrentOperations: 2)

    private init() {
        previews.countLimit = 80
        previews.totalCostLimit = 32 * 1024 * 1024
        displays.countLimit = 16
        displays.totalCostLimit = 64 * 1024 * 1024
        negatives.countLimit = 40
        negatives.totalCostLimit = 16 * 1024 * 1024
    }

    func preview(_ key: String) -> UIImage? { previews.object(forKey: key as NSString) }
    func display(_ key: String) -> UIImage? { displays.object(forKey: key as NSString) }
    func negative(_ key: String) -> UIImage? { negatives.object(forKey: key as NSString) }

    private var previewKeys = Set<String>()
    private var displayKeys = Set<String>()
    private var negativeKeys = Set<String>()

    func purge() {
        let tasks = lock.withLock {
            let tasks = inflight.values.map(\.task)
            inflight.removeAll()
            previewKeys.removeAll()
            displayKeys.removeAll()
            negativeKeys.removeAll()
            previews.removeAllObjects()
            displays.removeAllObjects()
            negatives.removeAllObjects()
            return tasks
        }
        // Cancellation handlers can synchronously call end(), which takes lock.
        for task in tasks { task.cancel() }
    }

    func purge(prefix: String) {
        let tasks = lock.withLock {
            let p = previewKeys.filter { $0.hasPrefix(prefix) }
            let d = displayKeys.filter { $0.hasPrefix(prefix) }
            let n = negativeKeys.filter { $0.hasPrefix(prefix) }
            previewKeys.subtract(p)
            displayKeys.subtract(d)
            negativeKeys.subtract(n)
            let flying = inflight.keys.filter { $0.hasSuffix(prefix) || $0.contains(prefix) }
            let tasks = flying.compactMap { inflight.removeValue(forKey: $0)?.task }
            for key in p { previews.removeObject(forKey: key as NSString) }
            for key in d { displays.removeObject(forKey: key as NSString) }
            for key in n { negatives.removeObject(forKey: key as NSString) }
            return tasks
        }
        for task in tasks { task.cancel() }
    }

    /// Do not cancel visible requests when responding to memory pressure.
    func trimMemory() {
        lock.withLock {
            previews.removeAllObjects()
            displays.removeAllObjects()
            negatives.removeAllObjects()
            previewKeys.removeAll()
            displayKeys.removeAll()
            negativeKeys.removeAll()
        }
        ci.clearCaches()
    }

    func loadPreview(
        key: String, url: URL, priority: TaskPriority = .userInitiated,
        writeDiskCache: Bool = true, fallback: URL? = nil
    ) async -> UIImage? {
        if let hit = preview(key) { return hit }
        return await coalesce("p:" + key, priority: priority, trace: "PreviewLoad") {
            if let hit = self.preview(key) { return hit }
            let result = await self.imageWork.run(priority: priority) {
                PerformanceTrace.measure("ImageDecode") { () -> UIImage? in
                    let disk = Self.previewDiskURL(for: url)
                    if writeDiskCache, FileManager.default.fileExists(atPath: disk.path),
                       let img = Self.decode(disk, maxSide: 360) { return img }
                    guard let img = Self.decode(url, maxSide: 360) ?? fallback.flatMap({ Self.decode($0, maxSide: 360) }) else { return nil as UIImage? }
                    if writeDiskCache { Self.writePreviewDisk(img, to: disk) }
                    return img
                }
            }
            if let img = result ?? nil {
                self.remember(.preview, key: key, image: img)
                return img
            }
            return nil
        }
    }

    func loadDisplay(key: String, url: URL, maxSide: CGFloat = 1200, fallback: URL? = nil,
                     cacheResult: Bool = true) async -> UIImage? {
        if let hit = display(key) { return hit }
        return await coalesce("d:" + key, priority: Task.currentPriority, trace: "DisplayLoad") {
            if let hit = self.display(key) { return hit }
            let result = await self.imageWork.run(priority: Task.currentPriority) {
                PerformanceTrace.measure("ImageDecode") {
                    Self.decode(url, maxSide: maxSide) ?? fallback.flatMap { Self.decode($0, maxSide: maxSide) }
                }
            }
            guard let img = result ?? nil else { return nil }
            if cacheResult { self.remember(.display, key: key, image: img) }
            return img
        }
    }

    func loadNegative(key: String, url: URL, fallback: URL? = nil) async -> UIImage? {
        if let hit = negative(key) { return hit }
        return await coalesce("n:" + key, trace: "NegativeLoad") {
            if let hit = self.negative(key) { return hit }
            // Await the shared preview BEFORE occupying a worker. This also avoids
            // a nested bounded-queue deadlock when all workers need a preview.
            guard let pos = await self.loadPreview(key: key, url: url, fallback: fallback), !Task.isCancelled else { return nil }
            let result = await self.imageWork.run(priority: Task.currentPriority) {
                PerformanceTrace.measure("NegativeTransform") { () -> UIImage? in
                    guard let ciImg = CIImage(image: pos) else { return nil as UIImage? }
                    let inverted = ciImg.applyingFilter("CIColorInvert")
                    let hue = inverted.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: -0.49])
                    let mapped = hue.applyingFilter(
                        "CIColorControls",
                        parameters: [kCIInputSaturationKey: 0.72, kCIInputContrastKey: 1.05]
                    )
                    guard let cg = self.ci.createCGImage(mapped, from: mapped.extent) else { return nil }
                    return UIImage(cgImage: cg)
                }
            }
            guard let img = result ?? nil else { return nil }
            self.remember(.negative, key: key, image: img)
            return img
        }
    }

    private struct Inflight {
        let gen: Int
        let task: Task<UIImage?, Never>
        var waiters: Int
    }

    private enum CacheKind { case preview, display, negative }

    private func remember(_ kind: CacheKind, key: String, image: UIImage) {
        guard !Task.isCancelled else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !Task.isCancelled else { return }
        switch kind {
        case .preview: previewKeys.insert(key)
        case .display: displayKeys.insert(key)
        case .negative: negativeKeys.insert(key)
        }
        switch kind {
        case .preview: previews.setObject(image, forKey: key as NSString, cost: Self.cost(image))
        case .display: displays.setObject(image, forKey: key as NSString, cost: Self.cost(image))
        case .negative: negatives.setObject(image, forKey: key as NSString, cost: Self.cost(image))
        }
    }

    private func coalesce(
        _ key: String,
        priority: TaskPriority = .userInitiated,
        trace: StaticString,
        work: @escaping @Sendable () async -> UIImage?
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let started = start(key, priority: priority, work: work)
        let waiter = ImageWaiter()
        let state = PerformanceTrace.begin(trace)
        defer { PerformanceTrace.end(trace, state) }
        return await withTaskCancellationHandler {
            defer { waiter.finish { self.end(key, gen: started.gen) } }
            let img = await started.task.value
            return Task.isCancelled ? nil : img
        } onCancel: {
            waiter.finish { self.end(key, gen: started.gen) }
        }
    }

    private func start(
        _ key: String,
        priority: TaskPriority,
        work: @escaping @Sendable () async -> UIImage?
    ) -> Inflight {
        lock.lock()
        defer { lock.unlock() }
        if var existing = inflight[key] {
            // Awaiting task.value escalates the shared Swift task's priority.
            // Restarting it here duplicates ImageIO work and transient allocations.
            existing.waiters += 1
            inflight[key] = existing
            return existing
        }
        let task = Task.detached(priority: priority, operation: work)
        nextGeneration &+= 1
        let gen = nextGeneration
        let entry = Inflight(gen: gen, task: task, waiters: 1)
        inflight[key] = entry
        return entry
    }

    private static func previewDiskURL(for url: URL) -> URL {
        URL(fileURLWithPath: url.path + ".p360.jpg")
    }

    private static func writePreviewDisk(_ image: UIImage, to url: URL) {
        guard let data = image.jpegData(compressionQuality: 0.82) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func end(_ key: String, gen: Int) {
        let unused: Task<UIImage?, Never>? = lock.withLock {
            guard inflight[key]?.gen == gen else { return nil }
            inflight[key]?.waiters -= 1
            if inflight[key]?.waiters == 0 {
                return inflight.removeValue(forKey: key)?.task
            }
            return nil
        }
        unused?.cancel()
    }

    static func decodeExport(_ url: URL, maxSide: CGFloat) -> UIImage? {
        decode(url, maxSide: maxSide)
    }

    private static func decode(_ url: URL, maxSide: CGFloat) -> UIImage? {
        guard maxSide.isFinite, maxSide > 0, maxSide <= 8192 else { return nil }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
        return thumbnail(src, maxSide: maxSide)
    }

    // First exposures are private. Never put this image in the album or disk cache.
    static func mxReference(at url: URL) async -> UIImage? {
        let load = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard !Task.isCancelled, let file = try? Data(contentsOf: url, options: .mappedIfSafe),
                  !Task.isCancelled, let data = FrameCrypto.open(file), !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData,
                      [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            return thumbnail(source, maxSide: 1024)
        }
        return await withTaskCancellationHandler { await load.value } onCancel: { load.cancel() }
    }

    private static func thumbnail(_ src: CGImageSource, maxSide: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide)
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func cost(_ image: UIImage) -> Int {
        if let cg = image.cgImage { return max(1, cg.bytesPerRow * cg.height) }
        let w = Int(image.size.width * image.scale)
        let h = Int(image.size.height * image.scale)
        return max(1, w * h * 4)
    }
}

private final class ImageWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func finish(_ work: () -> Void) {
        let shouldFinish = lock.withLock {
            if finished { return false }
            finished = true
            return true
        }
        if shouldFinish { work() }
    }
}

@Observable
@MainActor
final class AppModel {
    var rolls: [Roll] = [] {
        didSet {
            cachedPrintTotals = nil
            albumIndex = nil
            albumRevision &+= 1
        }
    }
    @ObservationIgnored private var albumIndex: (excluded: UUID?, indices: [Int])?
    @ObservationIgnored private(set) var albumRevision: UInt64 = 0
    @ObservationIgnored private var cachedPrintTotals: (excluded: UUID?, rolls: Int, prints: Int)?
    @ObservationIgnored private var exportAudit: Task<ExportAudit, Never>?
    var currentRollId: UUID?
    var flashOn = false
    var soundOn = true
    var hapticOn = true
    var softHaptics = false
    var ambientSound = true
    var strictMode = true
    var hasSeenHint = false
    var hasSeenBlackHint = false
    var hasSeenDarkboxHint = false
    var hasSeenAlbumHint = false
    var hasSeenEVHint = false
    var hasSeenFlashHint = false
    var hasSeenManualHint = false
    private var returnTicketIssued = false
    var hasSeenRewindHint = false
    var hasSeenExportHint = false
    var hasSeenKeepHint = false
    var autoExportPrints = false
    var exportBusy = false
    let feedback = FeedbackCenter()
    var hasCompletedOnboarding = false
    var tutorialMaskDismissed = false
    private(set) var guideRollID: UUID?
    private var parkedCamera: ParkedCamera?
    var showsGrid = false { didSet { if showsGrid != oldValue { persistSoon() } } }
    var albumFocusID: UUID?
    var albumLessonID: UUID?

    func exploreGuideAlbum() {
        guard let id = tutorialDumpRollId else { return }
        completeOnboarding()
        guard !isOnboarding else { return }
        albumAnchor = id
        albumLessonID = id
        hasSeenAlbumHint = false
        hasSeenExportHint = false
        persistSoon()
    }
    var pendingPickupID: UUID?
    var backupOfferID: UUID?
    @ObservationIgnored var albumAnchor: UUID?
    var lastAlbumPages: [UUID: Int] = [:]
    var autoMacro = true
    var pendingLoadRoll = false
    var guideMenu = false
    var guideIntroduction = false
    private(set) var returningGuidePending = false
    private static let returningGuideKey = "halfcam.guide.returning." + ReleaseNotes.version
    var firstFormalRoll: Bool {
        tutorialDumpRollId != nil && parkedCamera?.rollID == nil && !rolls.contains { !$0.isTutorial }
    }
    var showPaywall = false
    var stereoOffer = false
    private(set) var stereoPrinted = Set<UUID>()
    private(set) var stereoUsed = 0
    private var pendingPaperDebits: [PaperDebit] = []

    var paperDebitPending: Bool {
        guard !pendingPaperDebits.isEmpty, let debit = membership.nextPaperDebit else { return false }
        return pendingPaperDebits.contains(debit)
    }

    func retryPaperDebits() {
        guard !pendingPaperDebits.isEmpty, !persistenceReadFailed, !waitingForFirstUnlock else { return }
        let remaining = pendingPaperDebits.filter { !membership.settlePaper($0) }
        if remaining != pendingPaperDebits {
            pendingPaperDebits = remaining
            persist(synchronous: false)
        }
    }
    var paperLeft: Int? { AppConst.paperLimit(tier).map { max(0, $0 - stereoUsed) + membership.paperBalance } }

    func printStereo(roll: Roll, frame: Frame, depth: StereoDepth, settings: StereoSettings) async throws {
        rolloverMonth()
        guard !exportBusy, !persistenceReadFailed, !waitingForFirstUnlock,
              tier != .free || !settings.requiresMembership,
              paperLeft != 0 || stereoPrinted.contains(frame.id),
              let source = exportJPEGURL(roll: roll, frame: frame) else { throw StereoError.image }
        exportBusy = true
        defer { exportBusy = false }
        retryPaperDebits()
        let debit = membership.nextPaperDebit
        if let limit = AppConst.paperLimit(tier), stereoUsed >= limit, !stereoPrinted.contains(frame.id) {
            guard let debit, !pendingPaperDebits.contains(debit) else { throw StereoError.image }
        }
        try await StereoExport.save(source: source, depth: depth, settings: settings,
                                    marks: FilmEdgeMarks(roll: roll, frames: [frame]))
        rolloverMonth()
        UsageAnalytics.shared.record(.stereo_saved)
        if stereoPrinted.insert(frame.id).inserted {
            if let limit = AppConst.paperLimit(tier), stereoUsed >= limit, let debit {
                // Commit the exact debit with the reprint marker before touching the wallet.
                pendingPaperDebits.append(debit)
                persistNow()
                guard !lastPersistenceFailed else {
                    pendingPaperDebits.removeLast()
                    stereoPrinted.remove(frame.id)
                    return
                }
                retryPaperDebits()
            } else {
                stereoUsed += 1
                persistNow()
            }
        }
    }

    private(set) var requestedCapacity: Int?
    var presentingLoadRoll = false
    var loadsThisMonth = 0
    var loadMonthStamp = ""
    var skipGranted = 0
    var skipPurchased = 0
    private var ticketReceipts: [String: Int] = [:]
    var skipGrantQuota = 0
    private var skipCloudUpdatedAt: TimeInterval = 0
    private var ticketJournal = TicketJournal()

    var skipTickets: Int { skipGranted + skipPurchased }
    let membership = Entitlements.shared
    var pipelineRunning = false
    private(set) var developRuns: [UUID: DevelopRun] = [:]
    private var developQueue: [UUID] = []
    private var activeDevelopID: UUID?
    private var waitingForFirstUnlock = false
    private(set) var libraryReady = false
    @ObservationIgnored private var libraryTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDarkboxOpen = false
    private var memoryCooldown: ContinuousClock.Instant?
    var manualMode = false
    var shutterAuto = true
    var isoAuto = true
    var isoValue: Int = 400
    var focusAuto = true
    var shutter: ShutterSpeed = .s125
    var aperture: Float?
    var focusLens: Float = 1
    var ev: Float = 0
    var showDarkbox = false
    var showAlbum = false
    var showDarkroom = false
    var showSettings = false
    var language: AppLanguage = L10n.shared.language {
        didSet {
            guard language != oldValue else { return }
            L10n.shared.language = language
        }
    }
    var ritualRollId: UUID?
    var isCapturing = false
    var camera = CameraSession()
    private(set) var proRAW = true
    private var persistTask: Task<Void, Never>?
    @ObservationIgnored private let indexWriter = LibraryIndexWriter()
    @ObservationIgnored private var pendingEdit: (edit: LibraryEdit, receipt: LibraryIndexWriter.Receipt)?
    private(set) var submittingRolls = Set<UUID>()
    @ObservationIgnored private var committingShot = false
    private var persistenceReadFailed = false
    @ObservationIgnored private var cachedSupportDirectory: URL?
    @ObservationIgnored private var coverWarmup: Task<Void, Never>?
    @ObservationIgnored private var coverWarmupPriority: TaskPriority?
    @ObservationIgnored private var warmedCovers = false
    @ObservationIgnored private var preparingPreview = true

    var currentRoll: Roll? {
        get {
            guard let currentRollId else { return nil }
            return rolls.first { $0.id == currentRollId }
        }
        set {
            guard let newValue else {
                currentRollId = nil
                persistSoon()
                return
            }
            upsert(newValue)
            currentRollId = newValue.id
            persistSoon()
        }
    }

    var darkboxRolls: [Roll] {
        rolls.filter { roll in
            guard roll.state != .ready else { return false }
            if isOnboarding { return roll.id == guideRollID }
            return roll.id != guideRollID && roll.id != parkedCamera?.rollID
        }.sorted { $0.loadedAt > $1.loadedAt }
    }

    // A timeline turn only needs one roll. Avoid mapping the entire sorted
    // archive for each of the three pages that remain on screen.
    func albumRoll(id: UUID) -> Roll? {
        guard isOnboarding || id != guideRollID else { return nil }
        return rolls.first { $0.id == id && $0.state == .ready }
    }

    var albumRolls: [Roll] {
        let library = rolls
        let excluded = isOnboarding ? nil : guideRollID
        if let cached = albumIndex, cached.excluded == excluded {
            return cached.indices.map { library[$0] }
        }
        let indices = library.indices.filter { library[$0].state == .ready && library[$0].id != excluded }
            .sorted { a, b in
                (library[a].developedAt ?? library[a].loadedAt) > (library[b].developedAt ?? library[b].loadedAt)
            }
        albumIndex = (excluded, indices)
        return indices.map { library[$0] }
    }

    var bodyHistory = BodyHistory() {
        didSet {
            guard syncBodyHistory, oldValue.contribution.revision != bodyHistory.contribution.revision else { return }
            bodyUpload?.cancel()
            bodyUpload = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.flushBodyHistory()
            }
        }
    }
    private(set) var syncBodyHistory = false
    private(set) var bodySyncIssue = false
    private(set) var bodyCloudAvailable = false
    @ObservationIgnored private var bodyUpload: Task<Void, Never>?
    private static let bodyAccountKey = "halfcam.bodySync.account.v1"
    var tier: MembershipTier { membership.tier }

    var monthlyLimit: Int? { AppConst.monthlyLimit(tier) }

    var quotaExhausted: Bool {
        monthlyLimit.map { loadsThisMonth >= $0 } ?? false
    }

    func openMembership(capacity: Int? = nil, stereo: Bool = false) {
        stereoOffer = stereo
        rolloverMonth()
        requestedCapacity = capacity
        membership.clearNotice()
        showPaywall = true
    }

    func closeMembership() {
        stereoOffer = false
        showPaywall = false
        requestedCapacity = nil
        membership.clearNotice()
    }

    var canLoadRoll: Bool {
        guard !persistenceReadFailed else { return false }
        guard let cap = monthlyLimit else { return true }
        return loadsThisMonth < cap
    }

    func canUseCapacity(_ n: Int) -> Bool {
        AppConst.allowedCapacities(tier).contains(n)
    }

    var defaultCapacity: Int {
        let allowed = AppConst.allowedCapacities(tier)
        if allowed.contains(36) { return 36 }
        return allowed.last ?? 12
    }

    var isOnboarding: Bool { !hasCompletedOnboarding && !tutorialMaskDismissed }
    var guidePaused: Bool { !hasCompletedOnboarding && tutorialMaskDismissed }

    var guideRoll: Roll? {
        guard let guideRollID else { return nil }
        return rolls.first { $0.id == guideRollID && $0.isTutorial }
    }

    var tutorialDumpRollId: UUID? {
        guard isOnboarding, guideRoll?.state == .ready else { return nil }
        return guideRollID
    }

    var tutorialInProgress: Bool { isOnboarding && guideRollID != nil }
    var tutorialLocked: Bool { isOnboarding && currentRoll?.isTutorial != false }
    var canUnloadEarly: Bool {
        !isCapturing && !tutorialLocked && currentRoll?.allowsEarlyUnload(strict: strictMode) == true
    }

    var counterText: String {
        guard let roll = currentRoll else { return "--" }
        return roll.counter
    }

    init() {
        guard UIApplication.shared.isProtectedDataAvailable else {
            waitingForFirstUnlock = true
            persistenceReadFailed = true
            return
        }
        openLibrary()
    }

    private func openLibrary() {
        guard libraryTask == nil, !libraryReady else { return }
        persistenceReadFailed = true
        camera.discoverForLaunch()
        // Also runs on a headless processing launch. A scene task can be
        // cancelled on deactivation and must not own library recovery.
        libraryTask = Task { @MainActor in
            defer { libraryTask = nil }
            await load()
            guard UIApplication.shared.isProtectedDataAvailable else {
                waitingForFirstUnlock = true
                persistenceReadFailed = true
                return
            }
            finishOpeningLibrary()
            libraryReady = true
            if pendingDarkboxOpen {
                pendingDarkboxOpen = false
                openDarkboxFromNotify()
            }
        }
    }

    func waitForLibrary() async {
        await libraryTask?.value
    }

    private func finishOpeningLibrary() {
        recoverInterruptedRestore()
        guideIntroduction = isOnboarding && !persistenceReadFailed && guideRollID == nil && currentRollId == nil
            && !UserDefaults.standard.bool(forKey: "halfcam.introduction.seen")
        // New installations and active lessons already have their own guide.
        if !persistenceReadFailed {
            if isOnboarding {
                UserDefaults.standard.set(true, forKey: Self.returningGuideKey)
            } else {
                returningGuidePending = !UserDefaults.standard.bool(forKey: Self.returningGuideKey)
            }
        }
        if !pendingRollRemovals.isEmpty {
            // Re-establish the primary first when launch recovered from backup.
            persistNow()
            if !lastPersistenceFailed { retryRollCleanup() }
        }
        camera.setFlash(flashOn)
        camera.setProRAW(proRAW)
        camera.setAutoMacro(autoMacro)
        if manualMode { applyExposureMode(restoring: true) }
        if !rolls.contains(where: { $0.state == .developing }) {
            camera.prepareForPreview()
        }
        retryPaperDebits()
        membership.restoreTicketReceipts(ticketReceipts)
        listenSkipCloud()
        pullSkipCloud()
        membership.purchasedTickets = { [weak self] in self?.skipPurchased ?? 0 }
        membership.onSkipPackGranted = { [weak self] id, count in
            self?.addSkipTickets(count, transaction: id) ?? false
        }
        applyFeel(restoring: true)
        language = L10n.shared.language
        // Loading a roll prewarms its film/paper pair. Merely opening the camera
        // should not create a Metal spectral engine while the first preview starts.
        if let developing = darkboxRolls.first(where: { $0.state == .developing }) {
            ritualRollId = developing.id
            showDarkroom = true
        }
        for roll in rolls where roll.state == .waiting || roll.state == .developing {
            enqueueDevelop(roll.id)
            if roll.state == .waiting, !roll.isTutorial, let ready = roll.developReadyAt, ready > Date() {
                let film = FilmCatalog.recipe(id: roll.filmId)
                DevelopNotify.schedule(rollId: roll.id, filmName: film.name, at: ready)
            }
        }
        rolloverMonth()
        if isOnboarding, currentRollId == nil, guideRoll?.state == .waiting, !showDarkroom {
            showDarkbox = true
        }
        if tutorialDumpRollId != nil {
            showAlbum = true
        }
    }

    func resumeAfterPreview() async {
        // Permission prompts, simulators, and interrupted cameras may never
        // deliver a preview. Bound the delay for non-camera work in those cases.
        #if !targetEnvironment(simulator)
        if !showDarkroom, AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
            for _ in 0..<40 where !camera.previewing && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        #endif
        guard !Task.isCancelled else { return }
        preparingPreview = false
        Haptics.shared.resume()
        await Task.yield()
        guard !Task.isCancelled else { return }
        Soundboard.shared.preload()
        refreshLiveActivities()
        wakeDevelop()
        Task {
            await membership.refresh()
            retryPaperDebits()
        }
        // Camera preview owns launch. Once it is available, let the album
        // warm independently of PhotoKit authorization and the export audit.
        async let covers: Void = warmFirstAlbumScreen()
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled else { return }
        await reconcileExportedPrints()
        await covers
    }

    private func warmFirstAlbumScreen() async {
        guard !showAlbum, !warmedCovers, !Task.isCancelled, canWarmCovers else { return }
        await warmupAlbumCovers()
    }

    @discardableResult
    func rolloverMonth() -> Bool {
        guard !waitingForFirstUnlock else { return false }
        let rolled = resetMonthlyUsageIfNeeded(AppConst.monthStamp())
        syncSkipGrant()
        if rolled { persistSoon() }
        return rolled
    }

    // The ticket ledger shares the month stamp with local film and paper usage.
    // Advance all counters together before importing another device's grant.
    @discardableResult
    private func resetMonthlyUsageIfNeeded(_ stamp: String) -> Bool {
        guard loadMonthStamp != stamp else { return false }
        loadMonthStamp = stamp
        loadsThisMonth = 0
        stereoUsed = 0
        skipGranted = 0
        skipGrantQuota = 0
        return true
    }

    func syncSkipGrant() {
        guard !waitingForFirstUnlock else { return }
        let quota = AppConst.monthlySkipGrant(tier)
        guard quota > skipGrantQuota else { return }
        skipGranted += quota - skipGrantQuota
        skipGrantQuota = quota
        ticketJournal.grant(month: loadMonthStamp, quota: quota)
        persistSoon()
        pushSkipCloud()
    }

    func prepareRollIndex(whenIdle: Bool = false) {
        // Browsing the shelf is speculative. Keep the existing insertion fallback.
        guard !whenIdle || canWarmCovers else { return }
        guard UIApplication.shared.applicationState == .active, !persistenceReadFailed,
              !(memoryCooldown.map { $0 > .now } ?? false) else { return }
        indexWriter.prewarmForLoad()
    }

    func cancelRollIndexPreparation() {
        indexWriter.cancelPrewarm()
    }

    @discardableResult
    func loadRoll(
        film: FilmRecipe,
        grain: GrainLevel,
        leak: LeakLevel,
        diffusion: DiffusionLevel = .off,
        dateStamp: Bool,
        paperId: String = "",
        cameraFilter: String = "",
        capacity: Int = AppConst.capacity,
        name: String = "", ink: [Data] = [], assignmentID: String? = nil,
        isTutorial: Bool = false,
        needsLatchFeedback: Bool = true,
        rollID: UUID = UUID()
    ) async -> Bool {
        guard !persistenceReadFailed else {
            feedback.post(L("记录读取失败，请保留 App 并重试"), .library)
            return false
        }
        guard !isCapturing, currentRoll == nil, isTutorial == isOnboarding,
              !rolls.contains(where: { $0.id == rollID }) else { return false }
        if isTutorial {
            guard guideRollID == nil, capacity == AppConst.tutorialCapacity else { return false }
        } else {
            rolloverMonth()
            guard canLoadRoll, canUseCapacity(capacity) else { return false }
        }
        var roll = Roll(
            id: rollID,
            filmId: film.id,
            iso: film.iso,
            capacity: capacity,
            shotCount: 0,
            state: .shooting,
            grain: grain,
            leak: leak,
            diffusion: diffusion,
            dateStamp: dateStamp,
            paperId: paperId.isEmpty ? film.defaultPaperId : paperId,
            cameraFilter: cameraFilter,
            rollSeed: Int64.random(in: 1...9_000_000),
            loadedAt: Date(),
            rewindAt: nil,
            developedAt: nil,
            leaderConsumed: false,
            armed: false,
            frames: [],
            isTutorial: isTutorial
        )
        if !isTutorial {
            roll.tailFrames = Roll.tail(for: Int.random(in: 0..<100))
            roll.albumName = Roll.normalizedName(name)
            roll.labelInk = ink
            roll.assignmentID = assignmentID
        }
        guard await commitLibraryEdit(.load(roll)) else { return false }
        let filmId = film.id
        UsageAnalytics.shared.record(isTutorial ? .trial_load : .roll_load, film: FilmCatalog.recipe(id: roll.filmId).id, body: tier.rawValue, capacity: capacity)
        let paper = roll.paperId
        let ticket = hc_spk_generation()
        if ticket & 1 == 1, !pipelineRunning, ProcessInfo.processInfo.thermalState != .critical {
            DispatchQueue.global(qos: .utility).async {
                SpektraEngine.shared.warmUp(film: FilmCatalog.spkFilm(id: filmId), paper: paper, ticket: ticket)
            }
        }
        if needsLatchFeedback {
            Soundboard.shared.play("back")
            Haptics.shared.thud()
        }
        applyExposureMode()
        return true
    }

    func setManualMode(_ on: Bool) {
        guard manualMode != on else { return }
        manualMode = on
        bodyHistory.touch(.mode, on: tier)
        shutterAuto = true
        isoAuto = true
        isoValue = currentRoll?.iso ?? 400
        focusAuto = true
        aperture = nil
        applyExposureMode()
        if !on { persistSoon() }
    }

    func setShutterAuto() {
        guard !shutterAuto else { return }
        shutterAuto = true
        applyExposureMode()
    }

    func setShutter(_ value: ShutterSpeed) {
        guard shutterAuto || shutter != value else { return }
        shutter = value
        shutterAuto = false
        applyExposureMode()
    }

    func setISOAuto() {
        guard !isoAuto else { return }
        isoAuto = true
        applyExposureMode()
    }

    func setISOManual() {
        isoAuto = false
        isoValue = currentRoll?.iso ?? isoValue
        applyExposureMode()
    }

    func setISO(_ value: Int) {
        guard isoAuto || isoValue != value else { return }
        isoValue = value
        isoAuto = false
        applyExposureMode()
    }

    func setAperture(_ value: Float?) {
        guard manualMode, value != aperture else { return }
        if let value, !camera.apertureStops.contains(value) { return }
        aperture = value
        applyExposureMode()
    }

    func setFocusAuto() {
        guard !focusAuto else { return }
        focusAuto = true
        applyExposureMode()
    }

    func toggleFocusAuto() {
        focusAuto.toggle()
        applyExposureMode()
    }

    func setFocusLens(_ value: Float) {
        let next = CameraSession.clampLens(value)
        guard focusAuto || next != focusLens else { return }
        focusLens = next
        focusAuto = false
        applyExposureMode()
    }

    var focusDistanceLabel: String {
        if focusLens >= 0.97 { return "∞" }
        let d = CameraSession.focusDistance(slider: focusLens, minFocus: camera.currentMinFocusMeters)
        let n = CameraSession.formatFocus(d)
        return n == "∞" ? n : "\(n) m"
    }

    func setEV(_ value: Float) {
        let next = min(2, max(-2, value))
        guard next != ev else { return }
        ev = next
        applyExposureMode()
    }

    func applyExposureMode(restoring: Bool = false) {
        camera.setControls(.init(
            shutter: manualMode && !shutterAuto ? CMTime(value: 1, timescale: shutter.denominator) : nil,
            iso: manualMode && !isoAuto ? Float(isoValue) : nil,
            lens: manualMode && !focusAuto ? focusLens : nil,
            aperture: manualMode ? aperture : nil,
            ev: ev
        ))
        if manualMode && !restoring { persistSoon() }
    }

    var transportTension: CGFloat {
        guard let roll = currentRoll else { return 0.5 }
        guard roll.leaderConsumed else { return 0.76 }
        let filled = min(1, CGFloat(roll.shotCount) / CGFloat(max(1, roll.frameLimit)))
        return 0.19 + 0.52 * filled + 0.29 * pow(filled, 8)
    }

    func toggleAssignmentPrompts() {
        guard !isCapturing, !committingShot, var roll = currentRoll, roll.assignmentID != nil else { return }
        let previous = roll
        roll.promptsPaused = roll.promptsPaused == true ? nil : true
        currentRoll = roll
        persistNow()
        if lastPersistenceFailed { currentRoll = previous }
    }

    func wind(sector: Int? = nil, travel: [Int] = [], impact: CGFloat = 0.5) {
        guard !isCapturing else { return }
        guard var roll = currentRoll, roll.canWind else { return }
        let tension = Float(transportTension)
        if !roll.leaderConsumed {
            roll.leaderConsumed = true
        }
        roll.armed = true
        if roll.shotCount == 0 { UsageAnalytics.shared.record(roll.isTutorial ? .trial_wind : .roll_wind) }
        currentRoll = roll
        bodyHistory.advance(tier, sector: sector, travel: travel)
        let wear = Float(bodyHistory.finish(tier, .advance).level)
        let alloy: Float = tier == .free ? 0.014 : tier == .yearly ? -0.012 : 0
        let strike = Float(min(1, max(0, impact)))
        let rate = 1.035 - tension * 0.07 - wear * 0.045 + alloy + (strike - 0.5) * 0.056
        Soundboard.shared.play("wind", rate: rate)
        Haptics.shared.advance(wear: wear, tension: tension, impactSpeed: strike)
        hasSeenHint = true
        persist(synchronous: false)
    }

    func commitShot(_ data: Data, rollId: UUID, doubleExposure: Bool = false, zone: Int? = nil, position: Frame.Position? = nil) async -> Bool {
        guard !committingShot, !persistenceReadFailed, let roll = currentRoll,
              roll.id == rollId, roll.canShoot, !data.isEmpty else { return false }
        committingShot = true
        defer { committingShot = false }
        let shutterBody = tier
        let index = roll.shotCount + 1
        let frameID = UUID()
        let dir = rollDir(roll.id)
        let meter = camera.lastMeter
        let shotAt = Date()
        let shotUTCOffset = TimeZone.current.secondsFromGMT(for: shotAt)
        let saved = await Task.detached(priority: .userInitiated) { () -> URL? in
            let trace = PerformanceTrace.begin("PhotoWrite")
            defer { PerformanceTrace.end("PhotoWrite", trace) }
            do {
                // Never overwrite or roll back a negative from an earlier
                // attempt, including when the index was restored from backup.
                if let first = roll.pendingExposure {
                    let original = dir.appendingPathComponent(first.fileName)
                    guard FileManager.default.isReadableFile(atPath: original.path) else { return nil }
                }
                let pattern = roll.pendingExposure == nil ? "%03d.neg" : "%03d_mx.neg"
                let numbered = dir.appendingPathComponent(String(format: pattern, index))
                let url = FileManager.default.fileExists(atPath: numbered.path)
                    ? dir.appendingPathComponent("\(frameID.uuidString).neg") : numbered
                try Self.writeCaptureData(data, to: url)
                return url
            } catch {
                return nil
            }
        }.value
        guard let saved else { UsageAnalytics.shared.record(.shot_failed); return false }
        var committed = false
        defer {
            // Keep the capture guard until rollback is complete, so an
            // immediate retry cannot race cleanup of the same numbered file.
            if !committed, unlink(saved.path) != 0, errno != ENOENT {
                PerformanceTrace.event("PhotoRollbackFailed", id: PerformanceTrace.makeID())
            }
        }
        guard var live = currentRoll, live.id == rollId, live.canShoot,
              live.shotCount == roll.shotCount, live.pendingExposure == roll.pendingExposure else { return false }
        var frame = Frame(
            id: frameID,
            index: index,
            shotAt: shotAt,
            fileName: saved.lastPathComponent,
            posFileName: nil,
            thumbFileName: nil,
            leakStrength: 0,
            leakAngle: 0,
            leakHue: 0,
            developed: false,
            iso: meter.iso,
            shutter: meter.shutter,
            lens: meter.lens
        )
        frame.position = position
        frame.shotUTCOffset = shotUTCOffset
        frame.captureFormat = Frame.CaptureFormat.delivered(data, isRaw: meter.isRaw)
        if var first = live.pendingExposure {
            first.secondExposure = Frame.Exposure(id: frame.id, fileName: frame.fileName, shotAt: shotAt,
                                                  iso: frame.iso, shutter: frame.shutter, lens: frame.lens,
                                                  captureFormat: frame.captureFormat)
            live.frames.append(first)
            live.finishFrame()
        } else if doubleExposure && !live.isTutorial {
            live.pendingExposure = frame
        } else {
            live.frames.append(frame)
            live.finishFrame()
        }
        // Do not publish a consumed frame until both files are durable.
        committed = await withCheckedContinuation { continuation in
            persist(synchronous: false, edit: .shot(live)) { error in
                continuation.resume(returning: error == nil)
            }
        }
        if committed { bodyHistory.record(shutterBody, at: shotAt, completedMX: roll.pendingExposure != nil, zone: zone) }
        if committed {
            if roll.pendingExposure != nil { UsageAnalytics.shared.record(.mx_saved) }
            if live.pendingExposure == nil { recordFrame(live) }
        } else {
            UsageAnalytics.shared.record(.shot_failed)
        }
        return committed
    }

    private func recordFrame(_ roll: Roll) {
        if let last = roll.frames.last,
           last.captureFormat == .proRAW || last.secondExposure?.captureFormat == .proRAW,
           !roll.frames.dropLast().contains(where: { $0.captureFormat == .proRAW || $0.secondExposure?.captureFormat == .proRAW }) {
            UsageAnalytics.shared.record(.raw_saved)
        }
        if roll.shotCount == 1 { UsageAnalytics.shared.record(roll.isTutorial ? .trial_first : .roll_first) }
        if roll.isFull { UsageAnalytics.shared.record(roll.isTutorial ? .trial_full : .roll_full) }
    }

    func keepFirstExposure(_ id: UUID) async -> Bool {
        guard !isCapturing, !committingShot, !persistenceReadFailed,
              var live = currentRoll, live.canShoot, let first = live.pendingExposure,
              first.id == id,
              FileManager.default.isReadableFile(atPath: originalURL(rollId: live.id, fileName: first.fileName).path)
        else { return false }
        isCapturing = true
        committingShot = true
        defer { committingShot = false; isCapturing = false }
        live.frames.append(first)
        live.finishFrame()
        let saved: Bool = await withCheckedContinuation { continuation in
            persist(synchronous: false, edit: .shot(live)) { error in
                continuation.resume(returning: error == nil)
            }
        }
        if saved { recordFrame(live) } else { UsageAnalytics.shared.record(.shot_failed) }
        return saved
    }

    private nonisolated static func writeCaptureData(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    func rewind() {
        guard !isCapturing, let roll = currentRoll, roll.canRewind else { return }
        unload(roll)
        if currentRollId == nil { bodyHistory.touch(.rewind, on: tier) }
    }

    func forceUnload() {
        guard !isCapturing, canUnloadEarly, let roll = currentRoll else { return }
        unload(roll)
        if currentRollId == nil { UsageAnalytics.shared.record(.roll_early) }
        if currentRollId == nil, roll.shotCount > 0, !isOnboarding {
            showDarkbox = true
        }
    }

    // Keep the original in memory and on disk until the new index is durable.
    // Even an empty roll consumes its load allowance.
    private func unload(_ roll: Roll) {
        guard let index = rolls.firstIndex(where: { $0.id == roll.id }) else { return }
        if roll.shotCount == 0 {
            rolls.remove(at: index)
            pendingRollRemovals.insert(roll.id)
        } else {
            rolls[index].state = .canDevelop
            rolls[index].armed = false
            rolls[index].rewindAt = Date()
        }
        currentRollId = nil
        persistNow()
        if lastPersistenceFailed {
            if roll.shotCount == 0 { pendingRollRemovals.remove(roll.id); rolls.insert(roll, at: index) }
            else { rolls[index] = roll }
            currentRollId = roll.id
            return
        }
        if roll.shotCount == 0 {
            retryRollCleanup()
        } else {
            UsageAnalytics.shared.record(roll.isTutorial ? .trial_rewind : .roll_rewind)
        }
    }

    func submitDevelop(_ id: UUID) async {
        guard let idx = rolls.firstIndex(where: { $0.id == id }) else { return }
        guard rolls[idx].state == .canDevelop, submittingRolls.insert(id).inserted else { return }
        defer { submittingRolls.remove(id) }
        let filmID = rolls[idx].filmId
        let tutorial = rolls[idx].isTutorial
        let wait = AppConst.waitDuration(
            capacity: rolls[idx].capacity,
            seed: rolls[idx].rollSeed,
            tutorial: tutorial
        )
        let ready = Date().addingTimeInterval(wait)
        guard await commitLibraryEdit(.submit(id, ready)) else { return }
        UsageAnalytics.shared.record(tutorial ? .trial_submit : .roll_submit)
        enqueueDevelop(id)
        // Sending a roll starts the real background queue. The complete
        // presentation, including the tank, belongs to pickup.
        if tutorial { return }
        let film = FilmCatalog.recipe(id: filmID)
        // The updated lab card already shows the countdown and pickup time.
        // A queued toast here can overlap the immediately following ticket order.
        UIAccessibility.post(notification: .announcement,
                             argument: L("已送进暗房 · 约 \(Int(ceil(wait / 60))) 分钟"))
        DevelopNotify.schedule(rollId: id, filmName: film.name, at: ready)
        refreshLiveActivities()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, self.rolls.contains(where: {
                $0.id == id && $0.state == .waiting && $0.developReadyAt == ready
            }) else { return }
            self.refreshLiveActivities()
        }
    }

    func collectDevelop(_ id: UUID) {
        guard let idx = rolls.firstIndex(where: { $0.id == id && $0.state == .waiting }),
              rolls[idx].isWaitReady, !showDarkroom,
              darkboxRolls.contains(where: { $0.id == id }) else { return }
        rolls[idx].state = .developing
        persistNow()
        guard !lastPersistenceFailed else {
            rolls[idx].state = .waiting
            return
        }
        UsageAnalytics.shared.record(rolls[idx].isTutorial ? .trial_collect : .roll_collect)
        DevelopNotify.cancel(rollId: id)
        refreshLiveActivities()
        resumeRitual(id)
    }

    @discardableResult
    func addSkipTickets(_ count: Int, transaction: String? = nil) -> Bool {
        guard count != 0 else { return true }
        let previousReceipt = transaction.flatMap { ticketReceipts[$0] }
        let previousJournal = ticketJournal
        if let transaction {
            if previousReceipt == 0 || (count > 0 && previousReceipt != nil) { return true }
            ticketReceipts[transaction] = max(0, count)
        }
        ticketJournal.record(count, transaction: transaction)
        let previous = skipPurchased
        skipPurchased = max(0, previous + count)
        persistNow()
        guard !lastPersistenceFailed else {
            skipPurchased = previous
            if let transaction { ticketReceipts[transaction] = previousReceipt }
            ticketJournal = previousJournal
            return false
        }
        pushSkipCloud()
        return true
    }

    enum ExpressResult { case applied, expired, unavailable, saveFailed }

    func applySkipTicket(_ id: UUID) -> ExpressResult {
        guard let idx = rolls.firstIndex(where: { $0.id == id }),
              rolls[idx].state == .waiting, !rolls[idx].isTutorial,
              developRuns[id]?.error == nil, let deadline = rolls[idx].developReadyAt else { return .unavailable }
        let now = Date()
        let remaining = deadline.timeIntervalSince(now)
        guard remaining > 0 else { return .expired }
        guard remaining <= Double(Int32.max), skipTickets > 0, rolls[idx].expressSeconds == nil else {
            return .unavailable
        }
        let previous = (skipGranted, skipPurchased)
        let previousJournal = ticketJournal
        ticketJournal.spend(roll: id, free: skipGranted > 0, month: loadMonthStamp)
        if skipGranted > 0 { skipGranted -= 1 } else { skipPurchased -= 1 }
        rolls[idx].expressSeconds = Int(ceil(remaining))
        rolls[idx].developReadyAt = now
        persistNow()
        if lastPersistenceFailed {
            rolls[idx].developReadyAt = deadline
            rolls[idx].expressSeconds = nil
            (skipGranted, skipPurchased) = previous
            ticketJournal = previousJournal
            return .saveFailed
        }
        pushSkipCloud()
        DevelopNotify.cancel(rollId: id)
        Task { await DevelopLive.sync(rolls: rolls) }
        UsageAnalytics.shared.record(.express_used)
        return .applied
    }

    func resumeRitual(_ id: UUID) {
        guard darkboxRolls.contains(where: { $0.id == id && $0.state == .developing }) else { return }
        ritualRollId = id
        showDarkbox = false
        showDarkroom = true
        requestDevelop(id)
    }

    func openDarkboxFromNotify() {
        guard libraryReady else { pendingDarkboxOpen = true; return }
        guard !isOnboarding, !showDarkroom, !showPaywall, !isCapturing, !exportBusy else { return }
        UsageAnalytics.shared.record(.notify_open)
        showAlbum = false
        showSettings = false
        showDarkbox = true
    }

    func refreshLiveActivities() {
        Task { await DevelopLive.sync(rolls: rolls) }
    }

    func finishRitual() {
        guard let id = ritualRollId, let i = rolls.firstIndex(where: { $0.id == id }) else { return }
        let finished = rolls[i]
        guard finished.state == .developing, !finished.frames.isEmpty,
              finished.frames.allSatisfy({ $0.developed && $0.posFileName != nil }),
              developRuns[id]?.phase == .completed else { return }
        let tutorial = finished.isTutorial
        rolls[i].state = .ready
        rolls[i].developedAt = Date()
        persistNow()
        guard !lastPersistenceFailed else {
            rolls[i] = finished
            stopDevelop(id, issue: persistenceIssue)
            return
        }
        UsageAnalytics.shared.record(tutorial ? .trial_ready : .roll_ready)
        developRuns[id] = nil
        Task { await DevelopLive.sync(rolls: rolls) }
        showDarkroom = false
        ritualRollId = nil
        showDarkbox = false
        pendingPickupID = tutorial ? nil : id
        if !tutorial && UserDefaults.standard.bool(forKey: BackupService.offerKey) {
            backupOfferID = id
        }
        albumFocusID = id
        lastAlbumPages[id] = 0
        showAlbum = true
        Task { await warmupCover(of: finished, priority: .userInitiated) }
        if autoExportPrints, !tutorial {
            Task {
                let outcome = await exportPrints(rollId: id)
                switch outcome {
                case .saved, .noPrints:
                    break
                case .noPermission, .failed:
                    feedback.post(PhotoExport.toast(outcome), .failure)
                }
            }
        }
    }

    func renameAlbumRoll(_ id: UUID, to value: String) -> Bool {
        guard let index = rolls.firstIndex(where: { $0.id == id && $0.state == .ready }) else { return false }
        let old = rolls[index].albumName
        rolls[index].albumName = Roll.normalizedName(value)
        persist(reportFailure: false) // The name editor shows the error inline.
        if lastPersistenceFailed { rolls[index].albumName = old }
        return !lastPersistenceFailed
    }

    private var backupPreferences: LibraryBackup.Preferences {
        .init(sound: soundOn, haptic: hapticOn, soft: softHaptics, ambient: ambientSound,
              strict: strictMode, grid: showsGrid, macro: autoMacro, border: true,
              autoExport: autoExportPrints)
    }

    func backupSnapshot() throws -> LibraryBackup.Snapshot {
        guard !persistenceReadFailed, !isCapturing, !committingShot else { throw LibraryBackup.Failure.changed }
        settleEdit()
        let library = rolls.filter { !$0.isTutorial }
        guard !library.isEmpty else { throw LibraryBackup.Failure.empty }
        return .init(rolls: library, root: supportDir().appendingPathComponent("rolls"), preferences: backupPreferences)
    }

    func recoveryPlan(_ stage: LibraryBackup.Staged) -> LibraryBackup.Plan {
        LibraryBackup.Plan(incoming: stage.rolls, local: rolls, pending: pendingRollRemovals)
    }

    private func adoptPreferences(_ prefs: LibraryBackup.Preferences) {
        soundOn = prefs.sound
        hapticOn = prefs.haptic
        softHaptics = prefs.soft
        ambientSound = prefs.ambient
        strictMode = prefs.strict
        showsGrid = prefs.grid
        autoMacro = prefs.macro
        autoExportPrints = prefs.autoExport
    }

    // Move validated directories on the same volume, then publish one durable
    // index. The recovery journal distinguishes interrupted imports from user data.
    private var restoreJournal: URL { supportDir().appendingPathComponent("importing.json") }

    private func recoverInterruptedRestore() {
        let fm = FileManager.default
        guard !persistenceReadFailed, let data = try? Data(contentsOf: restoreJournal) else { return }
        do {
            let decoder = JSONDecoder()
            let journal: LibraryBackup.Journal
            if let ids = try? decoder.decode([UUID].self, from: data) {
                journal = LibraryBackup.Journal(folders: ids)
            } else {
                journal = try decoder.decode(LibraryBackup.Journal.self, from: data)
            }
            try journal.cleanup(in: supportDir().appendingPathComponent("rolls"), keeping: rolls)
            try fm.removeItem(at: restoreJournal)
        } catch { return } // Keep the journal for the next successful startup.
    }

    func commitRecovery(_ stage: LibraryBackup.Staged, expected: [UUID], preferences: Bool) throws {
        guard !persistenceReadFailed, !isCapturing, !committingShot, !exportBusy, !isOnboarding,
              !BackupService.shared.busy else { throw LibraryBackup.Failure.changed }
        settleEdit()
        let plan = recoveryPlan(stage)
        let fm = FileManager.default
        guard !plan.accepted.isEmpty, plan.accepted.map(\.id) == expected,
              !fm.fileExists(atPath: restoreJournal.path),
              !plan.updates.contains(where: { activeDevelopID == $0 })
        else { throw LibraryBackup.Failure.changed }
        let oldPrefs = backupPreferences
        let oldCamera = currentRollId
        let original = rolls
        var merged = rolls
        var journal = LibraryBackup.Journal()
        for roll in plan.accepted {
            if let i = merged.firstIndex(where: { $0.id == roll.id }) {
                guard plan.updates.contains(roll.id) else { throw LibraryBackup.Failure.changed }
                merged[i] = journal.merge(roll, into: merged[i])
            } else {
                guard !fm.fileExists(atPath: rollDir(roll.id).path) else { throw LibraryBackup.Failure.changed }
                journal.folders.append(roll.id)
                merged.append(roll)
            }
        }
        let library = supportDir().appendingPathComponent("rolls")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        try JSONEncoder().encode(journal).write(to: restoreJournal, options: [.atomic, .completeFileProtection])
        do {
            try journal.install(from: stage.root, to: library)
            rolls = merged
            if let oldCamera, plan.updates.contains(oldCamera) { currentRollId = nil }
            if let active = plan.accepted.first(where: LibraryBackup.Plan.inCamera) { currentRollId = active.id }
            if preferences { adoptPreferences(stage.index.preferences) }
            persist(reportFailure: false)
            guard !lastPersistenceFailed else { throw RollArchive.Failure.write }
        } catch {
            rolls = original
            currentRollId = oldCamera
            if preferences { adoptPreferences(oldPrefs) }
            recoverInterruptedRestore()
            throw error
        }
        try? fm.removeItem(at: restoreJournal)
        for id in plan.updates {
            DevelopNotify.cancel(rollId: id)
            developQueue.removeAll { $0 == id }
            developRuns[id] = nil
        }
        if preferences {
            applyFeel(restoring: true)
            camera.setAutoMacro(autoMacro)
        }
        for roll in plan.accepted where roll.state == .waiting {
            enqueueDevelop(roll.id)
            if let date = roll.developReadyAt, date > Date() {
                DevelopNotify.schedule(rollId: roll.id, filmName: FilmCatalog.recipe(id: roll.filmId).name, at: date)
            }
        }
        refreshLiveActivities()
    }

    func archiveRoll(_ id: UUID, password: String, to url: URL) async throws {
        guard !exportBusy, let roll = albumRolls.first(where: { $0.id == id && !$0.isTutorial })
        else { throw RollArchive.Failure.invalid }
        exportBusy = true
        defer { exportBusy = false }
        let folder = rollDir(id)
        try await Task.detached(priority: .userInitiated) {
            try RollArchive.write(roll, folder: folder, password: password, to: url)
        }.value
    }

    func restoreArchive(_ url: URL, password: String) async throws {
        guard !exportBusy, !persistenceReadFailed else { throw RollArchive.Failure.write }
        exportBusy = true
        defer { exportBusy = false }
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        let roll = try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var error: NSError?
            var result: Result<Roll, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { local in
                result = Result { try RollArchive.unpack(local, password: password, into: stage) }
            }
            if let error { throw error }
            guard let result else { throw RollArchive.Failure.invalid }
            return try result.get()
        }.value
        let destination = rollDir(roll.id)
        guard !rolls.contains(where: { $0.id == roll.id }),
              !pendingRollRemovals.contains(roll.id), !fm.fileExists(atPath: destination.path)
        else { throw RollArchive.Failure.duplicate }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: stage, to: destination)
        rolls.append(roll)
        persist(reportFailure: false)
        if lastPersistenceFailed {
            rolls.removeAll { $0.id == roll.id }
            try? fm.removeItem(at: destination)
            throw RollArchive.Failure.write
        }
    }

    // Only authorize the exact snapshot that was checked. New exports trigger a fresh check.
    func applyDeletionAudit(_ audit: ExportAudit, to snapshot: Roll) -> Roll? {
        guard let index = rolls.firstIndex(where: { $0.id == snapshot.id }), rolls[index] == snapshot else { return nil }
        var reviewed = snapshot
        if audit.apply(to: &reviewed) {
            rolls[index] = reviewed
            persistSoon()
        }
        return reviewed
    }

    func deleteAlbumRoll(_ id: UUID) {
        guard !exportBusy, id != guideRollID,
              let index = rolls.firstIndex(where: { $0.id == id && $0.state == .ready }) else { return }
        let removed = rolls.remove(at: index)
        pendingRollRemovals.insert(id)
        persistNow()
        guard !lastPersistenceFailed else {
            pendingRollRemovals.remove(id)
            rolls.insert(removed, at: index)
            return
        }
        lastAlbumPages[id] = nil
        PickupPreferences.clear(id)
        retryRollCleanup()
    }

    func toggleFavorites(rollID: UUID, frames: [Frame]) {
        guard !frames.isEmpty, let i = rolls.firstIndex(where: { $0.id == rollID && $0.state == .ready }) else { return }
        let ids = Set(frames.map(\.id))
        var roll = rolls[i]
        let slots = roll.frames.indices.filter { ids.contains(roll.frames[$0].id) }
        guard slots.count == ids.count else { return }
        let clear = slots.allSatisfy { roll.frames[$0].favorite == true }
        for slot in slots { roll.frames[slot].favorite = clear ? nil : true }
        rolls[i] = roll
        persistSoon()
    }

    func markExported(rollId: UUID, frameIds: [UUID], assetId: String? = nil, asPair: Bool = false) {
        guard let ri = rolls.firstIndex(where: { $0.id == rollId }) else { return }
        UsageAnalytics.shared.record(rolls[ri].isTutorial ? .trial_export : .roll_export)
        UsageAnalytics.shared.record(asPair ? .export_pair : .export_single)
        for id in frameIds {
            guard let fi = rolls[ri].frames.firstIndex(where: { $0.id == id }) else { continue }
            if asPair {
                if let assetId, !assetId.isEmpty,
                   !rolls[ri].frames[fi].exportedPairAssetIds.contains(assetId) {
                    rolls[ri].frames[fi].exportedPairAssetIds.append(assetId)
                }
            } else {
                rolls[ri].frames[fi].exported = true
                if let assetId, !assetId.isEmpty,
                   !rolls[ri].frames[fi].exportedAssetIds.contains(assetId) {
                    rolls[ri].frames[fi].exportedAssetIds.append(assetId)
                }
            }
        }
        persistSoon()
    }

    // Pair before checking availability. A missing positive must never shift
    // its neighbour onto a different spread. nil means nothing printable.
    private func printSaved(_ frames: ArraySlice<Frame>) -> Bool? {
        let ready = frames.lazy.filter { $0.developed && $0.posFileName != nil }
        guard let first = ready.first else { return nil }
        let others = ready.dropFirst()
        if others.isEmpty { return first.exported }
        return first.exportedPairAssetIds.contains { id in
            others.allSatisfy { $0.exportedPairAssetIds.contains(id) }
        }
    }

    func isPairDumped(_ frames: [Frame]) -> Bool {
        printSaved(frames[...]) == true
    }

    private func printPairs(_ roll: Roll) -> some Sequence<ArraySlice<Frame>> {
        let frames = roll.frames
        return stride(from: 0, to: frames.count, by: 2).lazy.map { i in
            frames[i..<min(i + 2, frames.count)]
        }
    }

    func unexportedDumpGroups(in roll: Roll) -> [[Frame]] {
        printPairs(roll).compactMap { printSaved($0) == false ? Array($0) : nil }
    }

    func printCounts(in roll: Roll) -> (pending: Int, total: Int) {
        var pending = 0, total = 0
        for pair in printPairs(roll) {
            guard let saved = printSaved(pair) else { continue }
            total += 1
            if !saved { pending += 1 }
        }
        return (pending, total)
    }

    func reconcileExportedPrints() async {
        // A limited library cannot distinguish a deleted asset from a hidden one.
        guard !Task.isCancelled,
              PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        let scan: Task<ExportAudit, Never>
        if let active = exportAudit {
            scan = active
        } else {
            scan = Task.detached(priority: .utility) { [rolls] in
                PerformanceTrace.measure("ExportAudit") {
                    ExportAudit.scan(rolls, fetch: PhotoExport.liveAssetIds)
                }
            }
            exportAudit = scan
        }
        let result = await scan.value
        // Shared work belongs to the model. Exactly one waiter applies it.
        guard exportAudit == scan else { return }
        exportAudit = nil
        guard !scan.isCancelled, !result.missing.isEmpty,
              PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        var changed = false
        for ri in rolls.indices where result.affected.contains(rolls[ri].id) {
            var roll = rolls[ri]
            if result.apply(to: &roll) {
                rolls[ri] = roll
                changed = true
            }
        }
        if changed { persistSoon() }
    }

    func liveFrame(rollId: UUID, frameId: UUID) -> Frame? {
        guard let roll = rolls.first(where: { $0.id == rollId }) else { return nil }
        return roll.frames.first(where: { $0.id == frameId })
    }

    func markBlackHint() {
        hasSeenBlackHint = true
        persistSoon()
    }

    func markDarkboxHint() {
        guard !hasSeenDarkboxHint else { return }
        hasSeenDarkboxHint = true
        persistSoon()
    }

    func markAlbumHint() {
        guard !hasSeenAlbumHint else { return }
        hasSeenAlbumHint = true
        persistSoon()
    }

    func markEVHint() {
        guard !hasSeenEVHint else { return }
        hasSeenEVHint = true
        persistSoon()
    }

    func markFlashHint() {
        guard !hasSeenFlashHint else { return }
        hasSeenFlashHint = true
        persistSoon()
    }

    func markManualHint() {
        guard !hasSeenManualHint else { return }
        hasSeenManualHint = true
        persistSoon()
    }

    func markRewindHint() {
        guard !hasSeenRewindHint else { return }
        hasSeenRewindHint = true
        persistSoon()
    }

    func markExportHint() {
        guard !hasSeenExportHint else { return }
        hasSeenExportHint = true
        persistSoon()
    }

    func markKeepHint() {
        guard !hasSeenKeepHint else { return }
        hasSeenKeepHint = true
        persistSoon()
    }

    func setAutoExportPrints(_ on: Bool) {
        autoExportPrints = on
        persistSoon()
    }

    func hasUnexportedPrints(_ roll: Roll) -> Bool {
        printPairs(roll).contains { printSaved($0) == false }
    }

    // Keep only scalar totals, never a second copy of the library. Read
    // rolls even on a cache hit so Observation still tracks the settings row.
    private var printTotals: (excluded: UUID?, rolls: Int, prints: Int) {
        let library = rolls
        let excluded = isOnboarding ? nil : guideRollID
        if let cachedPrintTotals, cachedPrintTotals.excluded == excluded { return cachedPrintTotals }
        var pendingRolls = 0, prints = 0
        for roll in library where roll.state == .ready && roll.id != excluded {
            let count = printCounts(in: roll).pending
            if count > 0 { pendingRolls += 1 }
            prints += count
        }
        let totals = (excluded, pendingRolls, prints)
        cachedPrintTotals = totals
        return totals
    }

    var unexportedRollCount: Int { printTotals.rolls }
    var unexportedFrameCount: Int { printTotals.prints }

    func libraryStorage(clearPreviews: Bool = false, formalOnly: Bool = false) async -> LibraryStorage {
        let root = supportDir()
        let library = formalOnly ? rolls.filter { !$0.isTutorial } : rolls
        return await Task.detached(priority: .utility) {
            LibraryStorage.measure(root: root, rolls: library, clear: clearPreviews)
        }.value
    }

    func rollStorage(_ id: UUID) async -> Int64 {
        let dir = rollDir(id)
        return await Task.detached(priority: .utility) {
            LibraryStorage.measure(root: dir, rolls: [], clear: false).total
        }.value
    }

    func exportPrints(rollId: UUID, border: Bool = true) async -> PhotoExport.Outcome {
        guard await beginExport() else { return .failed }
        defer { exportBusy = false }
        guard let roll = rolls.first(where: { $0.id == rollId }) else { return .noPrints }
        if roll.state == .developing, let run = developRuns[rollId], run.error != nil {
            // Keep half-frame positions; never pair unrelated frames around a gap.
            let groups = unexportedDumpGroups(in: roll).map { pair in
                pair.filter { run.verified.contains($0.id) }
            }
            return await flushDumpGroups(rollId: roll.id, groups: groups, border: border)
        }
        guard roll.state == .ready || developRuns[rollId]?.phase == .completed else { return .failed }
        return await flushDumpGroups(rollId: roll.id, groups: unexportedDumpGroups(in: roll), border: border)
    }

    func exportAllUnexportedPrints(border: Bool = true) async -> PhotoExport.Outcome {
        guard let batch = ExportBatch(model: self) else { return .noPrints }
        return await exportReviewedPrints(batch.items, border: border)
    }

    // Only the local index can be retried after Photos commits. A missing Photos
    // identifier cannot be fixed by rewriting that index or replaying the batch.
    enum PrintIssue { case checkpoint, missingIdentifier }

    func retryPrintCheckpoint() async -> Bool {
        guard await beginExport() else { return false }
        defer { exportBusy = false }
        return await saveProgress() == nil
    }

    func exportReviewedPrints(_ items: [PrintSelection], border: Bool, singles: Bool = false, split: Bool = false, options: PrintOptions = .init(), issue: ((PrintIssue) -> Void)? = nil, didSave: ((Int) -> Void)? = nil) async -> PhotoExport.Outcome {
        guard await beginExport() else { return .failed }
        defer { exportBusy = false }
        var saved = 0
        let byRoll = Dictionary(grouping: items, by: { $0.roll.id })
        for roll in albumRolls {
            guard !Task.isCancelled else { return .failed }
            guard let reviewed = byRoll[roll.id] else { continue }
            let wanted = Set(reviewed.map { $0.frames.map(\.id) })
            let groups = singles || split
                ? roll.frames.filter { frame in
                    let eligible = singles ? frame.pendingFavorite : frame.pendingSinglePrint
                    return eligible && wanted.contains([frame.id])
                }.map { [$0] }
                : unexportedDumpGroups(in: roll).filter { wanted.contains($0.map(\.id)) }
            guard !groups.isEmpty else { continue }
            let outcome = await flushDumpGroups(rollId: roll.id, groups: groups, border: border, options: options, issue: issue, didSave: didSave)
            switch outcome {
            case .saved(let count, _):
                saved += count
            case .noPrints:
                continue
            case .noPermission, .failed:
                return outcome
            }
        }
        if saved > 0 { return .saved(saved, []) }
        return .noPrints
    }

    func exportJPEGPayload(_ data: Data, rollId: UUID, frameIds: [UUID], asPair: Bool = false, copy: Bool = false,
                           issue: ((PrintIssue) -> Void)? = nil) async -> PhotoExport.Outcome {
        guard await beginExport() else { return .failed }
        defer { exportBusy = false }
        let live = frameIds.compactMap { liveFrame(rollId: rollId, frameId: $0) }
        guard live.count == frameIds.count else { return .failed }
        let fresh: [UUID]
        if copy {
            fresh = live.map(\.id)
        } else if asPair {
            guard !isPairDumped(live) else { return .noPrints }
            fresh = live.map(\.id)
        } else {
            fresh = live.filter { !$0.exported }.map(\.id)
        }
        guard !fresh.isEmpty else { return .noPrints }
        let outcome = await PhotoExport.saveJPEGs([data])
        if case .saved(_, let assetIds) = outcome {
            markExported(rollId: rollId, frameIds: fresh, assetId: assetIds.first, asPair: asPair)
            persistNow()
            if assetIds.first?.isEmpty != false {
                issue?(.missingIdentifier)
            } else if lastPersistenceFailed {
                issue?(.checkpoint)
            }
        }
        return outcome
    }

    func applyFeel(restoring: Bool = false) {
        Soundboard.shared.enabled = soundOn
        Soundboard.shared.ambientEnabled = ambientSound
        Haptics.shared.enabled = hapticOn
        Haptics.shared.soft = softHaptics
        if !restoring {
            Haptics.shared.resume()
            persistSoon()
        }
    }

    func toggleFlash() {
        flashOn.toggle()
        camera.setFlash(flashOn)
        persistSoon()
    }

    func setStrictMode(_ on: Bool) {
        if strictMode && !on { UsageAnalytics.shared.record(.strict_off) }
        strictMode = on
        persistSoon()
    }

    func setLanguage(_ next: AppLanguage) {
        guard next != language else { return }
        language = next
        refreshLiveActivities()
        Task { await DevelopNotify.relocalizePending(rolls: { rolls }) }
    }

    func setProRAW(_ on: Bool) {
        guard camera.proRAWSupported, proRAW != on else { return }
        proRAW = on
        camera.setProRAW(on)
        persist(synchronous: false)
    }

    func setAutoMacro(_ on: Bool) {
        autoMacro = on
        camera.setAutoMacro(on)
        persistSoon()
    }

    private var manualSnapshot: ManualSettings? {
        manualMode ? ManualSettings(iso: isoAuto ? nil : isoValue,
                                    shutterDenominator: shutterAuto ? nil : shutter.denominator,
                                    lens: focusAuto ? nil : focusLens, aperture: aperture, ev: ev) : nil
    }

    var canStartGuide: Bool {
        !isCapturing && !exportBusy && !isOnboarding && !persistenceReadFailed && !showDarkroom
    }

    func answerReturningGuide(start: Bool) -> Bool {
        guard returningGuidePending else { return true }
        if start {
            startOrResumeGuide(skipIntroduction: true)
            guard isOnboarding else { return false }
            if guideRoll == nil { UsageAnalytics.shared.record(.guide_start) }
            replayFeatureHints()
        }
        returningGuidePending = false
        UserDefaults.standard.set(true, forKey: Self.returningGuideKey)
        return true
    }

    private func replayFeatureHints() {
        let defaults = UserDefaults.standard
        // Keep the user's hint preference and handbook reading history.
        for key in ["halfcam.album.introSeen", "halfcam.album.rollToolsSeen", "halfcam.album.browseSeen",
                    "halfcam.markII.seen.plate", "halfcam.markII.seen.mx", "halfcam.markII.seen.reference",
                    "halfcam.guide.flash", "halfcam.guide.manual", "halfcam.guide.clip",
                    "halfcam.guide.contact", "halfcam.guide.stereo", "halfcam.pickup.hasOpened",
                    "halfcam.guide.outline.flash", "halfcam.guide.outline.manual",
                    "halfcam.guide.outline.clip", "halfcam.guide.outline.stereo"] {
            defaults.removeObject(forKey: key)
        }
        hasSeenHint = false
        hasSeenBlackHint = false
        hasSeenDarkboxHint = false
        hasSeenAlbumHint = false
        hasSeenEVHint = false
        hasSeenFlashHint = false
        hasSeenManualHint = false
        hasSeenRewindHint = false
        hasSeenExportHint = false
        hasSeenKeepHint = false
        persistSoon()
    }

    func startOrResumeGuide(skipIntroduction: Bool = false) {
        guard canStartGuide else { return }
        let previous = guideSnapshot
        parkedCamera = cameraSnapshot
        guideIntroduction = !skipIntroduction && guideRoll == nil
        hasCompletedOnboarding = false
        tutorialMaskDismissed = false
        showSettings = false
        showAlbum = false
        showDarkbox = false
        albumFocusID = nil
        currentRollId = nil
        manualMode = false
        shutterAuto = true
        isoAuto = true
        focusAuto = true
        aperture = nil
        ev = 0
        flashOn = false
        camera.setFlash(false)
        if let wide = camera.lensStops.first(where: { $0.zoomLabel == "1×" }) { camera.setZoom(wide.factor) }
        applyExposureMode()
        if let roll = guideRoll {
            switch roll.state {
            case .shooting, .needsRewind: currentRollId = roll.id
            case .canDevelop: break
            case .waiting: showDarkbox = true
            case .developing: resumeRitual(roll.id)
            case .ready:
                albumFocusID = roll.id
                showAlbum = true
            }
        }
        persistNow()
        if lastPersistenceFailed { restoreGuide(previous) }
        else if guideRoll != nil { UsageAnalytics.shared.record(.guide_resume) }
    }

    private var cameraSnapshot: ParkedCamera {
        ParkedCamera(rollID: currentRollId, manual: manualSnapshot,
                     ev: ev, flash: flashOn, zoom: Double(camera.currentZoom))
    }

    private struct GuideSnapshot {
        let camera: ParkedCamera
        let parked: ParkedCamera?
        let id, focus, ritual: UUID?
        let completed, dismissed, intro, album, settings, lab, developing: Bool
    }

    private var guideSnapshot: GuideSnapshot {
        GuideSnapshot(camera: cameraSnapshot, parked: parkedCamera, id: guideRollID,
                      focus: albumFocusID, ritual: ritualRollId, completed: hasCompletedOnboarding,
                      dismissed: tutorialMaskDismissed, intro: guideIntroduction, album: showAlbum,
                      settings: showSettings, lab: showDarkbox, developing: showDarkroom)
    }

    private func restoreGuide(_ old: GuideSnapshot) {
        parkedCamera = old.parked
        guideRollID = old.id
        albumFocusID = old.focus
        ritualRollId = old.ritual
        hasCompletedOnboarding = old.completed
        tutorialMaskDismissed = old.dismissed
        guideIntroduction = old.intro
        showAlbum = old.album
        showSettings = old.settings
        showDarkbox = old.lab
        showDarkroom = old.developing
        restoreCamera(old.camera)
    }

    func pauseGuide() { leaveGuide(finished: false) }

    func skipGuide() {
        // Unfinished shots remain recoverable from Settings. A revealed print stays in the album.
        let inProgress = tutorialInProgress
        leaveGuide(finished: true, retainRoll: tutorialDumpRollId == nil)
        if inProgress && !isOnboarding { UsageAnalytics.shared.record(.guide_exit) }
    }

    func completeOnboarding(loadNext: Bool = false) {
        guard tutorialDumpRollId != nil else { return }
        let load = loadNext && firstFormalRoll
        leaveGuide(finished: true)
        if load && !isOnboarding && currentRollId == nil { pendingLoadRoll = true }
    }

    private func leaveGuide(finished: Bool, retainRoll: Bool = false) {
        guard isOnboarding, !isCapturing, !exportBusy, !persistenceReadFailed else { return }
        let previous = guideSnapshot
        guideIntroduction = false
        guideMenu = false
        if showDarkroom { pauseRitual() }
        showSettings = false
        showAlbum = false
        showDarkbox = false
        albumFocusID = nil
        hasCompletedOnboarding = finished
        tutorialMaskDismissed = !finished
        if finished && !retainRoll { guideRollID = nil }
        restoreCamera(parkedCamera)
        parkedCamera = nil
        persistNow()
        if lastPersistenceFailed { restoreGuide(previous) }
        else if !finished { UsageAnalytics.shared.record(.guide_pause) }
    }

    private func restoreCamera(_ saved: ParkedCamera?) {
        currentRollId = saved?.rollID
        if let saved {
            manualMode = saved.manual != nil
            isoAuto = saved.manual?.iso == nil
            isoValue = saved.manual?.iso ?? currentRoll?.iso ?? 400
            let speed = ShutterSpeed.allCases.first { $0.denominator == saved.manual?.shutterDenominator }
            shutterAuto = speed == nil
            shutter = speed ?? .s125
            focusAuto = saved.manual?.lens == nil
            focusLens = saved.manual?.lens ?? 1
            aperture = saved.manual?.aperture
            ev = saved.ev
            flashOn = saved.flash
            camera.setFlash(flashOn)
            camera.setZoom(CGFloat(saved.zoom))
            applyExposureMode(restoring: true)
        }
    }

    func resetOnboardingForTest() {
        guard AppLab.enabled, !isCapturing, !pipelineRunning else { return }
        startOrResumeGuide()
    }

    private(set) var pendingRollRemovals = Set<UUID>()

    func retryRollCleanup() {
        let ids = pendingRollRemovals.subtracting(rolls.map(\.id))
        guard !ids.isEmpty, !persistenceReadFailed else { return }
        do {
            try indexWriter.checkpointDeletion(ids, backup: supportDir().appendingPathComponent("store.backup.json"))
        } catch { return }
        for id in ids {
            ImageStore.shared.purge(prefix: id.uuidString)
            do {
                try FileManager.default.removeItem(at: rollDir(id))
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // Interrupted after unlink, before clearing the persisted marker.
            } catch { continue }
            pendingRollRemovals.remove(id)
        }
        if pendingRollRemovals.count < ids.count { persistSoon() }
    }

    func originalURL(rollId: UUID, fileName: String) -> URL {
        rollDir(rollId).appendingPathComponent(fileName)
    }

    func frameData(rollId: UUID, fileName: String) -> Data? {
        let url = originalURL(rollId: rollId, fileName: fileName)
        guard let sealed = try? Data(contentsOf: url) else { return nil }
        return FrameCrypto.open(sealed)
    }

    func originalImage(rollId: UUID, fileName: String) -> UIImage? {
        guard let data = frameData(rollId: rollId, fileName: fileName) else { return nil }
        return UIImage(data: data)
    }

    func positiveURL(rollId: UUID, fileName: String) -> URL {
        rollDir(rollId).appendingPathComponent(fileName)
    }

    func stillKey(roll: Roll, frame: Frame) -> String? {
        let name = frame.thumbFileName ?? frame.posFileName
        guard let name else { return nil }
        return "\(roll.id.uuidString)/\(name)"
    }

    func stillURL(roll: Roll, frame: Frame) -> URL? {
        let name = frame.thumbFileName ?? frame.posFileName
        guard let name else { return nil }
        return positiveURL(rollId: roll.id, fileName: name)
    }

    // A cleared thumbnail may still be named in the library or its backup.
    private func previewFallback(_ roll: Roll, _ frame: Frame) -> URL? {
        guard frame.thumbFileName != nil, let name = frame.posFileName else { return nil }
        return positiveURL(rollId: roll.id, fileName: name)
    }

    func cachedPreview(roll: Roll, frame: Frame) -> UIImage? {
        guard let key = stillKey(roll: roll, frame: frame) else { return nil }
        return ImageStore.shared.preview(key)
    }

    func cachedDisplay(roll: Roll, frame: Frame) -> UIImage? {
        guard let key = stillKey(roll: roll, frame: frame) else { return nil }
        return ImageStore.shared.display(key)
    }

    func cachedNegative(roll: Roll, frame: Frame) -> UIImage? {
        guard let key = stillKey(roll: roll, frame: frame) else { return nil }
        return ImageStore.shared.negative(key)
    }

    func loadPreview(roll: Roll, frame: Frame, priority: TaskPriority = .userInitiated) async -> UIImage? {
        guard let key = stillKey(roll: roll, frame: frame), let url = stillURL(roll: roll, frame: frame) else { return nil }
        return await ImageStore.shared.loadPreview(key: key, url: url, priority: priority, fallback: previewFallback(roll, frame))
    }

    private var canWarmCovers: Bool {
        !pipelineRunning && !exportBusy && !isCapturing &&
        !(memoryCooldown.map { $0 > .now } ?? false) &&
        ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue &&
        !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    func cancelLibraryMaintenance() {
        exportAudit?.cancel()
        exportAudit = nil
        coverWarmup?.cancel()
        coverWarmup = nil
        coverWarmupPriority = nil
    }

    func warmupAlbumCovers(priority: TaskPriority = .utility) async {
        if let flying = coverWarmup, let flyingPriority = coverWarmupPriority, flyingPriority >= priority {
            await flying.value
            return
        }
        coverWarmup?.cancel()
        let task = Task(priority: priority) { @MainActor [weak self] in
            guard let self else { return }
            let order = AlbumQuery.Order(rawValue: UserDefaults.standard.string(forKey: "halfcam.albumOrder") ?? "") ?? .developed
            let sorted = AlbumQuery().apply(self.albumRolls.filter { !$0.frames.isEmpty }, order: order,
                                            alreadyNewestFirst: true, pending: { _ in false })
            let start = sorted.firstIndex { $0.id == self.albumAnchor } ?? 0
            // Spend the existing 16-image budget on visible strips first.
            var remaining = 16
            for roll in sorted.dropFirst(start).prefix(3) {
                let page = self.lastAlbumPages[roll.id] ?? 0
                let frames = self.albumStripFrames(roll, page: page).prefix(remaining)
                for frame in frames {
                    guard !Task.isCancelled, self.canWarmCovers, !self.showAlbum else { return }
                    _ = await self.loadPreview(roll: roll, frame: frame, priority: priority)
                    remaining -= 1
                }
            }
            if !Task.isCancelled && self.canWarmCovers { self.warmedCovers = true }
        }
        coverWarmup = task
        coverWarmupPriority = priority
        await task.value
        if coverWarmup == task {
            coverWarmup = nil
            coverWarmupPriority = nil
        }
    }

    func warmupCover(of roll: Roll, priority: TaskPriority = .utility) async {
        for frame in roll.frames.prefix(2) {
            if priority == .utility && !canWarmCovers { return }
            while isCapturing {
                do { try await Task.sleep(for: .milliseconds(400)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            _ = await loadPreview(roll: roll, frame: frame, priority: priority)
        }
    }

    // Seed the visible six cells in reading order. Lazy stacks may otherwise
    // submit lower rows first. Visible cells join these same ImageStore tasks.
    private func albumStripFrames(_ roll: Roll, page: Int) -> ArraySlice<Frame> {
        let start = min(max(0, page * 2 - 2), max(0, roll.frames.count - 6))
        return roll.frames.dropFirst(start).prefix(6)
    }

    func prepareAlbumStrip(_ roll: Roll, page: Int) async {
        for frame in albumStripFrames(roll, page: page) {
            guard !Task.isCancelled, showAlbum, !isCapturing,
                  !(memoryCooldown.map { $0 > .now } ?? false) else { return }
            _ = await loadPreview(roll: roll, frame: frame, priority: .userInitiated)
        }
    }

    func loadDisplay(roll: Roll, frame: Frame) async -> UIImage? {
        guard let key = stillKey(roll: roll, frame: frame), let url = stillURL(roll: roll, frame: frame) else { return nil }
        return await ImageStore.shared.loadDisplay(key: key, url: url, fallback: previewFallback(roll, frame))
    }

    func loadNegative(roll: Roll, frame: Frame) async -> UIImage? {
        guard let key = stillKey(roll: roll, frame: frame), let url = stillURL(roll: roll, frame: frame) else { return nil }
        return await ImageStore.shared.loadNegative(key: key, url: url, fallback: previewFallback(roll, frame))
    }

    func exportImage(roll: Roll, frame: Frame, maxSide: CGFloat = 1600) -> UIImage? {
        guard let name = frame.posFileName else { return nil }
        let url = positiveURL(rollId: roll.id, fileName: name)
        return ImageStore.decodeExport(url, maxSide: maxSide)
    }

    func exportJPEGURL(roll: Roll, frame: Frame) -> URL? {
        guard let name = frame.posFileName else { return nil }
        let url = positiveURL(rollId: roll.id, fileName: name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func setDevelopActive(_ active: Bool, unlocked: Bool) {
        let wasActive = hc_spk_generation() & 1 == 1
        hc_spk_set_active(active && unlocked ? 1 : 0)
        guard active && unlocked else {
            indexWriter.cancelPrewarm()
            for id in developQueue + [activeDevelopID].compactMap({ $0 }) {
                if developRuns[id]?.error == nil {
                    developRuns[id]?.phase = unlocked ? .background : .locked
                }
            }
            return
        }
        if waitingForFirstUnlock {
            waitingForFirstUnlock = false
            persistenceReadFailed = false
            openLibrary()
        }
        guard !wasActive else { return }
        for roll in rolls where roll.state == .waiting || roll.state == .developing {
            let run = developRuns[roll.id]
            guard run?.phase != .completed, run?.error?.resumeWhenActive != false else { continue }
            enqueueDevelop(roll.id)
        }
        wakeDevelop()
    }

    func developMemoryWarning() {
        cancelLibraryMaintenance()
        warmedCovers = false
        indexWriter.trim()
        memoryCooldown = .now.advanced(by: .seconds(2))
        ImageStore.shared.trimMemory()
        Task.detached(priority: .utility) { SpektraEngine.shared.releaseResources() }
    }

    func developProgress(for roll: Roll) -> Double {
        Double(developRuns[roll.id]?.verified.count ?? 0) / Double(max(1, roll.frames.count))
    }

    func wakeDevelop() {
        guard !preparingPreview || showDarkroom else { return }
        guard !pipelineRunning, !developQueue.isEmpty, hc_spk_generation() & 1 == 1 else { return }
        Task { await pumpDevelop() }
    }

    private func enqueueDevelop(_ id: UUID) {
        guard activeDevelopID != id else { return }
        developRuns[id, default: DevelopRun()].phase = .queued
        if ritualRollId == id && showDarkroom {
            developQueue.removeAll { $0 == id }
            developQueue.insert(id, at: 0)
        } else if !developQueue.contains(id) {
            developQueue.append(id)
        }
        wakeDevelop()
    }

    private func pumpDevelop() async {
        guard !pipelineRunning else { return }
        coverWarmup?.cancel()
        pipelineRunning = true
        defer {
            activeDevelopID = nil
            pipelineRunning = false
        }
        while !developQueue.isEmpty, !Task.isCancelled, hc_spk_generation() & 1 == 1 {
            if ProcessInfo.processInfo.thermalState == .critical {
                for id in developQueue { developRuns[id]?.phase = .cooling }
                return // thermalStateDidChangeNotification restarts the queue
            }
            let next = developQueue.removeFirst()
            activeDevelopID = next
            await runDevelop(next)
            activeDevelopID = nil
        }
    }

    // Requeue at a frame boundary, including when the app became active again
    // before the suspended worker returned. Only this pump owns the active ID.
    private func yieldDevelop(_ id: UUID, ticket: UInt64) -> Bool {
        let interrupted = hc_spk_generation() != ticket
        let cooling = ProcessInfo.processInfo.thermalState == .critical
        let preempt = ritualRollId != id && showDarkroom && developQueue.first == ritualRollId && !developQueue.isEmpty
        guard interrupted || cooling || preempt else { return false }
        if !interrupted { developRuns[id]?.phase = cooling ? .cooling : .queued }
        if ritualRollId == id { developQueue.insert(id, at: 0) }
        else { developQueue.append(id) }
        return true
    }

    private func stopDevelop(_ id: UUID, issue: DevelopError) {
        developRuns[id, default: DevelopRun()].phase = .stopped(issue)
        if issue.blocksQueue {
            // Don't run the same failing initialization 72 times per roll.
            for other in developQueue { developRuns[other]?.phase = .stopped(issue) }
            developQueue.removeAll()
        }
        if let roll = rolls.first(where: { $0.id == id }), issue == .index || issue == .inconsistentRoll || issue == .storage {
            DevelopDiagnostics.record(issue, film: FilmCatalog.recipe(id: roll.filmId).id, attempt: 0)
        }
    }

    private func runDevelop(_ id: UUID) async {
        guard let roll = rolls.first(where: { $0.id == id }),
              roll.state == .waiting || roll.state == .developing else { return }
        let ticket = hc_spk_generation()
        let files = DevelopFiles(directory: rollDir(id), ticket: ticket)
        let recipe = FilmCatalog.recipe(id: roll.filmId)
        guard !roll.frames.isEmpty, roll.frames.count == roll.shotCount,
              roll.frames.allSatisfy({ (1...74).contains($0.index) && $0.index <= roll.frameLimit && !$0.fileName.contains("/")
                  && !$0.fileName.hasSuffix("_pos.jpg") && !$0.fileName.hasSuffix("_thm.jpg") }),
              Set(roll.frames.map(\.index)).count == roll.frames.count,
              Set(roll.frames.map(\.id)).count == roll.frames.count else {
            stopDevelop(id, issue: .inconsistentRoll)
            return
        }
        developRuns[id]?.phase = .processing
        let completed = await Task.detached(priority: .userInitiated) {
            PerformanceTrace.measure("ValidateDeveloped") {
                var prints = [UUID: DevelopFiles.Print]()
                for frame in roll.frames {
                    guard hc_spk_generation() == ticket else { break }
                    prints[frame.id] = files.recover(frame)
                }
                return prints
            }
        }.value
        guard !yieldDevelop(id, ticket: ticket), let ri = rolls.firstIndex(where: { $0.id == id }) else { return }
        var reconciled = rolls[ri].frames
        for i in reconciled.indices {
            let print = completed[reconciled[i].id]
            reconciled[i].developed = print != nil
            reconciled[i].posFileName = print?.name
            reconciled[i].thumbFileName = print?.thumbnail
        }
        rolls[ri].frames = reconciled
        developRuns[id]?.verified = Set(completed.keys)
        if let error = await saveProgress() { stopDevelop(id, issue: error); return }
        guard !yieldDevelop(id, ticket: ticket) else { return }
        var firstError: DevelopError?
        for frame in roll.frames {
            if completed[frame.id] != nil { continue }
            // Back off only under sustained thermal pressure. Check interruption
            // again before starting another full-resolution render.
            if ProcessInfo.processInfo.thermalState == .serious {
                for _ in 0..<5 {
                    guard !yieldDevelop(id, ticket: ticket), !Task.isCancelled else { return }
                    if ProcessInfo.processInfo.thermalState != .serious { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            for attempt in 0...2 {
                if attempt > 0 {
                    if developRuns[id]?.phase != .waitingForMemory { developRuns[id]?.phase = .retrying }
                    try? await Task.sleep(for: .seconds(attempt == 1 ? 1 : 3))
                }
                while isCapturing || exportBusy || (memoryCooldown.map { $0 > .now } ?? false) {
                    guard !yieldDevelop(id, ticket: ticket) else { return }
                    if memoryCooldown.map({ $0 > .now }) == true { developRuns[id]?.phase = .waitingForMemory }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                guard !yieldDevelop(id, ticket: ticket) else { return }
                developRuns[id]?.phase = .processing
                do {
                    let print = try await Task.detached(priority: .userInitiated) {
                        try autoreleasepool { try files.develop(frame, roll: roll, recipe: recipe, attempt: attempt) }
                    }.value
                    guard !yieldDevelop(id, ticket: ticket) else { return }
                    markDeveloped(rollId: id, frameId: frame.id, positive: print.name, thumbnail: print.thumbnail)
                    developRuns[id]?.verified.insert(frame.id)
                    if let error = await saveProgress() { stopDevelop(id, issue: error); return }
                    guard !yieldDevelop(id, ticket: ticket) else { return }
                    break
                } catch {
                    guard !yieldDevelop(id, ticket: ticket) else { return }
                    let issue = error as? DevelopError ?? .render
                    switch issue {
                    case .read, .missing, .decrypt, .write, .invalid, .decode, .memory:
                        DevelopDiagnostics.record(issue, film: recipe.id, attempt: attempt)
                    default: break // Native failures were recorded before unwinding the thread.
                    }
                    if issue == .memory { developRuns[id]?.phase = .waitingForMemory }
                    if issue == .memory || (attempt == 1 && issue.retryable) {
                        ImageStore.shared.trimMemory()
                        await Task.detached { SpektraEngine.shared.releaseResources() }.value
                        guard !yieldDevelop(id, ticket: ticket) else { return }
                    }
                    if issue.retryable && attempt < 2 { continue }
                    if issue.blocksQueue { stopDevelop(id, issue: issue); return }
                    // A damaged negative must not deprive the user of later frames.
                    if firstError == nil { firstError = issue }
                    break
                }
            }
        }
        guard developRuns[id]?.verified.count == roll.frames.count else {
            stopDevelop(id, issue: firstError ?? .invalid)
            return
        }
        developRuns[id]?.phase = .completed
    }

    private func markDeveloped(rollId: UUID, frameId: UUID, positive: String, thumbnail: String?) {
        guard let ri = rolls.firstIndex(where: { $0.id == rollId }),
              let fi = rolls[ri].frames.firstIndex(where: { $0.id == frameId }) else { return }
        rolls[ri].frames[fi].posFileName = positive
        rolls[ri].frames[fi].thumbFileName = thumbnail
        rolls[ri].frames[fi].developed = true
    }

    func retryDevelop(_ id: UUID) {
        guard developRuns[id]?.error != nil,
              rolls.contains(where: { $0.id == id && ($0.state == .developing || $0.state == .waiting) }) else { return }
        requestDevelop(id)
    }

    private func requestDevelop(_ id: UUID) {
        let issue = developRuns[id]?.error
        enqueueDevelop(id)
        if let issue, issue.blocksQueue {
            for roll in rolls where developRuns[roll.id]?.error == issue { enqueueDevelop(roll.id) }
        }
    }

    func pauseRitual() {
        showDarkroom = false
        ritualRollId = nil
        showDarkbox = true
        persistNow()
    }

    private func upsert(_ roll: Roll) {
        if let i = rolls.firstIndex(where: { $0.id == roll.id }) {
            rolls[i] = roll
        } else {
            rolls.append(roll)
        }
    }

    private func rollDir(_ id: UUID) -> URL {
        supportDir().appendingPathComponent("rolls").appendingPathComponent(id.uuidString)
    }

    private func supportDir() -> URL {
        if let cachedSupportDirectory { return cachedSupportDirectory }
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HalfCam", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            cachedSupportDirectory = url
        } catch {
            // Do not cache a failed creation; the next access should retry.
        }
        return url
    }

    private struct DumpJob {
        var frameIds: [UUID]
        var data: Data
        var asPair: Bool
    }

    private func flushDumpGroups(rollId: UUID, groups: [[Frame]], border: Bool = true, options: PrintOptions = .init(), issue: ((PrintIssue) -> Void)? = nil, didSave: ((Int) -> Void)? = nil) async -> PhotoExport.Outcome {
        guard let roll = rolls.first(where: { $0.id == rollId }) else { return .noPrints }
        var jobs: [DumpJob] = []
        jobs.reserveCapacity(PhotoExport.batchSize)
        var batchBytes = 0
        var saved = 0
        var failed = false
        for pair in groups {
            guard !Task.isCancelled else { return .failed }
            let ready = pair.filter { $0.developed && $0.posFileName != nil }
            guard !ready.isEmpty else { continue }
            // composePrint validates every source on the bounded worker, including
            // missing files. Avoid a separate filesystem probe on the main actor.
            let urls = ready.compactMap { frame in
                frame.posFileName.map { positiveURL(rollId: rollId, fileName: $0) }
            }
            guard urls.count == ready.count else {
                failed = true
                continue
            }
            let asPair = ready.count >= 2
            let marks = FilmEdgeMarks(roll: roll, frames: ready)
            guard let data = await PhotoExport.composePrint(urls: urls, marks: marks, filmBorder: border,
                                                          paper: options.paper, note: options.message(ready)) else {
                failed = true
                continue
            }
            jobs.append(DumpJob(frameIds: ready.map(\.id), data: data, asPair: asPair))
            batchBytes += data.count
            if jobs.count == PhotoExport.batchSize || batchBytes >= PhotoExport.batchByteLimit {
                let outcome = await flushDumpJobs(rollId: rollId, jobs: jobs, issue: issue, didSave: didSave)
                jobs.removeAll(keepingCapacity: true)
                batchBytes = 0
                switch outcome {
                case .saved(let count, _): saved += count
                case .noPrints: break
                case .noPermission, .failed: return outcome
                }
            }
        }
        if !jobs.isEmpty {
            let outcome = await flushDumpJobs(rollId: rollId, jobs: jobs, issue: issue, didSave: didSave)
            switch outcome {
            case .saved(let count, _): saved += count
            case .noPrints: break
            case .noPermission, .failed: return outcome
            }
        }
        if failed { return .failed }
        return saved > 0 ? .saved(saved, []) : .noPrints
    }

    private func flushDumpJobs(rollId: UUID, jobs: [DumpJob], issue: ((PrintIssue) -> Void)? = nil, didSave: ((Int) -> Void)? = nil) async -> PhotoExport.Outcome {
        guard !jobs.isEmpty else { return .noPrints }
        var saved = 0
        for chunk in stride(from: 0, to: jobs.count, by: PhotoExport.batchSize) {
            guard !Task.isCancelled else { return .failed }
            let slice = Array(jobs[chunk..<min(chunk + PhotoExport.batchSize, jobs.count)])
            let outcome = await PhotoExport.saveJPEGs(slice.map(\.data))
            switch outcome {
            case .saved(let count, let assetIds):
                saved += count
                for (i, job) in slice.enumerated() {
                    let assetId = i < assetIds.count ? assetIds[i] : nil
                    markExported(rollId: rollId, frameIds: job.frameIds, assetId: assetId, asPair: job.asPair)
                }
                didSave?(count)
                // The Photos transaction is already committed. Even a cancelled
                // export must checkpoint its IDs before the next batch or exit.
                let writeFailed = await saveProgress() != nil
                if assetIds.count != slice.count || assetIds.contains("") {
                    issue?(.missingIdentifier)
                    return .failed
                }
                if writeFailed {
                    issue?(.checkpoint)
                    return .failed
                }
            case .noPrints:
                continue
            case .noPermission, .failed:
                return outcome
            }
        }
        if saved > 0 { return .saved(saved, []) }
        return .noPrints
    }

    func saveContactNotes(_ notes: ContactNotes, for id: UUID) -> Bool {
        guard let index = rolls.firstIndex(where: { $0.id == id && $0.state == .ready }),
              let data = try? JSONEncoder().encode(notes), data.count <= 196608 else { return false }
        let previous = rolls[index].contactNotes
        rolls[index].contactNotes = data
        persist(reportFailure: false)
        if lastPersistenceFailed { rolls[index].contactNotes = previous }
        return !lastPersistenceFailed
    }

    func savePrintClip(_ clip: PrintMovie.Clip) async -> PhotoExport.Outcome {
        guard await beginExport() else { return .failed }
        defer { exportBusy = false }
        return await clip.save()
    }

    func exportContactSheet(_ sheet: ContactSheet, options: ContactOutput) async -> PhotoExport.Outcome {
        guard await beginExport() else { return .failed }
        defer { exportBusy = false }
        guard albumRolls.contains(where: { $0.id == sheet.rollID }) else { return .noPrints }
        return await PhotoExport.saveContactSheet(sheet, options: options)
    }

    private func beginExport() async -> Bool {
        while exportBusy {
            do { try await Task.sleep(for: .milliseconds(40)) }
            catch { return false }
        }
        guard !Task.isCancelled else { return false }
        exportBusy = true
        return true
    }

    private func persistSoon() {
        persistTask?.cancel()
        persistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            persist(synchronous: false)
        }
    }

    private func persistNow() {
        persist()
    }

    private func saveProgress() async -> DevelopError? {
        await withCheckedContinuation { continuation in
            persist(synchronous: false) { error in continuation.resume(returning: error) }
        }
    }

    func flushPersistence() {
        guard libraryReady else { return }
        persistNow()
    }

    private var lastPersistenceFailed = false
    private var persistenceIssue: DevelopError = .index

    private func commitLibraryEdit(_ edit: LibraryEdit) async -> Bool {
        let saved = await withCheckedContinuation { continuation in
            persist(synchronous: false, edit: edit) { error in
                continuation.resume(returning: error == nil)
            }
        }
        if !saved { feedback.post(L("记录保存失败，请检查存储空间"), .storage) }
        return saved
    }

    // Queue notifications normally arrive after the write. A synchronous
    // background flush must settle the receipt before taking its snapshot.
    // Publish only the changed fields, preserving unrelated work in flight.
    private func settleEdit() {
        guard let pending = pendingEdit else { return }
        pendingEdit = nil
        let failure = PerformanceTrace.measure("IndexReceiptWait") { pending.receipt.wait() }
        guard failure == nil else { return }
        switch pending.edit {
        case .shot(let roll):
            if roll.returnTicket == true { returnTicketIssued = true }
            upsert(roll)
        case .load(let roll):
            rolls.append(roll)
            currentRollId = roll.id
            isoValue = roll.iso
            isoAuto = true
            if roll.isTutorial { guideRollID = roll.id } else { loadsThisMonth += 1 }
        case .submit(let id, let ready):
            guard let i = rolls.firstIndex(where: { $0.id == id }) else { return }
            rolls[i].state = .waiting
            rolls[i].developReadyAt = ready
        }
    }

    private func persist(synchronous: Bool = true, edit: LibraryEdit? = nil, reportFailure: Bool = true,
                         completion: (@MainActor (DevelopError?) -> Void)? = nil) {
        // Never replace an unreadable library with an empty onboarding store.
        guard !persistenceReadFailed else {
            lastPersistenceFailed = true
            persistenceIssue = .index
            completion?(.index)
            return
        }
        persistTask?.cancel()
        persistTask = nil
        if !synchronous, let pendingEdit {
            // Take the next snapshot only after the prior edit has settled.
            pendingEdit.receipt.whenFinished {
                if self.pendingEdit?.receipt === pendingEdit.receipt { self.settleEdit() }
                self.persist(synchronous: false, edit: edit, reportFailure: reportFailure, completion: completion)
            }
            return
        }
        settleEdit()
        // Stamp the roll and the one-time receipt in the same durable write.
        // Archived tickets count as issued, even after the roll is later deleted.
        let issued = returnTicketIssued || (synchronous && rolls.contains { $0.returnTicket == true })
        var store = PersistStore(
            returnTicketIssued: issued ? true : nil,
            pendingRollRemovals: pendingRollRemovals.isEmpty ? nil : pendingRollRemovals.sorted { $0.uuidString < $1.uuidString },
            rolls: rolls,
            currentRollId: currentRollId,
            flashOn: flashOn,
            soundOn: soundOn,
            hapticOn: hapticOn,
            softHaptics: softHaptics,
            ambientSound: ambientSound,
            proRAW: proRAW,
            proRAWDefaultOn: true,
            hasSeenHint: hasSeenHint,
            hasSeenBlackHint: hasSeenBlackHint,
            hasSeenDarkboxHint: hasSeenDarkboxHint,
            hasSeenAlbumHint: hasSeenAlbumHint,
            hasSeenEVHint: hasSeenEVHint,
            hasSeenFlashHint: hasSeenFlashHint,
            hasSeenManualHint: hasSeenManualHint,
            hasSeenRewindHint: hasSeenRewindHint,
            hasSeenExportHint: hasSeenExportHint,
            hasSeenKeepHint: hasSeenKeepHint,
            autoExportPrints: autoExportPrints,
            manualMode: manualMode,
            manualSettings: manualSnapshot,
            strictMode: strictMode,
            hasCompletedOnboarding: hasCompletedOnboarding,
            tutorialMaskDismissed: tutorialMaskDismissed,
            guideRollID: guideRollID,
            parkedCamera: parkedCamera,
            showsGrid: showsGrid,
            autoMacro: autoMacro,
            stereoPrinted: stereoPrinted, stereoUsed: stereoUsed,
            pendingPaperDebits: pendingPaperDebits.isEmpty ? nil : pendingPaperDebits,
            ticketReceipts: ticketReceipts.isEmpty ? nil : ticketReceipts,
            loadsThisMonth: loadsThisMonth,
            loadMonthStamp: loadMonthStamp,
            skipGranted: skipGranted,
            skipPurchased: skipPurchased,
            skipGrantQuota: skipGrantQuota,
            skipCloudUpdatedAt: skipCloudUpdatedAt,
            ticketJournal: ticketJournal
        )
        var staged = edit
        if staged?.stage(in: &store) == false {
            completion?(.index)
            return
        }
        let root = supportDir()
        let receipt = indexWriter.submit(store, url: root.appendingPathComponent("store.json"),
                                         backup: root.appendingPathComponent("store.backup.json"))
        if let staged { pendingEdit = (staged, receipt) }
        let finish: @MainActor @Sendable () -> Void = {
            if self.pendingEdit?.receipt === receipt { self.settleEdit() }
            let failure = synchronous ? PerformanceTrace.measure("IndexMainWait") { receipt.wait() } : receipt.wait()
            let error = failure.map { DevelopError.io($0, fallback: .index) }
            if synchronous {
                self.lastPersistenceFailed = error != nil
                self.persistenceIssue = error ?? .index
            }
            if error == nil {
                if issued { self.returnTicketIssued = true }
                BackupService.shared.changed()
            }
            // A caller with a completion presents the failure in its own flow.
            if error != nil && reportFailure && completion == nil {
                self.feedback.post(L("记录保存失败，请检查存储空间"), .storage)
            }
            completion?(error)
        }
        if synchronous { finish() } else { receipt.whenFinished(finish) }
    }

    private func load() async {
        let trace = PerformanceTrace.begin("LibraryLoad")
        defer { PerformanceTrace.end("LibraryLoad", trace) }
        let root = supportDir()
        let url = root.appendingPathComponent("store.json")
        let backupURL = root.appendingPathComponent("store.backup.json")
        let (result, unreadable) = await Task.detached(priority: .userInitiated) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .secondsSince1970
            let restored = StoreReader.firstValid(PersistStore.self, urls: [url, backupURL], decoder: dec)
            let failed = restored == nil && (FileManager.default.fileExists(atPath: url.path) ||
                                            FileManager.default.fileExists(atPath: backupURL.path))
            return (restored, failed)
        }.value
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        persistenceReadFailed = false
        // Older versions represented disabled cloud features by removing their keys.
        // Only seed defaults for an empty installation, never on recovery or upgrade.
        let defaults = UserDefaults.standard
        let seeded = "halfcam.initialPreferences.v1"
        if !defaults.bool(forKey: seeded), !unreadable {
            if result == nil && !defaults.bool(forKey: "halfcam.introduction.seen") {
                if defaults.data(forKey: Self.bodyAccountKey) == nil && !BackupService.shared.enabled {
                    defaults.set(true, forKey: BackupService.offerKey)
                }
                if defaults.object(forKey: UsageAnalytics.consentKey) == nil {
                    defaults.set(true, forKey: UsageAnalytics.introductionKey)
                }
            }
            defaults.set(true, forKey: seeded)
        }
        guard let restored = result else {
            if !unreadable, let writer = try? PaperWallet.writerID() { ticketJournal.writer = writer }
            if unreadable {
                persistenceReadFailed = true
                feedback.post(L("记录读取失败，请保留 App 并重试"), .library)
            }
            return
        }
        let store = restored.value
        // Force repair of the primary if the valid data came from the backup.
        indexWriter.restore(store, primary: restored.url == url ? restored.data : nil)
        rolls = store.rolls
        returnTicketIssued = store.returnTicketIssued == true || rolls.contains { $0.returnTicket == true }
        pendingRollRemovals = Set(store.pendingRollRemovals ?? []).subtracting(rolls.map(\.id))
        currentRollId = store.currentRollId
        flashOn = store.flashOn
        soundOn = store.soundOn
        hapticOn = store.hapticOn
        softHaptics = store.softHaptics ?? false
        ambientSound = store.ambientSound ?? true
        proRAW = store.prefersProRAW
        hasSeenHint = store.hasSeenHint
        hasSeenBlackHint = store.hasSeenBlackHint ?? false
        hasSeenDarkboxHint = store.hasSeenDarkboxHint ?? false
        hasSeenAlbumHint = store.hasSeenAlbumHint ?? false
        hasSeenEVHint = store.hasSeenEVHint ?? false
        hasSeenFlashHint = store.hasSeenFlashHint ?? false
        hasSeenManualHint = store.hasSeenManualHint ?? false
        hasSeenRewindHint = store.hasSeenRewindHint ?? false
        hasSeenExportHint = store.hasSeenExportHint ?? false
        hasSeenKeepHint = store.hasSeenKeepHint ?? false
        autoExportPrints = store.autoExportPrints ?? false
        manualMode = store.manualMode ?? false
        if manualMode, let settings = store.manualSettings {
            if let value = settings.iso, ISOStop(rawValue: value) != nil || value == currentRoll?.iso && value > 0 {
                isoAuto = false
                isoValue = value
            }
            if let speed = ShutterSpeed.allCases.first(where: { $0.denominator == settings.shutterDenominator }) {
                shutterAuto = false
                shutter = speed
            }
            if let lens = settings.lens, (0...1).contains(lens) {
                focusAuto = false
                focusLens = lens
            }
            aperture = settings.aperture.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ev = min(2, max(-2, settings.ev))
        }
        strictMode = store.strictMode ?? true
        hasCompletedOnboarding = store.hasCompletedOnboarding ?? !rolls.isEmpty
        tutorialMaskDismissed = store.tutorialMaskDismissed ?? false
        parkedCamera = store.parkedCamera
        guideRollID = store.guideRollID
        // 1.x stored the first lesson without a dedicated identifier.
        if store.showsGrid == nil, !hasCompletedOnboarding, guideRollID == nil, !tutorialMaskDismissed {
            if currentRoll?.isTutorial == false { hasCompletedOnboarding = true }
            else { guideRollID = rolls.last(where: \.isTutorial)?.id }
        }
        if guideRoll == nil { guideRollID = nil }
        showsGrid = store.showsGrid ?? false
        autoMacro = store.autoMacro ?? true
        stereoPrinted = store.stereoPrinted ?? []
        pendingPaperDebits = store.pendingPaperDebits ?? []
        ticketReceipts = store.ticketReceipts ?? [:]
        stereoUsed = max(0, store.stereoUsed ?? 0)
        loadsThisMonth = store.loadsThisMonth ?? 0
        loadMonthStamp = store.loadMonthStamp ?? ""
        skipGranted = store.skipGranted ?? 0
        skipPurchased = store.skipPurchased ?? store.skipTickets ?? 0
        skipGrantQuota = store.skipGrantQuota ?? 0
        skipCloudUpdatedAt = store.skipCloudUpdatedAt ?? 0
        if let saved = store.ticketJournal {
            ticketJournal = saved
        }
        // Use the existing installation ID excluded from device backups.
        if let writer = try? PaperWallet.writerID() {
            ticketJournal.writer = writer
        }
        if store.ticketJournal == nil && (skipPurchased > 0 || skipGrantQuota > 0 || !ticketReceipts.isEmpty) {
            ticketJournal.importLegacy(SkipCloudLedger(
                skipPurchased: skipPurchased, skipGranted: skipGranted, skipGrantQuota: skipGrantQuota,
                loadMonthStamp: loadMonthStamp, updatedAt: skipCloudUpdatedAt, ticketReceipts: ticketReceipts))
        }
    }

    private static let cloudSkipLedgerKey = "halfcam.cloud.skipLedger"

    private func listenSkipCloud() {
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                self?.handleSkipCloudChange(note)
            }
        }
        NotificationCenter.default.addObserver(
            forName: .halfcamSkipCloudRestore,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.pullSkipCloud()
            }
        }
    }

    private func handleSkipCloudChange(_ note: Notification) {
        guard !PaperLedger.onlyPaperChanged(note) else { return }
        pullSkipCloud()
    }

    private func pullSkipCloud() {
        guard !persistenceReadFailed else { return }
        let cloud = NSUbiquitousKeyValueStore.default
        cloud.synchronize()
        let before = ticketJournal
        // Read the previous format for migration only. Updated clients never
        // replace each other's totals, even before the first cloud download.
        if let data = cloud.data(forKey: Self.cloudSkipLedgerKey),
           let legacy = try? JSONDecoder().decode(SkipCloudLedger.self, from: data) {
            ticketJournal.importLegacy(legacy)
        }
        ticketJournal.receive(cloud.dictionaryRepresentation)
        let month = AppConst.monthStamp()
        let ledger = ticketJournal.balance(month: month)
        if before != ticketJournal || ledger.skipPurchased != skipPurchased ||
            ledger.skipGranted != skipGranted || ledger.skipGrantQuota != skipGrantQuota ||
            ledger.ticketReceipts != ticketReceipts {
            mergeSkipLedger(ledger, current: month)
        }
        pushSkipCloud()
    }

    private func mergeSkipLedger(_ ledger: SkipCloudLedger, current: String) {
        skipPurchased = ledger.skipPurchased
        ticketReceipts = ledger.ticketReceipts ?? [:]
        membership.restoreTicketReceipts(ticketReceipts)
        if ledger.loadMonthStamp == current {
            resetMonthlyUsageIfNeeded(current)
            skipGranted = ledger.skipGranted
            skipGrantQuota = ledger.skipGrantQuota
        }
        persist(synchronous: false)
    }

    private func pushSkipCloud() {
        guard !persistenceReadFailed, ticketJournal.own != TicketJournal.Part() else { return }
        let cloud = NSUbiquitousKeyValueStore.default
        let key = ticketJournal.key
        if let stored = cloud.data(forKey: key) {
            guard let remote = try? JSONDecoder().decode(TicketJournal.Part.self, from: stored),
                  remote.valid, remote != ticketJournal.own else { return }
            // A restored index may predate this installation's cloud writes.
            var union = ticketJournal.own
            union.merge(remote)
            if union != ticketJournal.own {
                ticketJournal.receive([key: stored])
                let month = AppConst.monthStamp()
                mergeSkipLedger(ticketJournal.balance(month: month), current: month)
                if union == remote { return }
            }
        }
        if let data = try? JSONEncoder().encode(ticketJournal.own) {
            cloud.set(data, forKey: key)
            cloud.synchronize()
        }
    }
}

// Independent of roll backups and the ticket ledger. Account tokens remain local.
extension AppModel {
    private var bodyCloudAccount: Data? {
        guard let token = FileManager.default.ubiquityIdentityToken else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
    }

    func setBodySync(_ enabled: Bool) {
        UserDefaults.standard.set(false, forKey: BackupService.offerKey)
        if enabled {
            guard let account = bodyCloudAccount else {
                bodyCloudAvailable = false
                return
            }
            UserDefaults.standard.set(account, forKey: Self.bodyAccountKey)
            refreshBodyCloud()
        } else {
            bodyUpload?.cancel()
            UserDefaults.standard.removeObject(forKey: Self.bodyAccountKey)
            syncBodyHistory = false
            bodySyncIssue = false
            bodyHistory.detach()
        }
    }

    func refreshBodyCloud() {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        let account = bodyCloudAccount
        bodyCloudAvailable = account != nil
        guard let bound = UserDefaults.standard.data(forKey: Self.bodyAccountKey) else { return }
        guard let account else {
            bodyUpload?.cancel()
            syncBodyHistory = false
            bodyHistory.detach()
            return
        }
        guard bound == account else {
            setBodySync(false)
            return
        }
        syncBodyHistory = true
        bodyHistory.join()
        NSUbiquitousKeyValueStore.default.synchronize()
        mergeBodyCloud()
    }

    func bodyCloudChanged(_ notification: Notification) {
        let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
        if reason == NSUbiquitousKeyValueStoreAccountChange {
            setBodySync(false)
            bodyCloudAvailable = bodyCloudAccount != nil
            return
        }
        guard syncBodyHistory else { return }
        if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
            bodySyncIssue = true
            return
        }
        if let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String],
           reason != NSUbiquitousKeyValueStoreInitialSyncChange,
           !keys.contains(where: { $0.hasPrefix(BodyContribution.prefix) }) { return }
        mergeBodyCloud()
    }

    private var bodyAccountMatches: Bool {
        guard syncBodyHistory, let account = bodyCloudAccount else { return false }
        return UserDefaults.standard.data(forKey: Self.bodyAccountKey) == account
    }

    private func mergeBodyCloud() {
        guard bodyAccountMatches else { return }
        let cloud = NSUbiquitousKeyValueStore.default
        var records: [BodyContribution] = []
        for (key, value) in cloud.dictionaryRepresentation where key.hasPrefix(BodyContribution.prefix) {
            guard let data = value as? Data, let record = BodyContribution.decode(data, key: key) else {
                bodySyncIssue = true
                return
            }
            records.append(record)
        }
        bodyHistory.merge(records)
        flushBodyHistory()
    }

    func flushBodyHistory() {
        guard bodyAccountMatches else { return }
        bodyUpload?.cancel()
        bodyUpload = nil
        let own = bodyHistory.contribution
        let cloud = NSUbiquitousKeyValueStore.default
        guard own.valid, let data = try? JSONEncoder().encode(own), data.count <= 8192 else {
            bodySyncIssue = true
            return
        }
        if let saved = cloud.data(forKey: own.key) {
            guard let previous = BodyContribution.decode(saved, key: own.key) else {
                bodySyncIssue = true
                return
            }
            if previous == own { return }
            guard previous.revision < own.revision else {
                bodySyncIssue = true
                return
            }
        }
        cloud.set(data, forKey: own.key)
        bodySyncIssue = false
    }
}
