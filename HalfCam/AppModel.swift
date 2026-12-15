import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Observation
import Photos
import UIKit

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
        writeDiskCache: Bool = true
    ) async -> UIImage? {
        if let hit = preview(key) { return hit }
        return await coalesce("p:" + key, priority: priority, trace: "PreviewLoad") {
            if let hit = self.preview(key) { return hit }
            let result = await self.imageWork.run(priority: Task.currentPriority) {
                PerformanceTrace.measure("ImageDecode") { () -> UIImage? in
                    let disk = Self.previewDiskURL(for: url)
                    if writeDiskCache, FileManager.default.fileExists(atPath: disk.path),
                       let img = Self.decode(disk, maxSide: 360) { return img }
                    guard let img = Self.decode(url, maxSide: 360) else { return nil as UIImage? }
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

    func loadDisplay(key: String, url: URL, maxSide: CGFloat = 1200) async -> UIImage? {
        if let hit = display(key) { return hit }
        return await coalesce("d:" + key, trace: "DisplayLoad") {
            if let hit = self.display(key) { return hit }
            let result = await self.imageWork.run(priority: Task.currentPriority) {
                PerformanceTrace.measure("ImageDecode") { Self.decode(url, maxSide: maxSide) }
            }
            guard let img = result ?? nil else { return nil }
            self.remember(.display, key: key, image: img)
            return img
        }
    }

    func loadNegative(key: String, url: URL) async -> UIImage? {
        if let hit = negative(key) { return hit }
        return await coalesce("n:" + key, trace: "NegativeLoad") {
            if let hit = self.negative(key) { return hit }
            // Await the shared preview BEFORE occupying a worker. This also avoids
            // a nested bounded-queue deadlock when all workers need a preview.
            guard let pos = await self.loadPreview(key: key, url: url), !Task.isCancelled else { return nil }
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
    var rolls: [Roll] = []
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
    var hasSeenRewindHint = false
    var hasSeenExportHint = false
    var hasSeenKeepHint = false
    var autoExportPrints = true
    var exportFilmBorder = true
    var exportBusy = false
    var exportNotice = ""
    var hasCompletedOnboarding = false
    var tutorialMaskDismissed = false
    var autoMacro = true
    var pendingLoadRoll = false
    var showPaywall = false
    private(set) var requestedCapacity: Int?
    var presentingLoadRoll = false
    var loadsThisMonth = 0
    var loadMonthStamp = ""
    var skipGranted = 0
    var skipPurchased = 0
    var skipGrantQuota = 0
    private var skipCloudUpdatedAt: TimeInterval = 0
    private var skipCloudReady = false

    var skipTickets: Int { skipGranted + skipPurchased }
    let membership = Entitlements.shared
    var pipelineRunning = false
    private(set) var developRuns: [UUID: DevelopRun] = [:]
    private var developQueue: [UUID] = []
    private var activeDevelopID: UUID?
    private var waitingForFirstUnlock = false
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
    var handoffToast = ""
    var pendingDevelopId: UUID?
    var ritualRollId: UUID?
    var isCapturing = false
    var camera = CameraSession()
    var proRAW = false
    private var persistTask: Task<Void, Never>?
    @ObservationIgnored private let indexWriter = LibraryIndexWriter()
    @ObservationIgnored private var pendingShot: (roll: Roll, receipt: LibraryIndexWriter.Receipt)?
    @ObservationIgnored private var committingShot = false
    private var persistenceReadFailed = false
    @ObservationIgnored private var cachedSupportDirectory: URL?
    private var coverWarmup: Task<Void, Never>?
    private var coverWarmupPriority: TaskPriority?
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
        rolls.filter { $0.state != .ready }.sorted { $0.loadedAt > $1.loadedAt }
    }

    var albumRolls: [Roll] {
        rolls.filter { $0.state == .ready }.sorted { ($0.developedAt ?? $0.loadedAt) > ($1.developedAt ?? $1.loadedAt) }
    }

    var tier: MembershipTier { membership.tier }

    var monthlyLimit: Int? { AppConst.monthlyLimit(tier) }

    var quotaExhausted: Bool {
        monthlyLimit.map { loadsThisMonth >= $0 } ?? false
    }

    func openMembership(capacity: Int? = nil) {
        rolloverMonth()
        requestedCapacity = capacity
        membership.clearNotice()
        showPaywall = true
    }

    func closeMembership() {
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

    var isOnboarding: Bool { !hasCompletedOnboarding }

    var tutorialDumpRollId: UUID? {
        guard isOnboarding else { return nil }
        return albumRolls.first(where: \.isTutorial)?.id
    }

    var tutorialInProgress: Bool {
        isOnboarding && rolls.contains { $0.isTutorial && $0.state != .ready }
    }

    var tutorialLocked: Bool {
        guard isOnboarding else { return false }
        if let roll = currentRoll { return roll.isTutorial }
        return tutorialInProgress || currentRollId == nil
    }

    var counterText: String {
        guard let roll = currentRoll else { return "--" }
        if !roll.leaderConsumed { return "00" }
        if roll.armed { return String(format: "%02d", min(roll.capacity, roll.shotCount + 1)) }
        return String(format: "%02d", roll.shotCount)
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
        camera.discoverForLaunch()
        load()
        camera.setFlash(flashOn)
        camera.setProRAW(proRAW)
        camera.setAutoMacro(autoMacro)
        if manualMode { applyExposureMode(restoring: true) }
        if !rolls.contains(where: { $0.state == .developing }) {
            camera.prepareForPreview()
        }
        listenSkipCloud()
        pullSkipCloud()
        membership.onSkipPackGranted = { [weak self] count in
            self?.addSkipTickets(count)
        }
        applyFeel(restoring: true)
        language = L10n.shared.language
        // Loading a roll prewarms its film/paper pair. Merely opening the camera
        // should not create a Metal spectral engine while the first preview starts.
        if let developing = rolls.first(where: { $0.state == .developing }) {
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
        if isOnboarding, currentRollId == nil, rolls.contains(where: { $0.isTutorial && $0.state != .ready }) {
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
        Task { await membership.refresh() }
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled else { return }
        await reconcileExportedPrints()
        if !warmedCovers, !Task.isCancelled {
            warmedCovers = true
            await warmupAlbumCovers()
        }
    }

    @discardableResult
    func rolloverMonth() -> Bool {
        guard !waitingForFirstUnlock else { return false }
        let stamp = AppConst.monthStamp()
        let rolled = loadMonthStamp != stamp
        if rolled {
            loadMonthStamp = stamp
            loadsThisMonth = 0
            skipGranted = 0
            skipGrantQuota = 0
        }
        syncSkipGrant()
        if rolled { persistSoon() }
        return rolled
    }

    func syncSkipGrant() {
        guard !waitingForFirstUnlock else { return }
        let quota = AppConst.monthlySkipGrant(tier)
        guard quota > skipGrantQuota else { return }
        skipGranted += quota - skipGrantQuota
        skipGrantQuota = quota
        persistSoon()
        pushSkipCloud()
    }

    func loadRoll(
        film: FilmRecipe,
        grain: GrainLevel,
        leak: LeakLevel,
        diffusion: DiffusionLevel = .off,
        dateStamp: Bool,
        paperId: String = "",
        cameraFilter: String = "",
        capacity: Int = AppConst.capacity,
        isTutorial: Bool = false
    ) {
        guard !isCapturing, !persistenceReadFailed, currentRoll == nil else { return }
        if !isTutorial {
            rolloverMonth()
            guard canLoadRoll, canUseCapacity(capacity) else { return }
        }
        let roll = Roll(
            id: UUID(),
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
        rolls.append(roll)
        currentRollId = roll.id
        isoValue = film.iso
        isoAuto = true
        let filmId = film.id
        let paper = roll.paperId
        let ticket = hc_spk_generation()
        if ticket & 1 == 1, !pipelineRunning, ProcessInfo.processInfo.thermalState != .critical {
            DispatchQueue.global(qos: .utility).async {
                SpektraEngine.shared.warmUp(film: FilmCatalog.spkFilm(id: filmId), paper: paper, ticket: ticket)
            }
        }
        if !isTutorial {
            loadsThisMonth += 1
        }
        Soundboard.shared.play("back")
        Haptics.shared.latch()
        applyExposureMode()
        persistNow()
    }

    func setManualMode(_ on: Bool) {
        guard manualMode != on else { return }
        manualMode = on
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

    func setAperture(_ value: Float) {
        aperture = value
        camera.setAperture(value)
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
            ev: ev
        ))
        if manualMode && !restoring { persistSoon() }
    }

    func wind() {
        guard !isCapturing else { return }
        guard var roll = currentRoll, roll.canWind else { return }
        if !roll.leaderConsumed {
            roll.leaderConsumed = true
        }
        roll.armed = true
        currentRoll = roll
        Soundboard.shared.play("wind")
        Haptics.shared.advance()
        hasSeenHint = true
        persist(synchronous: false)
    }

    func commitShot(_ data: Data, rollId: UUID) async -> Bool {
        guard !committingShot, !persistenceReadFailed, let roll = currentRoll,
              roll.id == rollId, roll.canShoot, !data.isEmpty else { return false }
        committingShot = true
        defer { committingShot = false }
        let index = roll.shotCount + 1
        let frameID = UUID()
        let dir = rollDir(roll.id)
        let meter = camera.lastMeter
        let shotAt = Date()
        let saved = await Task.detached(priority: .userInitiated) { () -> URL? in
            let trace = PerformanceTrace.begin("PhotoWrite")
            defer { PerformanceTrace.end("PhotoWrite", trace) }
            do {
                // Never overwrite or roll back a negative from an earlier
                // attempt, including when the index was restored from backup.
                let numbered = dir.appendingPathComponent(String(format: "%03d.neg", index))
                let url = FileManager.default.fileExists(atPath: numbered.path)
                    ? dir.appendingPathComponent("\(frameID.uuidString).neg") : numbered
                try Self.writeCaptureData(data, to: url)
                return url
            } catch {
                return nil
            }
        }.value
        guard let saved else { return false }
        var committed = false
        defer {
            // Keep the capture guard until rollback is complete, so an
            // immediate retry cannot race cleanup of the same numbered file.
            if !committed, unlink(saved.path) != 0, errno != ENOENT {
                PerformanceTrace.event("PhotoRollbackFailed", id: PerformanceTrace.makeID())
            }
        }
        guard var live = currentRoll, live.id == rollId, live.canShoot,
              live.shotCount == roll.shotCount else { return false }
        let frame = Frame(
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
        live.frames.append(frame)
        live.shotCount = index
        live.armed = false
        if live.isFull {
            live.state = .needsRewind
        }
        // Do not publish a consumed frame until both files are durable.
        committed = await withCheckedContinuation { continuation in
            persist(synchronous: false, shot: live) { error in
                continuation.resume(returning: error == nil)
            }
        }
        return committed
    }

    private nonisolated static func writeCaptureData(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    func rewind() {
        guard !isCapturing else { return }
        guard var roll = currentRoll else { return }
        guard roll.state == .needsRewind || (roll.state == .shooting && roll.shotCount > 0) else { return }
        roll.state = .canDevelop
        roll.armed = false
        roll.rewindAt = Date()
        currentRoll = nil
        upsert(roll)
        pendingDevelopId = roll.id
        if !isOnboarding {
            showDarkbox = true
        }
        persistNow()
    }

    func forceUnload(ignoreStrict: Bool = false) {
        guard !isCapturing else { return }
        guard let roll = currentRoll else { return }
        if !ignoreStrict, strictMode, roll.shotCount > 0, !roll.isFull { return }
        if roll.shotCount == 0 {
            rolls.removeAll { $0.id == roll.id }
            try? FileManager.default.removeItem(at: rollDir(roll.id))
            currentRollId = nil
        } else {
            var r = roll
            r.state = .canDevelop
            r.armed = false
            r.rewindAt = Date()
            currentRollId = nil
            upsert(r)
            pendingDevelopId = r.id
            showDarkbox = true
        }
        persistNow()
    }

    func submitDevelop(_ id: UUID) {
        guard let idx = rolls.firstIndex(where: { $0.id == id }) else { return }
        guard rolls[idx].state == .canDevelop else { return }
        let tutorial = rolls[idx].isTutorial
        let wait = AppConst.waitDuration(
            capacity: rolls[idx].capacity,
            seed: rolls[idx].rollSeed,
            tutorial: tutorial
        )
        let ready = Date().addingTimeInterval(wait)
        rolls[idx].state = .waiting
        rolls[idx].developReadyAt = ready
        persistNow()
        if lastPersistenceFailed {
            rolls[idx].state = .canDevelop
            rolls[idx].developReadyAt = nil
            return
        }
        enqueueDevelop(id)
        if tutorial {
            showDarkroom = false
            ritualRollId = nil
            showDarkbox = true
            handoffToast = L("已送进暗房 · 约 5 秒")
        } else {
            let film = FilmCatalog.recipe(id: rolls[idx].filmId)
            DevelopNotify.schedule(rollId: id, filmName: film.name, at: ready)
            ritualRollId = id
            showDarkroom = true
            Task { await DevelopLive.sync(rolls: rolls) }
            Task {
                let delay = ready.timeIntervalSinceNow
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                }
                await DevelopLive.sync(rolls: self.rolls)
            }
        }
    }

    func finishHandoff() {
        let seconds: TimeInterval = {
            guard let id = ritualRollId,
                  let roll = rolls.first(where: { $0.id == id }),
                  let ready = roll.developReadyAt else { return 0 }
            return max(0, ready.timeIntervalSinceNow)
        }()
        showDarkroom = false
        ritualRollId = nil
        showDarkbox = true
        if seconds > 0 {
            if seconds < 60 {
                handoffToast = L("已送进暗房 · 约 \(Int(ceil(seconds))) 秒")
            } else {
                let minutes = max(1, Int(ceil(seconds / 60)))
                handoffToast = L("已送进暗房 · 约 \(minutes) 分钟")
            }
        }
        persistNow()
    }

    func collectDevelop(_ id: UUID) {
        guard let roll = rolls.first(where: { $0.id == id }) else { return }
        guard roll.state == .waiting, roll.isWaitReady else { return }
        presentRitual(id)
    }

    func addSkipTickets(_ count: Int) {
        guard count != 0 else { return }
        skipPurchased = max(0, skipPurchased + count)
        persistNow()
        pushSkipCloud()
    }

    func applySkipTicket(_ id: UUID) {
        guard skipTickets > 0 else { return }
        guard let idx = rolls.firstIndex(where: { $0.id == id }) else { return }
        guard rolls[idx].state == .waiting, !rolls[idx].isTutorial else { return }
        guard rolls[idx].waitRemaining > 0 else { return }
        let previous = (rolls[idx].developReadyAt, skipGranted, skipPurchased)
        if skipGranted > 0 {
            skipGranted -= 1
        } else {
            skipPurchased = max(0, skipPurchased - 1)
        }
        rolls[idx].developReadyAt = Date()
        persistNow()
        if lastPersistenceFailed {
            (rolls[idx].developReadyAt, skipGranted, skipPurchased) = previous
            return
        }
        pushSkipCloud()
        let film = FilmCatalog.recipe(id: rolls[idx].filmId)
        DevelopNotify.schedule(rollId: id, filmName: film.name, at: rolls[idx].developReadyAt ?? Date())
        Task { await DevelopLive.sync(rolls: rolls) }
    }

    func resumeRitual(_ id: UUID) {
        guard rolls.contains(where: { $0.id == id && $0.state == .developing }) else { return }
        ritualRollId = id
        showDarkbox = false
        showDarkroom = true
        requestDevelop(id)
    }

    func presentRitual(_ id: UUID) {
        guard let idx = rolls.firstIndex(where: { $0.id == id }) else { return }
        rolls[idx].state = .developing
        ritualRollId = id
        showDarkbox = false
        showDarkroom = true
        persistNow()
        DevelopNotify.cancel(rollId: id)
        Task { await DevelopLive.sync(rolls: rolls) }
        requestDevelop(id)
    }

    func openDarkboxFromNotify() {
        showAlbum = false
        showSettings = false
        showDarkbox = true
    }

    func refreshLiveActivities() {
        Task { await DevelopLive.sync(rolls: rolls) }
    }

    func finishRitual(loadNew: Bool = false, autoDump: Bool? = nil) {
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
        developRuns[id] = nil
        if isOnboarding, !tutorial {
            completeOnboarding()
        }
        Task { await DevelopLive.sync(rolls: rolls) }
        showDarkroom = false
        ritualRollId = nil
        showDarkbox = false
        if loadNew {
            showAlbum = false
            pendingLoadRoll = true
        } else {
            showAlbum = true
            Task { await warmupCover(of: finished, priority: .userInitiated) }
        }
        let shouldDump = autoDump ?? autoExportPrints
        if shouldDump, !tutorial {
            Task {
                let outcome = await exportPrints(rollId: id)
                switch outcome {
                case .saved, .noPrints:
                    break
                case .noPermission, .failed:
                    flashExportNotice(PhotoExport.toast(outcome))
                }
            }
        }
    }

    func deleteAlbumRoll(_ id: UUID) {
        guard let roll = rolls.first(where: { $0.id == id }), roll.state == .ready else { return }
        rolls.removeAll { $0.id == id }
        ImageStore.shared.purge(prefix: id.uuidString)
        try? FileManager.default.removeItem(at: rollDir(id))
        persistNow()
    }

    func markExported(rollId: UUID, frameIds: [UUID], assetId: String? = nil, asPair: Bool = false) {
        guard let ri = rolls.firstIndex(where: { $0.id == rollId }) else { return }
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
        if rolls[ri].state == .ready || developRuns[rollId]?.phase == .completed { completeOnboarding() }
    }

    func isPairDumped(_ frames: [Frame]) -> Bool {
        let ready = frames.filter { $0.developed && $0.posFileName != nil }
        guard !ready.isEmpty else { return false }
        if ready.count == 1 { return ready[0].exported }
        let common = ready.dropFirst().reduce(Set(ready[0].exportedPairAssetIds)) {
            $0.intersection($1.exportedPairAssetIds)
        }
        return !common.isEmpty
    }

    func unexportedDumpGroups(in roll: Roll) -> [[Frame]] {
        filmPairs(roll.frames).filter { pair in
            let ready = pair.filter { $0.developed && $0.posFileName != nil }
            guard !ready.isEmpty else { return false }
            return !isPairDumped(ready)
        }
    }

    func dumpGroupCount(in roll: Roll) -> Int {
        filmPairs(roll.frames).filter { pair in
            pair.contains { $0.developed && $0.posFileName != nil }
        }.count
    }

    func reconcileExportedPrints() async {
        // A limited library cannot distinguish a deleted asset from a hidden one.
        // Reconciliation is not a reason to display a permission prompt.
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        let missing = await Task.detached(priority: .utility) { [rolls] in
            let ids = Set(rolls.flatMap { roll in
                roll.frames.flatMap { $0.exportedAssetIds + $0.exportedPairAssetIds }
            })
            guard !ids.isEmpty else { return ids }
            return ids.subtracting(PhotoExport.liveAssetIds(Array(ids)))
        }.value
        guard !missing.isEmpty, !Task.isCancelled,
              PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        var changed = false
        for ri in rolls.indices {
            for fi in rolls[ri].frames.indices {
                let singles = rolls[ri].frames[fi].exportedAssetIds
                if !singles.isEmpty {
                    let kept = singles.filter { !missing.contains($0) }
                    if kept.isEmpty {
                        rolls[ri].frames[fi].exported = false
                        rolls[ri].frames[fi].exportedAssetIds = []
                        changed = true
                    } else if kept.count != singles.count {
                        rolls[ri].frames[fi].exportedAssetIds = kept
                        changed = true
                    }
                }
                let pairs = rolls[ri].frames[fi].exportedPairAssetIds
                if !pairs.isEmpty {
                    let kept = pairs.filter { !missing.contains($0) }
                    if kept.count != pairs.count {
                        rolls[ri].frames[fi].exportedPairAssetIds = kept
                        changed = true
                    }
                }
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

    func setExportFilmBorder(_ on: Bool) {
        exportFilmBorder = on
        persistSoon()
    }

    func hasUnexportedPrints(_ roll: Roll) -> Bool {
        !unexportedDumpGroups(in: roll).isEmpty
    }

    var unexportedRollCount: Int {
        albumRolls.filter { hasUnexportedPrints($0) }.count
    }

    var unexportedFrameCount: Int {
        albumRolls.reduce(0) { $0 + unexportedDumpGroups(in: $1).count }
    }

    func formattedStorage() async -> String {
        let root = supportDir()
        let bytes = await Task.detached(priority: .utility) {
            Self.storageBytes(at: root)
        }.value
        guard bytes > 0 else { return "—" }
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useKB, .useMB, .useGB]
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }

    func exportPrints(rollId: UUID) async -> PhotoExport.Outcome {
        guard await beginExport() else { return .failed }
        defer { exportBusy = false }
        guard let roll = rolls.first(where: { $0.id == rollId }) else { return .noPrints }
        if roll.state == .developing, let run = developRuns[rollId], run.error != nil {
            // Keep half-frame positions; never pair unrelated frames around a gap.
            let groups = unexportedDumpGroups(in: roll).map { pair in
                pair.filter { run.verified.contains($0.id) }
            }
            return await flushDumpGroups(rollId: roll.id, groups: groups)
        }
        guard roll.state == .ready || developRuns[rollId]?.phase == .completed else { return .failed }
        return await flushDumpGroups(rollId: roll.id, groups: unexportedDumpGroups(in: roll))
    }

    func exportAllUnexportedPrints() async -> PhotoExport.Outcome {
        guard await beginExport() else { return .failed }
        defer { exportBusy = false }
        var saved = 0
        for roll in albumRolls {
            guard !Task.isCancelled else { return .failed }
            let groups = unexportedDumpGroups(in: roll)
            guard !groups.isEmpty else { continue }
            let outcome = await flushDumpGroups(rollId: roll.id, groups: groups)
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

    func exportJPEGPayload(_ data: Data, rollId: UUID, frameIds: [UUID], asPair: Bool = false, copy: Bool = false) async -> PhotoExport.Outcome {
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
        let next = on && camera.proRAWSupported
        proRAW = next
        camera.setProRAW(next)
        persistSoon()
    }

    func setAutoMacro(_ on: Bool) {
        autoMacro = on
        camera.setAutoMacro(on)
        persistSoon()
    }

    func dismissTutorialMask() {
        guard !tutorialMaskDismissed else { return }
        tutorialMaskDismissed = true
        persistSoon()
    }

    func completeOnboarding() {
        guard isOnboarding else { return }
        hasCompletedOnboarding = true
        persistNow()
    }

    func resetOnboardingForTest() {
        guard AppLab.enabled, !isCapturing, !pipelineRunning else { return }
        hasCompletedOnboarding = false
        tutorialMaskDismissed = false
        hasSeenHint = false
        hasSeenBlackHint = false
        hasSeenDarkboxHint = false
        hasSeenEVHint = false
        hasSeenFlashHint = false
        hasSeenManualHint = false
        hasSeenRewindHint = false
        hasSeenKeepHint = false
        if let roll = currentRoll {
            if roll.isTutorial || roll.shotCount == 0 {
                removeRollFiles(roll.id)
                rolls.removeAll { $0.id == roll.id }
                currentRollId = nil
            } else {
                forceUnload(ignoreStrict: true)
            }
        }
        let leftover = rolls.filter { $0.isTutorial && $0.state != .ready }
        for roll in leftover {
            developRuns[roll.id] = nil
            DevelopNotify.cancel(rollId: roll.id)
            removeRollFiles(roll.id)
        }
        rolls.removeAll { $0.isTutorial && $0.state != .ready }
        developQueue.removeAll { id in leftover.contains { $0.id == id } }
        ritualRollId = nil
        pendingDevelopId = nil
        handoffToast = ""
        showSettings = false
        showAlbum = false
        showDarkbox = false
        showDarkroom = false
        persistNow()
        Task { await DevelopLive.sync(rolls: rolls) }
        pendingLoadRoll = true
    }

    private func removeRollFiles(_ id: UUID) {
        ImageStore.shared.purge(prefix: id.uuidString)
        try? FileManager.default.removeItem(at: rollDir(id))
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
        return await ImageStore.shared.loadPreview(key: key, url: url, priority: priority)
    }

    func warmupAlbumCovers(priority: TaskPriority = .utility) async {
        if let flying = coverWarmup, let flyingPriority = coverWarmupPriority, flyingPriority >= priority {
            await flying.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let rolls = Array(self.albumRolls.prefix(8))
            for roll in rolls {
                await self.warmupCover(of: roll, priority: priority)
            }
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
        let pair = filmPairs(roll.frames).first ?? []
        for frame in pair {
            while isCapturing {
                do { try await Task.sleep(for: .milliseconds(400)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            _ = await loadPreview(roll: roll, frame: frame, priority: priority)
        }
    }

    func loadDisplay(roll: Roll, frame: Frame) async -> UIImage? {
        guard let key = stillKey(roll: roll, frame: frame), let url = stillURL(roll: roll, frame: frame) else { return nil }
        return await ImageStore.shared.loadDisplay(key: key, url: url)
    }

    func loadNegative(roll: Roll, frame: Frame) async -> UIImage? {
        guard let key = stillKey(roll: roll, frame: frame), let url = stillURL(roll: roll, frame: frame) else { return nil }
        return await ImageStore.shared.loadNegative(key: key, url: url)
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
              roll.frames.allSatisfy({ (1...72).contains($0.index) && !$0.fileName.contains("/")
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
        if let error = await saveDevelopProgress() { stopDevelop(id, issue: error); return }
        guard !yieldDevelop(id, ticket: ticket) else { return }
        var firstError: DevelopError?
        for frame in roll.frames {
            if completed[frame.id] != nil { continue }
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
                    if let error = await saveDevelopProgress() { stopDevelop(id, issue: error); return }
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

    private func flushDumpGroups(rollId: UUID, groups: [[Frame]]) async -> PhotoExport.Outcome {
        guard let roll = rolls.first(where: { $0.id == rollId }) else { return .noPrints }
        var jobs: [DumpJob] = []
        jobs.reserveCapacity(PhotoExport.batchSize)
        var batchBytes = 0
        var saved = 0
        var failed = false
        let bordered = exportFilmBorder
        for pair in groups {
            guard !Task.isCancelled else { return .failed }
            let ready = pair.filter { $0.developed && $0.posFileName != nil }
            guard !ready.isEmpty else { continue }
            let urls = ready.compactMap { exportJPEGURL(roll: roll, frame: $0) }
            guard urls.count == ready.count else {
                failed = true
                continue
            }
            let asPair = ready.count >= 2
            let rebates = bordered ? ready.map { filmRebate($0.index) } : []
            guard let data = await PhotoExport.composeJPEG(urls: urls, rebates: rebates, filmBorder: bordered) else {
                failed = true
                continue
            }
            jobs.append(DumpJob(frameIds: ready.map(\.id), data: data, asPair: asPair))
            batchBytes += data.count
            if jobs.count == PhotoExport.batchSize || batchBytes >= PhotoExport.batchByteLimit {
                let outcome = await flushDumpJobs(rollId: rollId, jobs: jobs)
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
            let outcome = await flushDumpJobs(rollId: rollId, jobs: jobs)
            switch outcome {
            case .saved(let count, _): saved += count
            case .noPrints: break
            case .noPermission, .failed: return outcome
            }
        }
        if failed { return .failed }
        return saved > 0 ? .saved(saved, []) : .noPrints
    }

    private func flushDumpJobs(rollId: UUID, jobs: [DumpJob]) async -> PhotoExport.Outcome {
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
            case .noPrints:
                continue
            case .noPermission, .failed:
                return outcome
            }
        }
        if saved > 0 { return .saved(saved, []) }
        return .noPrints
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

    private func flashExportNotice(_ text: String) {
        exportNotice = text
        Task { @MainActor in
            // Error messages can wrap to several lines in translated layouts.
            try? await Task.sleep(for: .seconds(5))
            if exportNotice == text { exportNotice = "" }
        }
    }

    private nonisolated static func storageBytes(at root: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.fileSize ?? 0)
        }
        return total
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

    private func saveDevelopProgress() async -> DevelopError? {
        await withCheckedContinuation { continuation in
            persist(synchronous: false) { error in continuation.resume(returning: error) }
        }
    }

    func flushPersistence() {
        persistNow()
    }

    private var lastPersistenceFailed = false
    private var persistenceIssue: DevelopError = .index

    // In the usual case the notification runs after the write. If a competing
    // save (including a background flush) arrives first, settle that one frame
    // before building its snapshot. No later snapshot can erase a saved shot
    // or accidentally commit a failed one.
    private func settleShot() {
        guard let shot = pendingShot else { return }
        pendingShot = nil
        if shot.receipt.wait() == nil { upsert(shot.roll) }
    }

    private func persist(synchronous: Bool = true, shot: Roll? = nil,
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
        if !synchronous, let pendingShot {
            // A concurrent develop checkpoint must not stall the viewfinder
            // while the shot's index is still on disk.
            pendingShot.receipt.whenFinished {
                if self.pendingShot?.receipt === pendingShot.receipt { self.settleShot() }
                self.persist(synchronous: false, shot: shot, completion: completion)
            }
            return
        }
        settleShot()
        var store = PersistStore(
            rolls: rolls,
            currentRollId: currentRollId,
            flashOn: flashOn,
            soundOn: soundOn,
            hapticOn: hapticOn,
            softHaptics: softHaptics,
            ambientSound: ambientSound,
            proRAW: proRAW,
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
            exportFilmBorder: exportFilmBorder,
            manualMode: manualMode,
            manualSettings: manualMode ? ManualSettings(
                iso: isoAuto ? nil : isoValue,
                shutterDenominator: shutterAuto ? nil : shutter.denominator,
                lens: focusAuto ? nil : focusLens,
                ev: ev
            ) : nil,
            strictMode: strictMode,
            hasCompletedOnboarding: hasCompletedOnboarding,
            tutorialMaskDismissed: tutorialMaskDismissed,
            autoMacro: autoMacro,
            loadsThisMonth: loadsThisMonth,
            loadMonthStamp: loadMonthStamp,
            skipGranted: skipGranted,
            skipPurchased: skipPurchased,
            skipGrantQuota: skipGrantQuota,
            skipCloudUpdatedAt: skipCloudUpdatedAt
        )
        if let shot {
            guard let i = store.rolls.firstIndex(where: { $0.id == shot.id }) else {
                completion?(.index)
                return
            }
            store.rolls[i] = shot
        }
        let root = supportDir()
        let receipt = indexWriter.submit(store, url: root.appendingPathComponent("store.json"),
                                         backup: root.appendingPathComponent("store.backup.json"))
        if let shot { pendingShot = (shot, receipt) }
        let finish: @MainActor @Sendable () -> Void = {
            if self.pendingShot?.receipt === receipt { self.settleShot() }
            let error = receipt.wait().map { DevelopError.io($0, fallback: .index) }
            if synchronous {
                self.lastPersistenceFailed = error != nil
                self.persistenceIssue = error ?? .index
            }
            if error != nil { self.flashExportNotice(L("记录保存失败，请检查存储空间")) }
            completion?(error)
        }
        if synchronous { finish() } else { receipt.whenFinished(finish) }
    }

    private func load() {
        let trace = PerformanceTrace.begin("LibraryLoad")
        defer { PerformanceTrace.end("LibraryLoad", trace) }
        let url = supportDir().appendingPathComponent("store.json")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let backupURL = supportDir().appendingPathComponent("store.backup.json")
        guard let restored = StoreReader.firstValid(PersistStore.self, urls: [url, backupURL], decoder: dec) else {
            if FileManager.default.fileExists(atPath: url.path) ||
               FileManager.default.fileExists(atPath: backupURL.path) {
                persistenceReadFailed = true
                exportNotice = L("记录读取失败，请保留 App 并重试")
            }
            return
        }
        let store = restored.value
        // Force repair of the primary if the valid data came from the backup.
        indexWriter.restore(store, primary: restored.url == url ? restored.data : nil)
        rolls = store.rolls
        currentRollId = store.currentRollId
        flashOn = store.flashOn
        soundOn = store.soundOn
        hapticOn = store.hapticOn
        softHaptics = store.softHaptics ?? false
        ambientSound = store.ambientSound ?? true
        proRAW = store.proRAW ?? false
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
        autoExportPrints = store.autoExportPrints ?? true
        exportFilmBorder = store.exportFilmBorder ?? true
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
            ev = min(2, max(-2, settings.ev))
        }
        strictMode = store.strictMode ?? true
        hasCompletedOnboarding = store.hasCompletedOnboarding ?? !rolls.isEmpty
        tutorialMaskDismissed = store.tutorialMaskDismissed ?? false
        autoMacro = store.autoMacro ?? true
        loadsThisMonth = store.loadsThisMonth ?? 0
        loadMonthStamp = store.loadMonthStamp ?? ""
        skipGranted = store.skipGranted ?? 0
        skipPurchased = store.skipPurchased ?? store.skipTickets ?? 0
        skipGrantQuota = store.skipGrantQuota ?? 0
        skipCloudUpdatedAt = store.skipCloudUpdatedAt ?? 0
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
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !skipCloudReady else { return }
            skipCloudReady = true
            if skipPurchased > 0 {
                pushSkipCloud()
            }
        }
    }

    private func handleSkipCloudChange(_ note: Notification) {
        let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
        if reason == NSUbiquitousKeyValueStoreInitialSyncChange
            || reason == NSUbiquitousKeyValueStoreServerChange {
            skipCloudReady = true
        }
        pullSkipCloud()
    }

    private func pullSkipCloud() {
        let cloud = NSUbiquitousKeyValueStore.default
        cloud.synchronize()
        guard let data = cloud.data(forKey: Self.cloudSkipLedgerKey),
              let ledger = try? JSONDecoder().decode(SkipCloudLedger.self, from: data)
        else {
            if skipCloudReady, skipPurchased > 0 {
                pushSkipCloud()
            }
            return
        }
        skipCloudReady = true
        let firstUpgrade = skipCloudUpdatedAt == 0 && (skipPurchased > 0 || skipGranted > 0)
        if firstUpgrade {
            skipPurchased = max(skipPurchased, ledger.skipPurchased)
            let current = AppConst.monthStamp()
            if ledger.loadMonthStamp == current {
                skipGranted = max(skipGranted, ledger.skipGranted)
                skipGrantQuota = max(skipGrantQuota, ledger.skipGrantQuota)
                if loadMonthStamp != current {
                    loadMonthStamp = ledger.loadMonthStamp
                }
            }
            pushSkipCloud()
            return
        }
        guard ledger.updatedAt > skipCloudUpdatedAt else { return }
        skipPurchased = ledger.skipPurchased
        let current = AppConst.monthStamp()
        if ledger.loadMonthStamp == current {
            skipGranted = ledger.skipGranted
            skipGrantQuota = ledger.skipGrantQuota
            if loadMonthStamp != current {
                loadMonthStamp = ledger.loadMonthStamp
            }
        }
        skipCloudUpdatedAt = ledger.updatedAt
        persist(synchronous: false)
    }

    private func pushSkipCloud() {
        guard skipCloudReady else { return }
        skipCloudUpdatedAt = Date().timeIntervalSince1970
        let ledger = SkipCloudLedger(
            skipPurchased: skipPurchased,
            skipGranted: skipGranted,
            skipGrantQuota: skipGrantQuota,
            loadMonthStamp: loadMonthStamp,
            updatedAt: skipCloudUpdatedAt
        )
        if let data = try? JSONEncoder().encode(ledger) {
            NSUbiquitousKeyValueStore.default.set(data, forKey: Self.cloudSkipLedgerKey)
            NSUbiquitousKeyValueStore.default.synchronize()
        }
        persist(synchronous: false)
    }
}
