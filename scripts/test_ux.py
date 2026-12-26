"""Behavioral regression checks for the camera UX changes."""
import unittest
import test_release_quality
from test_ticket_sync import journal_source
from test_release_quality import block, method, source


class InteractionChecks(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_failed_shot_returns_to_finder_without_exposure(self):
        camera = source("Camera/CameraView.swift")
        dialog = block(camera, "if let captureFailureMessage {")
        self.assertIn('confirmTitle: L("返回取景")', dialog)
        self.assertIn("confirm: dismissCaptureFailure", dialog)
        self.assertIn("cancel: dismissCaptureFailure", dialog)
        self.assertNotIn("pressShutter(", dialog)
        self.assertEqual(method(camera, "dismissCaptureFailure").strip(), "captureFailureMessage = nil")
        self.assertIn("!captureFailed", method(camera, "pressShutter"))
        finish = method(camera, "finishShutter")
        failure = finish[finish.index("let reason: String"):finish.index("Haptics.shared.failure()")]
        code = """
        import Foundation
        func L(_ key: String) -> String { key }
        struct Camera { var cameraDenied: Bool }
        struct First { var id: Int }
        struct Roll { var pendingExposure: First? }
        struct Model { var camera: Camera; var currentRoll: Roll? }
        func check(_ data: Data?, denied: Bool, first: First?, live: First?) -> String {
            let roll = Roll(pendingExposure: first)
            let model = Model(camera: Camera(cameraDenied: denied), currentRoll: Roll(pendingExposure: live))
            var captureFailureMessage: String?
            FAILURE
            let message = captureFailureMessage!
            DISMISS
            assert(captureFailureMessage == nil)
            return message
        }
        let first = First(id: 1)
        for data in [nil, Data(), Data([1])] {
            for denied in [true, false] {
                for live in [nil, first, First(id: 2)] {
                    let message = check(data, denied: denied, first: first, live: live)
                    assert(message.contains(live?.id == 1 ? "等待第二次曝光" : "无需过片"))
                    assert(message.contains(denied ? "允许使用相机" : data?.isEmpty == false ? "写入失败" : "未收到照片"))
                }
            }
        }
        assert(check(nil, denied: false, first: nil, live: nil).contains("无需过片"))
        print("failure states passed")
        """.replace("FAILURE", failure).replace("DISMISS", method(camera, "dismissCaptureFailure"))
        self.assertIn("failure states passed", self.swift(code))

    def test_deletion_distinguishes_legacy_records_and_partial_access(self):
        album = source("Album/AlbumView.swift")
        code = """
        struct Frame {
            var exported = false
            var exportedAssetIds = [String]()
            var exportedPairAssetIds = [String]()
        }
        struct Roll {
            let frames: [Frame]
            func hasUnverifiedExports(fullAccess: Bool) -> Bool { CHECK }
        }
        let single = Frame(exported: true, exportedAssetIds: ["saved"])
        let pair = Frame(exportedPairAssetIds: ["spread"])
        let legacy = Frame(exported: true)
        for full in [true, false] {
            assert(!Roll(frames: [Frame()]).hasUnverifiedExports(fullAccess: full))
            for saved in [single, pair] {
                assert(Roll(frames: [Frame(), saved]).hasUnverifiedExports(fullAccess: full) == !full)
            }
            assert(Roll(frames: [legacy, pair]).hasUnverifiedExports(fullAccess: full))
            assert(Roll(frames: [Frame(exported: true, exportedAssetIds: [""])]).hasUnverifiedExports(fullAccess: full))
        }
        print("delete review passed")
        """.replace("CHECK", method(album, "hasUnverifiedExports"))
        self.assertIn("delete review passed", self.swift(code))
        dialog = block(album, "if let roll = pendingDelete")
        self.assertIn("authorizationStatus(for: .readWrite) == .authorized", dialog)
        self.assertNotIn("requestAuthorization", dialog)
        choice = method(album, "deletionAlternative")
        self.assertLess(choice.index("confirm.exportFirst"), choice.index("confirm.archiveFirst"))
        self.assertIn("!roll.isTutorial", choice)
        self.assertNotIn("deleteAlbumRoll", choice)
        code = """
        func L(_ key: String) -> String { key }
        struct Roll { var isTutorial: Bool }
        struct ExportBatch {}
        final class Review {
            var pendingDelete: Roll? = Roll(isTutorial: false)
            var batch: ExportBatch?
            var archiveRoll: Roll?
            func alternative(for roll: Roll, remaining: ExportBatch?, unverified: Bool)
                -> (String, String, () -> Void)? { CHOICE }
        }
        for tutorial in [true, false] {
            for missing in [true, false] {
                for unverified in [true, false] {
                    let view = Review()
                    let option = view.alternative(for: Roll(isTutorial: tutorial),
                        remaining: missing ? ExportBatch() : nil, unverified: unverified)
                    option?.2()
                    assert((view.batch != nil) == missing)
                    assert((view.archiveRoll != nil) == (!missing && unverified && !tutorial))
                    assert((view.pendingDelete == nil) == (option != nil))
                }
            }
        }
        print("archive handoff passed")
        """.replace("CHOICE", choice.replace("pendingDelete =", "self.pendingDelete =")
                    .replace("batch =", "self.batch =").replace("archiveRoll =", "self.archiveRoll ="))
        self.assertIn("archive handoff passed", self.swift(code))

    def test_store_notices_are_visible_before_purchase(self):
        store = source("Store/PaywallView.swift")
        self.assertIn("!offer.plans.isEmpty || model.stereoOffer", method(store, "display"))
        self.assertIn("notice: paperNotice", block(store, "private var paperPack:"))
        balance = block(store, "private var balance:")
        self.assertIn("model.stereoUsed", balance)
        self.assertIn("store.paperBalance", balance)
        self.assertNotIn("model.paperLeft", balance)
        self.assertIn("共可用", source("Album/StereoPrinter.swift"))
        notice = block(store, "private var paperNotice:")
        for key in ("paperCloudIssue", "paperCloudAvailable", "iCloud", "恢复购买"):
            self.assertIn(key, notice)
        self.assertIn("iCloud", method(store, "options"))
        self.assertIn("iCloud", block(store, "struct TicketPurchaseButton:"))
        card = method(store, "addOnCard")
        self.assertIn("Label(notice", card)
        self.assertIn("ViewThatFits(in: .horizontal)", card)
        self.assertIn("store.purchasing || pending", card)

    def test_cloud_month_change_resets_local_usage_once(self):
        app = source("AppModel.swift")
        code = """
        import Foundation
        struct SkipCloudLedger { LEDGER }
        final class Model {
            var ticketReceipts: [String:Int] = [:]
            var membership: Model { self }
            func restoreTicketReceipts(_ receipts:[String:Int]) {}
            var loadMonthStamp = "old"
            var loadsThisMonth = 3, stereoUsed = 5, skipPurchased = 4
            var skipGranted = 6, skipGrantQuota = 6
            func persist(synchronous: Bool) {}
            @discardableResult func resetMonthlyUsageIfNeeded(_ stamp: String) -> Bool { RESET }
            func mergeSkipLedger(_ ledger: SkipCloudLedger, current: String) { MERGE }
        }
        do {
            let model = Model()
            var incoming = SkipCloudLedger(skipPurchased: 2, skipGranted: 0, skipGrantQuota: 1,
                                           loadMonthStamp: "new", updatedAt: 2)
            model.mergeSkipLedger(incoming, current: "new")
            assert(model.loadMonthStamp == "new" && model.loadsThisMonth == 0 && model.stereoUsed == 0)
            assert(model.skipGranted == 0 && model.skipGrantQuota == 1)
            assert(model.skipPurchased == 2)
            model.loadsThisMonth = 1
            model.stereoUsed = 2
            incoming.updatedAt = 4
            model.mergeSkipLedger(incoming, current: "new")
            assert(model.loadsThisMonth == 1 && model.stereoUsed == 2)
            incoming.loadMonthStamp = "old"
            incoming.skipGranted = 5
            incoming.updatedAt = 5
            model.mergeSkipLedger(incoming, current: "new")
            assert(model.skipGranted == 0 && model.loadMonthStamp == "new")
        }
        print("cloud rollover passed")
        """.replace("LEDGER", block(source("Models.swift"), "struct SkipCloudLedger:")).replace(
            "RESET", method(app, "resetMonthlyUsageIfNeeded")).replace("MERGE", method(app, "mergeSkipLedger"))
        self.assertIn("cloud rollover passed", self.swift(code))

    def test_delayed_notification_permission_and_clock_bounds(self):
        text = source("Develop/DevelopNotify.swift")
        code = """
        import Foundation
        struct DevelopNotificationQueue { QUEUE }
        func waitClock(_ remaining: TimeInterval) -> String { CLOCK }
        var queue = DevelopNotificationQueue()
        let a = UUID(), b = UUID()
        let original = queue.begin(a), other = queue.begin(b), rushed = queue.begin(a)
        assert(!queue.finish(a, token: original))
        assert(queue.finish(a, token: rushed))
        assert(!queue.finish(a, token: rushed))
        queue.cancel(b)
        assert(!queue.finish(b, token: other))
        assert(waitClock(59.2) == "01:00" && waitClock(-4) == "00:00")
        assert(waitClock(.infinity) == "--:--" && waitClock(1e80) == "--:--")
        print("notification order passed")
        """.replace("QUEUE", block(text, "struct DevelopNotificationQueue ")).replace(
            "CLOCK", method(text, "waitClock"))
        self.assertIn("notification order passed", self.swift(code))

    def test_pending_requests_resolve_independently(self):
        text = source("Store/Entitlements.swift")
        code = """
        final class Store {
            enum Notice { case pending(String), failure }
            var pendingProducts: Set<String> = ["paper", "tickets"]
            var note = "waiting"
            var notice = Notice.pending("tickets")
            func isPending(_ id: String) -> Bool { CHECK }
            func resolvePending(_ id: String) -> Bool { RESOLVE }
        }
        let store = Store()
        assert(store.resolvePending("paper"))
        assert(!store.isPending("paper") && store.isPending("tickets"))
        assert(!store.resolvePending("paper") && store.note == "waiting")
        assert(store.resolvePending("tickets") && store.note.isEmpty)
        print("independent pending requests")
        """.replace("CHECK", method(text, "isPending")).replace("RESOLVE", method(text, "resolvePending"))
        self.assertIn("independent pending requests", self.swift(code))

    def test_membership_recommendations_cover_selected_roll_and_monthly_quota(self):
        code = """
        import Foundation
        enum MembershipTier { case free, yearly, lifetime }
        enum AppConst {
            static let capacities = [12, 24, 36, 54, 72]
            static func monthlyLimit(_ tier: MembershipTier) -> Int? { LIMIT }
            static func allowedCapacities(_ tier: MembershipTier) -> [Int] { LENGTHS }
        }
        struct MembershipOffer { OFFER }
        for frames in [24, 36] {
            let offer = MembershipOffer(current: .free, requested: frames, used: 3)
            assert(offer.plans == [.yearly, .lifetime])
            assert(offer.remaining(.yearly) == 6)
            assert(offer.remaining(.lifetime) == nil)
        }
        for frames in [54, 72] {
            for tier in [MembershipTier.free, .yearly] {
                assert(MembershipOffer(current: tier, requested: frames, used: 0).plans == [.lifetime])
            }
        }
        let expired = MembershipOffer(current: .free, requested: nil, used: 10)
        assert(expired.plans == [.lifetime] && expired.remaining(.yearly) == 0)
        assert(MembershipOffer(current: .yearly, requested: nil, used: 6).plans == [.lifetime])
        assert(MembershipOffer(current: .lifetime, requested: nil, used: 40).plans.isEmpty)
        print("membership choices passed")
        """.replace("LIMIT", method(source("Models.swift"), "monthlyLimit")).replace(
            "LENGTHS", method(source("Models.swift"), "allowedCapacities")).replace(
            "OFFER", block(source("Store/PaywallView.swift"), "struct MembershipOffer "))
        self.assertIn("membership choices passed", self.swift(code))

    def test_upgrade_tops_up_only_the_difference_after_spending_tickets(self):
        code = journal_source() + """
        enum MembershipTier { case free, yearly, lifetime }
        enum AppConst {
            static func monthlySkipGrant(_ tier: MembershipTier) -> Int { GRANTS }
        }
        struct Balance {
            var ticketJournal = TicketJournal(), loadMonthStamp = "2026-12"
            var tier: MembershipTier = .free
            var waitingForFirstUnlock = true
            var skipGranted = 0, skipGrantQuota = 0
            func persistSoon() {}
            func pushSkipCloud() {}
            mutating func syncSkipGrant() { SYNC }
        }
        var user = Balance()
        user.syncSkipGrant()
        assert(user.skipGranted == 0 && user.skipGrantQuota == 0)
        user.waitingForFirstUnlock = false
        user.syncSkipGrant()
        assert(user.skipGranted == 1)
        user.skipGranted -= 1
        user.tier = .yearly
        user.syncSkipGrant()
        user.syncSkipGrant()
        assert(user.skipGranted == 2)
        user.tier = .lifetime
        user.syncSkipGrant()
        assert(user.skipGranted == 5)
        user.tier = .free
        user.syncSkipGrant()
        user.tier = .lifetime
        user.syncSkipGrant()
        assert(user.skipGranted == 5)
        print("grant accounting passed")
        """.replace("GRANTS", method(source("Models.swift"), "monthlySkipGrant")).replace(
            "SYNC", method(source("AppModel.swift"), "syncSkipGrant"))
        self.assertIn("grant accounting passed", self.swift(code))

    def test_only_new_ticket_transactions_report_a_grant(self):
        entitlements = source("Store/Entitlements.swift")
        code = journal_source() + """
        final class Ledger {
            var ticketJournal = TicketJournal()
            var ticketReceipts: [String: Int] = [:]
            var skipCloudUpdatedAt = 0.0
            var skipRevokedIds: [String] = []
            var skipTxCounts: [String: Int] = [:]
            var onSkipPackGranted: ((String, Int) -> Bool)?
            var skipPurchased = 0, lastPersistenceFailed = false, pushes = 0
            func persistSkipTx() {}
            func persistNow() {}
            func pushSkipCloud() { pushes += 1 }
            func addSkipTickets(_ count: Int, transaction: String? = nil) -> Bool { ADD }
            func restoreTicketReceipts(_ receipts: [String: Int]) { RESTORE }
            func grantSkip(_ id: String, count: Int, emit: Bool) -> Int? { GRANT }
            func revokeSkip(_ id: String) -> Int? { REVOKE }
        }
        let ledger = Ledger()
        assert(ledger.grantSkip("new", count: 3, emit: true) == nil)
        ledger.onSkipPackGranted = { ledger.addSkipTickets($1, transaction: $0) }
        ledger.lastPersistenceFailed = true
        assert(ledger.grantSkip("new", count: 3, emit: true) == nil)
        assert(ledger.skipPurchased == 0 && ledger.skipTxCounts.isEmpty && ledger.pushes == 0)
        assert(ledger.ticketJournal.parts.isEmpty)
        ledger.lastPersistenceFailed = false
        assert(ledger.grantSkip("history", count: 3, emit: false) == 0)
        assert(ledger.grantSkip("history", count: 3, emit: true) == 0)
        assert(ledger.grantSkip("new", count: 3, emit: true) == 3)
        assert(ledger.grantSkip("new", count: 3, emit: true) == 0)
        assert(ledger.skipPurchased == 3 && ledger.pushes == 1)
        // Exit after the balance is committed but before the defaults mirror.
        ledger.skipTxCounts = [:]
        ledger.restoreTicketReceipts(ledger.ticketReceipts)
        assert(ledger.grantSkip("new", count: 3, emit: true) == 0)
        assert(ledger.skipPurchased == 3 && ledger.pushes == 1)
        ledger.lastPersistenceFailed = true
        assert(ledger.revokeSkip("new") == nil)
        assert(ledger.skipPurchased == 3 && ledger.pushes == 1 && ledger.skipRevokedIds.isEmpty)
        ledger.lastPersistenceFailed = false
        assert(ledger.revokeSkip("new") == 0)
        assert(ledger.revokeSkip("new") == 0)
        assert(ledger.grantSkip("new", count: 3, emit: true) == 0)
        assert(ledger.skipPurchased == 0 && ledger.pushes == 2)
        ledger.skipPurchased = 5
        ledger.skipRevokedIds = []
        ledger.skipTxCounts = ["new":3]
        ledger.restoreTicketReceipts(ledger.ticketReceipts)
        assert(ledger.revokeSkip("new") == 0 && ledger.skipPurchased == 5)
        assert(ledger.grantSkip("new", count: 3, emit: true) == 0 && ledger.skipPurchased == 5)
        print("ticket accounting passed")
        """.replace("GRANT", method(entitlements, "grantSkip")).replace(
            "REVOKE", method(entitlements, "revokeSkip")).replace(
            "ADD", method(source("AppModel.swift"), "addSkipTickets")).replace(
            "RESTORE", method(entitlements, "restoreTicketReceipts"))
        self.assertIn("ticket accounting passed", self.swift(code))

    def test_shutter_ignores_jitter_and_diagonal_drags(self):
        policy = block(source("Camera/WinderView.swift"), "enum ShutterGesture ")
        code = """
        import Foundation
        enum ShutterGesture { POLICY }
        for dx: CGFloat in [-12, 0, 12] {
            for dy: CGFloat in [-15, -8, 0, 8, 15] {
                assert(!ShutterGesture.adjustsExposure(dx: dx, dy: dy))
            }
        }
        assert(ShutterGesture.adjustsExposure(dx: 0, dy: 16))
        assert(ShutterGesture.adjustsExposure(dx: 5, dy: -24))
        assert(!ShutterGesture.adjustsExposure(dx: 24, dy: 24))
        assert(!ShutterGesture.adjustsExposure(dx: -32, dy: -20))
        assert(!ShutterGesture.adjustsExposure(dx: 40, dy: 0))
        print("gesture classification passed")
        """.replace("POLICY", policy)
        self.assertIn("gesture classification passed", self.swift(code))

    def test_reexport_can_save_a_copy_without_losing_tracking(self):
        body = method(source("AppModel.swift"), "exportJPEGPayload")
        code = """
        import Foundation
        enum PhotoExport {
            enum Outcome { case failed, noPrints, saved(Int, [String]) }
            static func saveJPEGs(_ data: [Data]) async -> Outcome { .saved(1, ["new-copy"]) }
        }
        struct Frame { let id: UUID; let exported: Bool }
        final class Model {
            var frames: [Frame] = []
            var exportBusy = false
            var exportedIDs: [UUID] = []
            enum PrintIssue { case missingIdentifier, checkpoint }
            var lastPersistenceFailed = false
            var tracking = [String]()
            var commits = 0
            func persistNow() { commits += 1 }
            func beginExport() async -> Bool { exportBusy = true; return true }
            func liveFrame(rollId: UUID, frameId: UUID) -> Frame? { frames.first { $0.id == frameId } }
            func isPairDumped(_ frames: [Frame]) -> Bool { frames.allSatisfy(\\.exported) }
            func markExported(rollId: UUID, frameIds: [UUID], assetId: String?, asPair: Bool) {
                exportedIDs = frameIds
                if let assetId { tracking.append(assetId) }
            }
            func exportJPEGPayload(_ data: Data, rollId: UUID, frameIds: [UUID],
                                   asPair: Bool = false, copy: Bool = false,
                                   issue: ((PrintIssue) -> Void)? = nil) async -> PhotoExport.Outcome { BODY }
        }
        let model = Model()
        let roll = UUID(), first = UUID(), second = UUID()
        model.frames = [Frame(id: first, exported: true), Frame(id: second, exported: true)]
        let old = await model.exportJPEGPayload(Data([1]), rollId: roll, frameIds: [first])
        if case .noPrints = old {} else { fatalError() }
        assert(model.tracking.isEmpty && !model.exportBusy && model.commits == 0)
        let copy = await model.exportJPEGPayload(Data([1]), rollId: roll, frameIds: [first, second],
                                               asPair: true, copy: true)
        if case .saved = copy {} else { fatalError() }
        assert(model.exportedIDs == [first, second] && model.tracking == ["new-copy"])
        assert(!model.exportBusy)
        let missing = await model.exportJPEGPayload(Data([1]), rollId: roll, frameIds: [UUID()], copy: true)
        if case .failed = missing {} else { fatalError() }
        assert(model.tracking.count == 1 && !model.exportBusy && model.commits == 1)
        model.lastPersistenceFailed = true
        var issue: Model.PrintIssue?
        let recorded = await model.exportJPEGPayload(Data([2]), rollId: roll, frameIds: [first],
                                                     copy: true, issue: { issue = $0 })
        if case .saved = recorded {} else { fatalError() }
        assert(issue == .checkpoint && model.commits == 2)
        print("repeat export passed")
        """.replace("BODY", body)
        self.assertIn("repeat export passed", self.swift(code))

    def test_soundboard_full_roll_and_rapid_controls(self):
        # Execute the app's selection, gain, scheduling and mute logic without
        # touching the Mac audio session or requiring a camera.
        swift = source("Feel/Soundboard.swift").replace("import AVFoundation", "")
        swift = swift.replace("Bundle.main.url", "Assets.url")
        swift = swift.replace("ProcessInfo.processInfo.systemUptime", "Assets.now")
        code = """
        import Foundation
        enum Assets {
            static var now = 120.0
            static func url(forResource name: String, withExtension ext: String) -> URL? {
                URL(fileURLWithPath: "/" + name + "." + ext)
            }
        }
        final class Haptics {
            static let shared = Haptics()
            func tooth(speed: CGFloat, load: CGFloat) {}
        }
        enum Setting { case ambient, mixWithOthers, `default` }
        final class AVAudioSession {
            static func sharedInstance() -> AVAudioSession { AVAudioSession() }
            func setCategory(_ category: Setting, mode: Setting, options: [Setting]) throws {}
            func setActive(_ active: Bool) throws {}
        }
        final class AVAudioPlayer {
            static var events: [(String, Double)] = []
            let name: String
            var volume: Float = 0, rate: Float = 1
            var enableRate = false, isPlaying = false
            var numberOfLoops = 0
            var currentTime = 0.0, deviceCurrentTime = 42.0, duration = 20.0
            init(contentsOf url: URL) throws { name = url.deletingPathExtension().lastPathComponent }
            func prepareToPlay() {}
            func play(atTime time: Double = 0) {
                isPlaying = true
                Self.events.append((name,time))
            }
            func stop() { isPlaying = false }
            func setVolume(_ v: Float, fadeDuration: Double) { volume = v }
        }
        BOARD
        let board = Soundboard()
        for cue in ["release", "shutter", "wind", "tick"] {
            var last = ""
            for _ in 0..<72 {
                board.play(cue, delay: 0.022)
                let (take,time) = AVAudioPlayer.events.last!
                precondition(take.hasPrefix(cue) && take != last && time == 42.022)
                last = take
            }
        }
        board.play("dial")
        board.play("lever")
        for _ in 0..<10 { board.play("turn") }
        precondition(AVAudioPlayer.events.count == 289)
        board.followRewind(speed: 5, load: 0.3)
        board.fadeOut("rewind")
        board.followRewind(speed: 8, load: 0.7)
        precondition(AVAudioPlayer.events.count == 290)
        board.ambientEnabled = false
        board.play("water")
        board.play("pour")
        board.enabled = false
        board.play("release")
        board.enabled = true
        board.active = false
        board.play("wind")
        precondition(AVAudioPlayer.events.count == 290)
        board.active = true
        Assets.now += 1
        board.play("dial")
        board.play("turn")
        board.play("water")
        precondition(AVAudioPlayer.events.count == 292)
        board.ambientEnabled = true
        board.play("water")
        precondition(AVAudioPlayer.events.last?.0 == "water")
        print("full roll passed")
        """.replace("BOARD", swift)
        self.assertIn("full roll passed", self.swift(code))

    def test_disabling_audio_stops_running_loops(self):
        text = source("Feel/Soundboard.swift")
        declarations = "\n".join(line for line in text.splitlines()
                                 if line.strip().startswith(("var enabled =", "var active =", "var ambientEnabled =")))
        code = """
        import Foundation
        final class Player {
            var stops = 0
            var currentTime = 4.0
            func stop() { stops += 1 }
        }
        final class Sound {
            DECLARATIONS
            var players = ["water": Player(), "rewind": Player(), "shutter": Player(),
                           "tick": Player(), "tick9": Player(), "pour": Player(), "paper3": Player()]
            var decay: Task<Void, Never>?
            var fades: [String: Task<Void, Never>] = [:]
            func stop(_ name: String) { STOP }
            func silence() { SILENCE }
        }
        let sound = Sound()
        sound.ambientEnabled = false
        assert(sound.players["water"]!.stops == 1 && sound.players["rewind"]!.stops == 0)
        sound.enabled = false
        assert(sound.players["rewind"]!.stops == 1 && sound.players["water"]!.currentTime == 0)
        assert(sound.players["pour"]!.stops == 2)
        assert(["tick", "tick9", "paper3"].allSatisfy { sound.players[$0]!.stops == 1 })
        sound.active = false
        assert(sound.players.values.allSatisfy { $0.stops >= 2 })
        print("audio lifecycle passed")
        """.replace("DECLARATIONS", declarations).replace(
            "STOP", method(text, "stop")).replace("SILENCE", method(text, "silence"))
        self.assertIn("audio lifecycle passed", self.swift(code))


if __name__ == "__main__":
    unittest.main()
