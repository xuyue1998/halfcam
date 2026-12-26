"""Mark II interactions. Run real Swift logic without an iOS camera or a user's photo library."""

import json
import plistlib
import re
import shutil
import unittest

import test_release_quality
from test_ticket_sync import journal_source
from test_release_quality import block, method, source


@unittest.skipUnless(shutil.which("swift"), "Swift required")
class MarkIINativeRegressions(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_pickup_selection_order_and_fallback(self):
        logic = block(source("Album/PickupReview.swift"), "enum PickupPreferences")
        code = """
        import Foundation
        struct Frame { let id = UUID() }
        struct Roll { let id = UUID(); let frames: [Frame] }
        enum PickupPreferences { LOGIC }
        for count in 0...80 {
         let roll = Roll(frames: (0..<count).map { _ in Frame() })
         let ids = roll.frames.map(\.id)
         let standard = PickupPreferences.selection(roll)
         precondition(standard.count == min(count,3) && Set(standard).count == standard.count)
         guard count >= 3 else {continue}
         precondition(standard == [ids[0],ids[(count-1)/2],ids[count-1]])
         let key = PickupPreferences.key(roll.id)
         for values in [[ids[0],ids[0]],[UUID()],ids+[UUID()]] {
           UserDefaults.standard.set(values.map(\.uuidString),forKey:key)
           precondition(PickupPreferences.selection(roll) == standard)
         }
         UserDefaults.standard.set([ids[count-1],ids[0]].map(\.uuidString),forKey:key)
         precondition(PickupPreferences.selection(roll) == [ids[count-1],ids[0]])
         PickupPreferences.clear(roll.id)
         precondition(PickupPreferences.selection(roll) == standard)
        }
        print("81 counts passed")
        """.replace("LOGIC", logic)
        self.assertIn("81 counts passed", self.swift(code))

    def test_ticket_pull_only_clicks_for_new_perforations(self):
        logic = block(source("Album/ExpressTicket.swift"), "struct TicketPull")
        self.swift("""
        import Foundation
        struct TicketPull { LOGIC }
        var pull = TicketPull()
        assert(pull.move(0.04, now: 0) == nil)
        let slow = pull.move(0.16, now: 1)!
        assert(pull.move(0.16, now: 2) == nil)
        assert(pull.move(0.07, now: 3) == nil)
        assert(pull.move(0.16, now: 4) == nil)
        assert(pull.move(0.32, now: 5) != nil)
        assert(pull.move(0.43, now: 5.01) == nil)
        assert(pull.move(0.80, now: 5.05)! > slow)
        assert(pull.move(1.2, now: 5.2) != nil && pull.progress == 1)
        assert(pull.move(1.2, now: 7) == nil)
        assert(TicketPull.front(0) == 0 && TicketPull.front(1) == 1)
        var last = 0.0
        for i in 0...1000 {
            let next = TicketPull.front(Double(i) / 1000)
            assert(next >= last && next <= 1)
            last = next
        }
        pull = TicketPull()
        assert(pull.move(0.2, now: 8) != nil)
        """.replace("LOGIC", logic))

    def test_rush_receipt_is_committed_exactly_once(self):
        model = source("AppModel.swift")
        code = journal_source() + """
        struct Roll {
            enum State { case waiting, ready }
            let id = UUID()
            var state = State.waiting
            var isTutorial = false
            var developReadyAt: Date? = Date().addingTimeInterval(1111.5)
            var expressSeconds: Int?
        }
        struct Run { var error: String? }
        enum DevelopNotify {
            static var cancellations = 0
            static func cancel(rollId: UUID) { cancellations += 1 }
        }
        enum DevelopLive { static func sync(rolls: [Roll]) async {} }
        final class UsageAnalytics {
            enum Event { case express_used }
            static let shared = UsageAnalytics()
            var count = 0
            func record(_ event: Event) { count += 1 }
        }
        final class Lab {
            var rolls = [Roll()]
            var developRuns = [UUID: Run]()
            var skipGranted = 1, skipPurchased = 1, pushes = 0, writes = 0
            var ticketJournal = TicketJournal(), loadMonthStamp = "2026-12"
            var skipTickets: Int { skipGranted + skipPurchased }
            var lastPersistenceFailed = false
            func persistNow() { writes += 1 }
            func pushSkipCloud() { pushes += 1 }
            LOGIC
        }
        let lab = Lab()
        let id = lab.rolls[0].id
        let deadline = lab.rolls[0].developReadyAt
        lab.rolls[0].isTutorial = true
        assert(lab.applySkipTicket(id) == .unavailable)
        lab.rolls[0].isTutorial = false
        lab.developRuns[id] = Run(error: "failed")
        assert(lab.applySkipTicket(id) == .unavailable)
        lab.developRuns[id] = nil
        lab.rolls[0].developReadyAt = Date()
        assert(lab.applySkipTicket(id) == .expired && lab.writes == 0)
        lab.rolls[0].developReadyAt = deadline
        lab.lastPersistenceFailed = true
        assert(lab.applySkipTicket(id) == .saveFailed)
        assert(lab.skipTickets == 2 && lab.rolls[0].expressSeconds == nil && lab.ticketJournal.parts.isEmpty)
        assert(lab.rolls[0].developReadyAt == deadline && lab.pushes == 0 && DevelopNotify.cancellations == 0)
        lab.lastPersistenceFailed = false
        assert(lab.applySkipTicket(id) == .applied)
        let saved = lab.rolls[0].expressSeconds
        assert(saved == Int(ceil(deadline!.timeIntervalSince(lab.rolls[0].developReadyAt!))))
        assert(lab.skipGranted == 0 && lab.skipPurchased == 1)
        assert(lab.applySkipTicket(id) == .expired && lab.rolls[0].expressSeconds == saved)
        assert(lab.pushes == 1 && lab.writes == 2 && DevelopNotify.cancellations == 1)
        lab.rolls.append(Roll())
        assert(lab.applySkipTicket(lab.rolls[1].id) == .applied && lab.skipTickets == 0)
        lab.rolls.append(Roll())
        assert(lab.applySkipTicket(lab.rolls[2].id) == .unavailable && lab.rolls[2].expressSeconds == nil)
        assert(UsageAnalytics.shared.count == 2)
        print("express passed")
        """.replace("LOGIC", model[model.index("enum ExpressResult"):model.index("func resumeRitual")])
        self.assertIn("express passed", self.swift(code))

    def test_selection_keeps_original_film_packaging(self):
        view = source("Camera/LoadRollView.swift")
        for marker in ("private struct CassetteRack:", "private var labels: some View"):
            self.assertNotIn("labeledCassette", block(view, marker))
        self.assertIn("labeledCassette", block(view, "struct LabelEditor:"))

    def test_chinese_plate_fonts_cover_localized_titles(self):
        root = test_release_quality.ROOT / "HalfCam"
        # Collect literal headers as well as settings subpages and the tutorial viewer.
        keys = {"体验卷"}
        for path in root.rglob("*.swift"):
            for line in path.read_text().splitlines():
                if any(name in line for name in ("MarkHeader(", "SheetHeader(", "TransferPage(", "MarkPlate(")):
                    keys.update(re.findall(r'L\("([^"]+)"\)', line.split(", close")[0].split(", back:")[0]))
        pages = block(source("Album/AlbumView.swift"), "private enum SectionPage:")
        keys.update(re.findall(r'L\("([^"]+)"\)', pages))
        self.assertTrue({"装入胶卷", "取件袋", "机身设置", "声音与触感", "四目立体冲印", "备份与迁移"} <= keys)
        registered = plistlib.loads((root / "AppInfo.plist").read_bytes())["UIAppFonts"]
        strings = json.loads(source("Localizable.xcstrings"))["strings"]
        code = """
        import Foundation
        import CoreText
        func check(_ path: String, _ text: String) {
            let provider = CGDataProvider(url: URL(fileURLWithPath: path) as CFURL)!
            let font = CTFontCreateWithGraphicsFont(CGFont(provider)!, 20, nil, nil)
            let expected = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            precondition(CTFontCopyPostScriptName(font) as String == expected)
            let chars = CTFontCopyCharacterSet(font) as CharacterSet
            for scalar in text.unicodeScalars where !chars.contains(scalar) {
                print(path, scalar)
            }
        }
        """
        for language, face in (("zh-Hans", "ZhiMangXing"), ("zh-Hant", "ScriptTC")):
            path = test_release_quality.ROOT / "HalfCam/Resources/MarkII" / f"HalfCam{face}-Regular.ttf"
            self.assertIn("MarkII/" + path.name, registered)
            text = "".join(strings[key]["localizations"][language]["stringUnit"]["value"] for key in keys)
            code += f'check("{path}", "{text}")\n'
        self.assertEqual(self.swift(code), "")

    def test_contact_page_geometry_for_all_partial_and_full_rolls(self):
        code = """
        import Foundation
        import CoreGraphics
        struct ContactPage: Sendable { LAYOUT }
        assert(ContactPage.pages(count: 0).isEmpty)
        for n in 1...72 {
            let pages = ContactPage.pages(count: n)
            assert(pages.count == (n <= 36 ? 1 : 2))
            assert(pages.flatMap { $0.slots } == Array(0..<n))
            for page in pages {
                assert(page.slots.count <= 36 && page.slots.lowerBound.isMultiple(of: 2))
                assert(4 * ContactPage.width * page.height < 32 * 1024 * 1024)
                for slot in page.slots {
                    let rect = page.photo(slot)
                    assert(rect.minX > 0 && rect.maxX < ContactPage.width)
                    assert(rect.minY > 0 && rect.maxY < page.height)
                    assert(abs(rect.width / rect.height - 0.75) < 0.00001)
                }
            }
        }
        for n in [73,74] {
            let pages = ContactPage.pages(count: n)
            assert(pages.count == 2 && pages.flatMap { $0.slots } == Array(0..<n))
            assert(pages[1].slots.lowerBound.isMultiple(of: 2))
        }
        assert(ContactPage.pages(count: 54).map { $0.slots.count } == [30,24])
        assert(ContactPage.pages(count: 72).map { $0.slots.count } == [36,36])
        let roll = UUID()
        for page in ContactPage.pages(count: 74) {
            for slot in page.slots {
                let mark = page.pencilMark(slot, rollID: roll)
                assert(page.photo(slot).contains(mark.boundingBox))
                assert(mark.boundingBox.width > page.pitch * 0.85)
                assert(mark == page.pencilMark(slot, rollID: roll))
                assert(mark != page.pencilMark(slot, rollID: UUID()))
            }
        }
        print("contact passed")
        """.replace("LAYOUT", block(source("Album/ContactSheet.swift"), "struct ContactPage:"))
        self.assertIn("contact passed", self.swift(code))

    def test_shooting_offset_survives_restart_and_travel(self):
        code = """
        import Foundation
        struct Frame: Codable, Identifiable, Hashable { FRAME_BODY }
        enum HalfFrameDateBack { DATE_BACK }
        var frame = Frame(id: UUID(), index: 1, shotAt: Date(timeIntervalSince1970: 0),
                          fileName: "1", posFileName: nil, leakStrength: 0, leakAngle: 0, leakHue: 0, developed: false)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacy = try decoder.decode(Frame.self, from: encoder.encode(frame))
        assert(legacy.shotUTCOffset == nil && legacy.imprintZone == TimeZone.current)
        for (offset, expected) in [(-28800, "'69 12 31"), (28800, "'70 01 01")] {
            frame.shotUTCOffset = offset
            let restored = try decoder.decode(Frame.self, from: encoder.encode(frame))
            var params: [String: Any] = [:]
            HalfFrameDateBack.apply(to: &params, shotAt: restored.shotAt, timeZone: restored.imprintZone)
            assert(params["date_imprint_text"] as? String == expected)
        }
        print("travel passed")
        """.replace("FRAME_BODY", block(source("Models.swift"), "struct Frame:")).replace(
            "DATE_BACK", block(source("Film/SpektraEngine.swift"), "enum HalfFrameDateBack {"))
        self.assertIn("timeZone: frame.imprintZone", source("Film/SpektraEngine.swift"))
        self.assertIn("travel passed", self.swift(code))

    def test_pending_deletion_unlink_failure_retry_and_live_roll_exclusion(self):
        code = """
        import Foundation
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        struct ImageStore {
            static let shared = ImageStore()
            func purge(prefix: String) {}
        }
        struct Roll { let id = UUID() }
        struct Writer {
            func checkpointDeletion(_ ids: Set<UUID>, backup: URL) throws {}
        }
        final class Model {
            var pendingRollRemovals = Set<UUID>()
            var rolls = [Roll()]
            let indexWriter = Writer()
            let persistenceReadFailed = false
            func supportDir() -> URL { root }
            func rollDir(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }
            func persistSoon() {}
            func retryRollCleanup() { CLEAN }
        }
        let model = Model(), stale = UUID(), live = model.rolls[0].id, unrelated = UUID()
        for id in [stale, live, unrelated] {
            try Data([10]).write(to: model.rollDir(id))
        }
        model.pendingRollRemovals = [stale, live]
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        model.retryRollCleanup()
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        assert(model.pendingRollRemovals.contains(stale))
        model.retryRollCleanup()
        assert(!model.pendingRollRemovals.contains(stale) && !fm.fileExists(atPath: model.rollDir(stale).path))
        model.pendingRollRemovals = [stale]
        model.retryRollCleanup()
        assert(model.pendingRollRemovals.isEmpty)
        for id in [live, unrelated] { assert(fm.fileExists(atPath: model.rollDir(id).path)) }
        print("cleanup passed")
        """.replace("CLEAN", method(source("AppModel.swift"), "retryRollCleanup"))
        self.assertIn("cleanup passed", self.swift(code))

    def test_membership_assembly_layout(self):
        code = """
        import Foundation
        enum AssemblyLayout { LOGIC }
        for (w,h,pad,full): (CGFloat, CGFloat, Bool, Bool) in [(430,932,false,false), (466,678,false,false),
                               (669,951,false,true), (1180,820,true,true),
                               (390,820,true,true), (1024,1366,true,true)] {
            for size in [CGSize(width: w, height: h), CGSize(width: h, height: w)] {
                precondition(AssemblyLayout.fillsWindow(size, isPad: pad) == full)
            }
        }
        print("assembly layouts passed")
        """.replace("LOGIC", block(source("Store/PaywallView.swift"), "enum AssemblyLayout"))
        self.assertIn("assembly layouts passed", self.swift(code))

    def test_guide_preserves_shots_and_rolls_back_index_errors(self):
        app = source("AppModel.swift")
        script = """
        import Foundation
        struct ParkedCamera { var rollID: UUID? }
        final class UsageAnalytics {
            enum Event { case guide_pause, guide_exit }
            static let shared = UsageAnalytics()
            var events = [Event]()
            func record(_ event: Event) { events.append(event) }
        }
        struct Roll {
            enum State { case shooting, needsRewind, canDevelop, waiting, developing, ready }
            let id = UUID()
            var isTutorial = true
            var state: State = .shooting
        }
        final class Model {
            var rolls = [Roll()]
            var guideRollID, currentRollId, albumFocusID, ritualRollId: UUID?
            var hasCompletedOnboarding = false, tutorialMaskDismissed = false
            var guideMenu = false, guideIntroduction = false, showAlbum = false
            var showSettings = false, showDarkbox = false, showDarkroom = false
            var isCapturing = false, exportBusy = false, persistenceReadFailed = false
            var pendingLoadRoll = false, lastPersistenceFailed = false
            var parkedCamera: ParkedCamera?
            var cameraSnapshot: ParkedCamera { .init(rollID: currentRollId) }
            func restoreCamera(_ saved: ParkedCamera?) { currentRollId = saved?.rollID }
            func pauseRitual() { showDarkroom = false }
            func persistNow() {}
            var firstFormalRoll: Bool { FIRST }
            FLAGS
            EXIT
        }
        for fail in [false, true] {
            for skip in [false, true] {
                let m = Model(), formal = UUID()
                let lesson = m.rolls[0].id
                m.parkedCamera = .init(rollID: formal)
                m.guideRollID = lesson
                m.currentRollId = lesson
                m.lastPersistenceFailed = fail
                UsageAnalytics.shared.events.removeAll()
                if skip { m.skipGuide() } else { m.pauseGuide() }
                precondition(UsageAnalytics.shared.events == (fail ? [] : [skip ? .guide_exit : .guide_pause]))
                precondition(m.currentRollId == (fail ? lesson : formal))
                precondition(m.guideRollID == lesson && m.rolls.count == 1)
                precondition(m.isOnboarding == fail && m.guidePaused == (!fail && !skip))
                precondition(m.parkedCamera?.rollID == (fail ? formal : nil))
            }
            for prior in [false, true] {
                let m = Model(), formal = UUID()
                m.rolls[0].state = .ready
                if prior { m.parkedCamera = .init(rollID: formal) }
                m.guideRollID = m.rolls[0].id
                m.lastPersistenceFailed = fail
                m.showAlbum = true
                m.completeOnboarding(loadNext: true)
                precondition(m.pendingLoadRoll == (!prior && !fail))
                precondition(m.showAlbum == fail && m.isOnboarding == fail)
                precondition((m.guideRollID != nil) == fail)
                precondition(m.currentRollId == (prior && !fail ? formal : nil))
            }
        }
        print("guide state passed")
        """.replace("FIRST", block(app, "var firstFormalRoll:")).replace(
            "FLAGS", app[app.index("var isOnboarding:"):app.index("var tutorialInProgress:")] + "var tutorialInProgress: Bool {" + block(app, "var tutorialInProgress:") + "}").replace(
            "EXIT", app[app.index("private struct GuideSnapshot"):app.index("private func restoreCamera(")])
        self.assertIn("guide state passed", self.swift(script))

    def test_first_opening_waits_for_store_then_assembly_updates_and_guide(self):
        code = """
        enum CameraOpening: Equatable { OPENING }
        func step(checked: Bool = true, code: Bool = false, membership: Bool = false,
                  seen: Bool = false, updates: Bool = false) -> CameraOpening {
            .init(checked: checked, grant: code, showingMembership: membership,
                  seen: seen, showingUpdates: updates)
        }
        precondition(step(checked: false) == .checking)
        precondition(step(code: true) == .assembly)
        precondition(step(membership: true) == .assembly)
        precondition(step(code: true, updates: true) == .assembly)
        precondition(step() == .updates)
        precondition(step(seen: true, updates: true) == .updates)
        precondition(step(seen: true) == .camera)
        precondition(step(code: true, seen: true) == .assembly)
        print("opening passed")
        """.replace("OPENING", block(source("Camera/CameraView.swift"), "enum CameraOpening:"))
        self.assertIn("opening passed", self.swift(code))

    def test_membership_upgrade_replays_verified_transactions(self):
        store = source("Store/Entitlements.swift")
        code = """
        import Foundation
        enum Tier: String { case free, yearly, lifetime }
        typealias MembershipTier = Tier
        struct MembershipAssemblyGrant: Equatable { REDEMPTION }
        struct Tx {
            var id: UInt64 = 1
            var originalID: UInt64 = 1
            let productID: String
            var revocationDate: Date? = nil
            var isUpgraded = false
            var verified = true
        }
        enum Transaction {
            static var currentEntitlements: AsyncStream<Tx> { AsyncStream { stream in
                for tx in ledger { stream.yield(tx) }
                stream.finish()
            } }
            static var ledger = [Tx]()
        }
        final class Reader {
            static let yearlyId = "halfcam.yearly", lifetimeId = "halfcam.unlock"
            var hasYearlySubscription = false
            var storeTier = Tier.free
            var tier: Tier { storeTier }
            var purchasing = false, checkedMembership = false
            var assemblyGrant: MembershipAssemblyGrant?
            var pendingAssembly: MembershipAssemblyGrant? { PENDING }
            func didPresent(_ grant: MembershipAssemblyGrant) { PRESENTED }
            func check(_ tx: Tx) throws -> Tx {
                if !tx.verified { throw CocoaError(.fileReadCorruptFile) }
                return tx
            }
            func readEntitlements() async { READ }
        }
        let domain = "halfcam.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let reader = Reader()
        let year = Tx(productID: Reader.yearlyId), life = Tx(productID: Reader.lifetimeId)
        for (ledger, expected) in [([year], Tier.yearly), ([year,life], .lifetime), ([life], .lifetime),
                                  ([Tx(productID: Reader.lifetimeId, revocationDate: Date()), year], .yearly),
                                  ([Tx(productID: Reader.yearlyId, isUpgraded: true),
                                    Tx(productID: Reader.lifetimeId, verified: false)], .free), ([], .free)] {
            Transaction.ledger = ledger
            await reader.readEntitlements()
            precondition(reader.storeTier == expected)
            precondition(reader.pendingAssembly?.tier == (expected == .free ? nil : expected))
        }
        let y = Tx(id: 11, originalID: 10, productID: Reader.yearlyId)
        let l = Tx(id: 12, originalID: 12, productID: Reader.lifetimeId)
        defaults.set(true, forKey: "halfcam.redemption.shown.21")
        for tx in [Tx(id: 21, originalID: 20, productID: Reader.yearlyId),
                   Tx(id: 22, originalID: 20, productID: Reader.yearlyId),
                   Tx(id: 23, originalID: 21, productID: Reader.yearlyId),
                   Tx(productID: "paper")] {
            Transaction.ledger = [tx]
            await reader.readEntitlements()
            precondition(reader.pendingAssembly == nil)
        }
        Transaction.ledger = [y]
        await reader.readEntitlements()
        reader.purchasing = true
        precondition(reader.pendingAssembly == nil)
        reader.purchasing = false
        let first = reader.pendingAssembly!
        precondition(first.tier == .yearly && reader.checkedMembership)
        let restart = Reader()
        await restart.readEntitlements()
        precondition(restart.pendingAssembly == first)
        restart.didPresent(first)
        Transaction.ledger = [Tx(id: 13, originalID: 10, productID: Reader.yearlyId)]
        await reader.readEntitlements()
        precondition(reader.pendingAssembly == nil)
        Transaction.ledger = [y,l]
        await reader.readEntitlements()
        reader.didPresent(first)
        let upgrade = reader.pendingAssembly!
        precondition(upgrade.tier == .lifetime && upgrade.transactionID == 12)
        reader.didPresent(upgrade)
        await restart.readEntitlements()
        precondition(restart.pendingAssembly == nil)
        print("tier passed")
        """.replace("READ", method(store, "readEntitlements").replace(".standard", "defaults")).replace(
            "REDEMPTION", block(store, "struct MembershipAssemblyGrant:")).replace(
            "PENDING", block(store, "var pendingAssembly:").replace(".standard", "defaults")).replace(
            "PRESENTED", method(store, "didPresent").replace(".standard", "defaults"))
        self.assertIn("tier passed", self.swift(code))

    def test_disk_cleanup_preserves_photos_and_unrecoverable_previews(self):
        code = """
        import Foundation
        struct Frame {
            let index: Int
            let fileName: String
            let posFileName, thumbFileName: String?
            var developed = true
            struct Exposure { let fileName: String }
            var secondExposure: Exposure?
        }
        struct Roll {
            enum State { case ready, developing }
            let id = UUID()
            var state = State.ready
            let frames: [Frame]
            var capturedFrames: [Frame] { frames }
        }
        struct DevelopFiles {
            let directory: URL
            let ticket: UInt64
            func canRebuildPreview(from url: URL) -> Bool { (try? Data(contentsOf: url)) == Data([42]) }
        }
        struct LibraryStorage: Sendable { STORAGE }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        var roll = Roll(frames: [
            Frame(index: 1, fileName: "001.neg", posFileName: "001_pos.jpg", thumbFileName: "001_thm.jpg", secondExposure: .init(fileName: "mx.neg")),
            Frame(index: 2, fileName: "002.neg", posFileName: "002_pos.jpg", thumbFileName: "002_thm.jpg")
        ])
        let dir = root.appendingPathComponent("rolls").appendingPathComponent(roll.id.uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let keep = ["mx.neg", "001.neg", "001_pos.jpg", "002.neg", "002_thm.jpg", "002_thm.jpg.p360.jpg", "unknown.p360.jpg"]
        for file in keep + ["001_thm.jpg", "001_thm.jpg.p360.jpg"] {
            try Data([42]).write(to: dir.appendingPathComponent(file))
        }
        func measure(_ clear: Bool) -> LibraryStorage {
            LibraryStorage.measure(root: root, rolls: [roll], clear: clear)
        }
        roll.state = .developing
        precondition(measure(true).removed == 0)
        roll.state = .ready
        precondition(measure(false).total == 9)
        let result = measure(true)
        precondition(result.total == 7 && result.removed == 2 && result.previews == 2)
        precondition(result.originals == 3 && result.prints == 1 && measure(true).removed == 0)
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        precondition(Set(names) == Set(keep))
        print("storage passed")
        """.replace("STORAGE", block(source("AppModel.swift"), "struct LibraryStorage: Sendable {"))
        self.assertIn("storage passed", self.swift(code))

    def test_wheel_glint_and_alloy_follow_the_same_slot(self):
        code = """
        import Foundation
        struct WinderTooth { GEOMETRY }
        for n in [12, 18] {
            for index in 0..<n {
                let tooth = WinderTooth(index: index, teeth: n)
                for depth in 0...100 {
                    let level = CGFloat(depth) / 100
                    let polish = min(1, level * 1.35)
                    let shoulder = tooth.contact(0.18 + 0.82 * polish)
                    let lip = tooth.contact(max(0, (level - 0.16) / 0.84))
                    assert(lip.lowerBound >= shoulder.lowerBound)
                    assert(lip.upperBound == shoulder.upperBound)
                    assert(shoulder.upperBound < tooth.groove)
                    assert(shoulder.lowerBound > tooth.groove - tooth.pitch + 0.06)
                }
            }
        }
        var bins = Array(repeating: CGFloat(0), count: 18)
        WinderTooth.rub(at: -.pi / 2 - .pi / 18, travel: 1, radius: 1, into: &bins)
        assert(abs(bins[17] - 0.5) < 1e-6 && abs(bins[0] - 0.5) < 1e-6)
        WinderTooth.rub(at: -.pi / 2, travel: 1, radius: 0.32, into: &bins)
        assert(abs(bins.reduce(0,+) - 1.1) < 1e-6)
        for degrees in -360...360 {
            var contact = Array(repeating: CGFloat(0), count: 18)
            WinderTooth.rub(at: CGFloat(degrees) * .pi / 180, travel: 1, radius: 1, into: &contact)
            assert(abs(contact.reduce(0,+) - 1) < 1e-6 && contact.allSatisfy { $0 >= 0 })
        }
        print("registered")
        """.replace("GEOMETRY", block(source("Camera/WinderView.swift"), "struct WinderTooth {"))
        self.assertIn("registered", self.swift(code))

    def test_rewind_only_invalidates_camera_when_crossing_zero(self):
        code = """
        import Foundation
        import Observation
        @Observable final class FilmLink { LINK }
        let link = FilmLink()
        final class Counter: @unchecked Sendable { var changes = 0 }
        let gate = Counter(), dial = Counter()
        func observeGate() {
            withObservationTracking { _ = link.rewinding } onChange: { gate.changes += 1 }
        }
        observeGate()
        link.rewindProgress = 0.01
        precondition(link.rewinding && gate.changes == 1)
        observeGate()
        for step in 2...100 {
            withObservationTracking { _ = link.rewindProgress } onChange: { dial.changes += 1 }
            link.rewindProgress = CGFloat(step) / 100
            precondition(link.rewinding && gate.changes == 1 && dial.changes == step - 1)
        }
        link.rewindProgress = 0
        precondition(!link.rewinding && gate.changes == 2)
        observeGate()
        link.rewindProgress = 0
        precondition(gate.changes == 2)
        link.rewindProgress = 0.35
        link.rewindProgress = 0
        precondition(!link.rewinding && gate.changes == 3)
        print("rewind observation passed")
        """.replace("LINK", block(source("Camera/WinderView.swift"), "final class FilmLink {"))
        self.assertIn("rewind observation passed", self.swift(code))

    def test_dial_inertia_return_and_regrip(self):
        code = """
        import Foundation
        enum AppConst { static let advanceRadians = Double.pi * 2 }
        struct FilmDialMotion { MOTION }
        for capacity in [2, 12, 24, 36, 54, 72] {
            var previous = 0.0
            for frame in 0..<capacity {
                func rotation(_ p: CGFloat) -> Double {
                    FilmDialMotion.supplyDegrees(frames: frame, capacity: capacity, travel: p)
                }
                let turn = rotation(0) - rotation(1)
                precondition(turn > previous && turn < 180)
                precondition(rotation(0) > rotation(0.5) && rotation(0.5) > rotation(1))
                precondition(rotation(1) == FilmDialMotion.supplyDegrees(frames: frame + 1, capacity: capacity, travel: 0))
                previous = turn
            }
        }
        for hz in [60, 120] {
            let dt = 1 / CGFloat(hz)
            var crank = FilmDialMotion(rewind: true)
            var releases = 0
            for _ in 0..<hz {
                let before = crank.angle
                crank.drag(crank.limit * dt, dt: dt)
                if crank.releasedLeader(since: before) { releases += 1 }
            }
            precondition(releases == 1)
            var taut = FilmDialMotion(rewind: true, angle: 3, speed: 2)
            var loose = FilmDialMotion(rewind: true, angle: 5.8, speed: 2)
            taut.step(dt)
            loose.step(dt)
            precondition(loose.speed > taut.speed)
            var unloaded = FilmDialMotion(rewind: true)
            let start = unloaded.load
            unloaded.angle = unloaded.limit * 0.96
            precondition(unloaded.load < start * 0.15)
            var early = FilmDialMotion(rewind: false, tension: 0.19)
            var full = FilmDialMotion(rewind: false, tension: 1)
            early.drag(1, dt: 0.1)
            full.drag(1, dt: 0.1)
            precondition(early.angle == full.angle && early.load < full.load)
            early.release(paused: false)
            full.release(paused: false)
            for _ in 0..<(hz / 5) { early.step(dt); full.step(dt) }
            precondition(early.angle > full.angle)
            var wind = FilmDialMotion(rewind: false)
            wind.drag(.pi / 2, dt: 0.1)
            wind.drag(.pi / 2, dt: 0.1)
            wind.release(paused: true)
            wind.step(dt)
            precondition(wind.returning && wind.angle < .pi)
            wind.brake()
            let held = wind.angle
            wind.step(dt)
            precondition(!wind.returning && wind.angle == held)
            wind.release(paused: false)
            for _ in 0..<hz { wind.step(dt) }
            precondition(wind.angle == 0 && wind.speed == 0)
            wind.drag(-1, dt: dt)
            precondition(wind.angle == 0)
            wind.drag(1, dt: 0.03)
            wind.release(paused: false)
            for _ in 0..<hz {
                wind.step(dt)
                if wind.angle == wind.limit { break }
            }
            precondition(wind.angle == wind.limit)
            var spool = FilmDialMotion(rewind: true)
            spool.drag(1, dt: 0.25)
            spool.release(paused: true)
            spool.step(dt)
            precondition(spool.angle == 1 && !spool.returning)
            spool.drag(1, dt: 0.25)
            spool.release(paused: false)
            for _ in 0..<(2 * hz) { spool.step(dt) }
            precondition(spool.angle > 2 && spool.angle < spool.limit && spool.speed == 0)
        }
        func position(hz: Int, spring: Bool) -> CGFloat {
            var motion = FilmDialMotion(rewind: false, angle: 1, speed: spring ? 0 : 5, returning: spring)
            for _ in 0..<(hz / 5) { motion.step(1 / CGFloat(hz)) }
            return motion.angle
        }
        for spring in [false, true] {
            let reference = position(hz: 120, spring: spring)
            for hz in [30, 60] {
                precondition(abs(position(hz: hz, spring: spring) - reference) < 0.0001)
            }
        }
        let wheel = FilmDialMotion(rewind: false, angle: 1)
        var map = Array(repeating: CGFloat(0), count: 18)
        map[17] = 1
        precondition(wheel.pawlLoad(at: 1, wear: map) < wheel.load)
        precondition(wheel.pawlLoad(at: 2, wear: map) == wheel.load)
        precondition(wheel.pawlLoad(at: 1, wear: []) == wheel.load)
        // A 36-frame roll at three speeds. Track the same crossings as the offline mix.
        for frame in 0..<36 {
            let duration: CGFloat = [0.87, 0.65, 0.43][frame % 3]
            var turn = FilmDialMotion(rewind: false, speed: 2 * .pi / duration)
            var events: [CGFloat] = []
            for i in 1...18 {
                let before = turn.angle
                turn.angle = turn.limit * (CGFloat(i) + 0.000001) / 18
                let time = duration * CGFloat(i) / 18
                if let tooth = turn.crossing(from: before, teeth: 18), time - (events.last ?? -1) >= 0.032 {
                    precondition(tooth == i)
                    events.append(time)
                }
            }
            precondition(events.count == (frame % 3 == 2 ? 8 : 17))
            precondition(duration - events.last! >= 0.032)
            precondition(turn.impact >= 0 && turn.impact <= 1)
        }
        print("dials passed")
        """.replace("MOTION", block(source("Camera/WinderView.swift"), "struct FilmDialMotion {"))
        self.assertIn("dials passed", self.swift(code))

    def test_haptic_steps_skip_jitter_but_keep_zero_and_independent_controls(self):
        code = r"""
        import Foundation
        struct HapticSteps { STEPS }
        var dial = HapticSteps(), rack = HapticSteps()
        precondition(dial.accept(at: 1, interval: 0.042))
        precondition(!dial.accept(at: 1.01, interval: 0.042))
        precondition(rack.accept(at: 1.01, interval: 0.055))
        precondition(dial.accept(at: 1.02, interval: 0.042, priority: true))
        precondition(!dial.accept(at: 1.05, interval: 0.042))
        precondition(dial.accept(at: 1.07, interval: 0.042))
        precondition(!rack.accept(at: 1.06, interval: 0.055))
        precondition(rack.accept(at: 1.07, interval: 0.055))
        let positions: [Float] = [0, 0.01, 0.09, 0.10, 0.11, 0.23, 0.51, 1]
        precondition(positions.map(HapticSteps.focusBand) == [0, 0, 1, 1, 1, 2, 5, 10])
        print("steps passed")
        """.replace("STEPS", block(source("Feel/HapticEngine.swift"), "struct HapticSteps {"))
        self.assertIn("steps passed", self.swift(code))

    def test_winding_still_feels_each_tooth_when_sound_is_off(self):
        code = r"""
        import Foundation
        final class Haptics {
            static let shared = Haptics()
            var received: [CGFloat] = []
            func tooth(speed: CGFloat, load: CGFloat) { received.append(load) }
        }
        final class Soundboard {
            var active = true, enabled = false
            var lastToothAt: TimeInterval = 0
            var played = 0
            func play(_ name: String, rate: Float) { if enabled { played += 1 } }
            func tooth(speed: CGFloat, load: CGFloat) { TOOTH }
        }
        let sound = Soundboard()
        sound.tooth(speed: 3, load: 0.25)
        precondition(sound.played == 0 && Haptics.shared.received == [0.25])
        sound.active = false
        sound.lastToothAt = 0
        sound.tooth(speed: 4, load: 0.50)
        precondition(Haptics.shared.received == [0.25])
        print("mute passed")
        """.replace("TOOTH", method(source("Feel/Soundboard.swift"), "tooth"))
        self.assertIn("mute passed", self.swift(code))

    def test_pending_label_follows_stock_until_cleared_or_consumed(self):
        code = """
        import Foundation
        struct Roll { static func normalizedName(_ value: String) -> String? { NORMALIZE } }
        struct ShelfLabel: Codable, Equatable { SHELF }
        let suite = "test.shelf." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let a = UUID(), b = UUID()
        let ink = [Data([10, 30, 55, 70])]
        let first = ShelfLabel.save("a", id: a, name: "  冬天  ", ink: ink, defaults: store)
        let second = ShelfLabel.save("b", id: b, name: "Summer", ink: [], defaults: store)
        precondition(first?.name == "冬天" && first?.ink == ink && first?.id == a)
        precondition(second?.name == "Summer" && second?.id == b)
        let reopened = UserDefaults(suiteName: suite)!
        ShelfLabel.consume("a", id: b, defaults: reopened)
        precondition(ShelfLabel.restore("a", defaults: reopened) == first)
        ShelfLabel.consume("a", id: a, defaults: reopened)
        precondition(ShelfLabel.restore("a", defaults: reopened) == nil)
        precondition(ShelfLabel.restore("b", defaults: reopened) == second)
        let written = ShelfLabel.save("b", id: b, name: "", ink: ink, defaults: reopened)
        precondition(written?.ink == ink)
        _ = ShelfLabel.save("b", id: b, name: "  ", ink: [], defaults: reopened)
        precondition(ShelfLabel.restore("b", defaults: reopened) == nil)
        print("shelf passed")
        """.replace("NORMALIZE", block(source("Models.swift"), "static func normalizedName("))
        view = source("Camera/LoadRollView.swift")
        code = code.replace("SHELF", block(view, "struct ShelfLabel: Codable, Equatable {"))
        self.assertIn("shelf passed", self.swift(code))

    def test_tape_placement_stays_on_cassette(self):
        code = """
        import Foundation
        struct SeededRandom { RANDOM }
        struct CassetteTapePlacement: Equatable { PLACEMENT }
        var up = false, down = false, high = false, low = false
        for seed in UInt64(0)..<2048 {
            let placement = CassetteTapePlacement(seed: seed)
            precondition(placement == CassetteTapePlacement(seed: seed))
            up = up || placement.slope < -0.52
            down = down || placement.slope > 0.52
            high = high || placement.baseline < 415
            low = low || placement.baseline > 460
            var lastX: CGFloat = 0
            for i in 0...20 {
                let p = placement.point(CGFloat(i) / 20 - 0.5)
                precondition(p.x > lastX && p.x < 356)
                lastX = p.x
                let u = p.x / 178 - 1
                let y = placement.baseline + p.y - 33 * sqrt(1 - u*u)
                precondition(y > 125 && y + 356 / 3.3 < 605)
                precondition(p.y > -178 * 0.30 && p.y < 178 * 0.50)
            }
        }
        precondition(up && down && high && low)
        print("placement passed")
        """.replace("RANDOM", block(source("Models.swift"), "struct SeededRandom {"))
        code = code.replace("PLACEMENT", block(source("Camera/LoadRollView.swift"), "struct CassetteTapePlacement: Equatable {"))
        self.assertIn("placement passed", self.swift(code))

    def test_tape_tear_is_stable_at_different_scales(self):
        code = """
        import Foundation
        import CoreGraphics
        struct SeededRandom { RANDOM }
        struct TapeTear { TEAR }
        struct LabelDrawing { DRAWING }
        extension LabelDrawing { ON_TAPE }
        var drawing = LabelDrawing([])
        let size = CGSize(width: 360, height: 120)
        drawing.appendOnTape(CGPoint(x: 1, y: 60), in: size)
        precondition(drawing.visible.isEmpty)
        drawing.appendOnTape(CGPoint(x: 180, y: 60), in: size)
        drawing.appendOnTape(CGPoint(x: 359, y: 60), in: size)
        // The exact midpoint falls between two byte values after normalization.
        precondition(drawing.current.isEmpty && drawing.strokes.count == 1)
        precondition(drawing.strokes[0].count == 2 && drawing.strokes[0].allSatisfy { $0 == 127 || $0 == 128 })
        var expanded = LabelDrawing([])
        expanded.appendOnTape(CGPoint(x: 36, y: 12), in: size)
        precondition(!expanded.current.isEmpty)
        let pad = TapeTear.writingRect(size)
        precondition(pad.width > size.width * 0.85 && pad.height > size.height * 0.85)
        drawing.appendOnTape(CGPoint(x: pad.minX + pad.width/4, y: pad.minY + pad.height/4), in: size)
        drawing.finish()
        precondition(drawing.strokes.last == Data([64, 64]))
        func edge(_ seed: UInt64, _ height: CGFloat, inner: Bool = false, editing: Bool = false) -> [CGPoint] {
            let box = CGRect(x: 0, y: 0, width: 3 * height, height: height)
            let path = TapeTear(seed: seed, editing: editing).outline(box, inner: inner)
            var points: [CGPoint] = []
            path.applyWithBlock { element in
                guard element.pointee.type != .closeSubpath else { return }
                let p = element.pointee.points[0]
                points.append(CGPoint(x: p.x / height, y: p.y / height))
            }
            return points
        }
        for seed in UInt64(1)...256 {
            let a = edge(seed, 120), b = edge(seed, 53), inner = edge(seed, 120, inner: true)
            let editor = edge(seed, 120, inner: true, editing: true)
            precondition(a == edge(seed, 120) && a != edge(seed + 1, 120))
            precondition(a.count == b.count && a.count == inner.count)
            for j in a.indices {
                precondition(abs(a[j].x - b[j].x) < 0.00001 && abs(a[j].y - b[j].y) < 0.00001)
                precondition((0...3).contains(a[j].x) && (0...1).contains(a[j].y))
                precondition(abs(inner[j].x - 1.5) <= abs(a[j].x - 1.5))
                precondition(abs(editor[j].x - 1.5) > 3 * (0.5 - TapeTear.editorMargin))
                precondition(abs(inner[j].x - 1.5) >= 3 * (0.5 - TapeTear.margin))
            }
        }
        print("tape passed")
        """.replace("RANDOM", block(source("Models.swift"), "struct SeededRandom {"))
        code = code.replace("TEAR", block(source("Album/ContactPrint.swift"), "struct TapeTear {"))
        view = source("Camera/LoadRollView.swift")
        code = code.replace("DRAWING", block(view, "struct LabelDrawing {"))
        code = code.replace("ON_TAPE", block(view, "extension LabelDrawing {"))
        self.assertIn("tape passed", self.swift(code))

    def test_label_drawing_history_and_archive_limits(self):
        code = r"""
        import Foundation
        struct LabelDrawing { DRAWING }
        let pad = CGSize(width: 300, height: 100)
        let first = Data([0, 0, 255, 255])
        var drawing = LabelDrawing([first])
        drawing.append(CGPoint(x: -3, y: 110), in: pad)
        drawing.append(CGPoint(x: 0, y: 100), in: pad)
        assert(drawing.visible == [first, Data([0, 255])])
        drawing.finish()
        let saved = drawing.strokes
        drawing.clear()
        assert(drawing.strokes.isEmpty && drawing.canUndo)
        drawing.undo()
        assert(drawing.strokes == saved)
        drawing.undo()
        assert(drawing.strokes == [first])
        drawing.redo()
        assert(drawing.strokes == saved)
        drawing.redo()
        assert(drawing.strokes.isEmpty)
        drawing.undo()
        drawing.append(CGPoint(x: 0, y: 0), in: pad)
        drawing.finish()
        assert(!drawing.canRedo && drawing.strokes.last == Data([0, 0]))
        for existing in [Array(repeating: first, count: 128),
                         Array(repeating: Data(repeating: 1, count: 4096), count: 8)] {
            var full = LabelDrawing(existing)
            full.append(CGPoint(x: 0, y: 0), in: pad)
            full.finish()
            assert(full.full && full.strokes == existing)
            full.undo()
            assert(!full.full)
        }
        var large = LabelDrawing([])
        for i in 0..<2600 { large.append(CGPoint(x: CGFloat(i % 256), y: 10), in: pad) }
        large.finish()
        assert(large.strokes[0].count == 4096)
        print("label passed")
        """.replace("DRAWING", block(source("Camera/LoadRollView.swift"), "struct LabelDrawing {"))
        self.assertIn("label passed", self.swift(code))

    def test_cassette_rack_wrap_and_inertia(self):
        code = r"""
        import Foundation
        struct RackGeometry { RACK }
        let rack = RackGeometry(filmCount: 25, spread: false, position: 0)
        let visible = (0..<25).filter { abs(rack.distance($0) * rack.pitchFraction) < 0.5 }
        precondition(visible == [0, 1, 24])
        for (width, height, strip, spread) in [(335.0, 162.0, 80.0, false), (346, 212, 94, false),
                                               (396, 240, 108, false), (380, 248, 108, true),
                                               (524, 248, 108, true)] {
            let shelf = RackGeometry(filmCount: 25, spread: spread, position: 0)
            let selected = shelf.cassetteHeight(width: width, height: height)
            precondition(selected > 1.75 * strip && selected < height)
            precondition(shelf.pitchFraction < 0.5 && shelf.pitchFraction * 2 > 0.5)
        }
        precondition(rack.wrapped(-1) == 24 && rack.wrapped(25) == 0)
        precondition(rack.distance(24) == -1)
        precondition(rack.target(from: 0, end: 0.22, velocity: 20, idle: 0) == 0)
        precondition(rack.target(from: 0, end: -0.4, velocity: -5, idle: 0) == -1)
        precondition(rack.target(from: 0, end: -0.4, velocity: -5, idle: 0.08) == 0)
        precondition(rack.target(from: 0, end: 1.4, velocity: 80, idle: 0) == 3)
        for n in [4, 5, 6, 7, 25] {
            let shelf = RackGeometry(filmCount: n, spread: false, position: -0.35)
            for i in 0..<n {
                precondition(shelf.wrapped(shelf.position + shelf.distance(i)) == i)
            }
        }
        print("rack passed")
        """.replace("RACK", block(source("Camera/LoadRollView.swift"), "struct RackGeometry {"))
        self.assertIn("rack passed", self.swift(code))

    def test_viewfinder_grip_and_fold_geometry(self):
        code = r"""
        import Foundation
        import CoreGraphics
        struct EdgeInsets {
            var top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0
        }
        struct Region {
            enum Kind { case division }
            enum Options { case includeInactive }
            let frame: CGRect
        }
        struct GeometryProxy {
            let size: CGSize
            let safeAreaInsets: EdgeInsets
            let crease: CGRect?
            func reservedRegions(kind: Region.Kind, options: Region.Options) -> [Region] {
                crease.map { [Region(frame: $0)] } ?? []
            }
        }
        enum UIDevice {
            enum Idiom { case phone, pad }
            static var current = UIDeviceProxy()
            struct UIDeviceProxy { var userInterfaceIdiom = Idiom.phone }
        }
        struct MarkLayout: Equatable { LAYOUT }
        struct CameraLayout { CAMERA }
        assert(CameraLayout.macroLift(width: 343, stops: 5) == 0)
        assert(CameraLayout.macroLift(width: 342, stops: 5) == 48)
        assert(CameraLayout.macroLift(width: 300, stops: 3) == 0)
        assert(CameraLayout.macroLift(width: 388, stops: 7) == 48)
        let cases: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (375,667,0,0), (375,812,44,34), (393,852,59,34), (402,874,62,34),
            (430,932,59,34), (440,956,62,34),
            (466,678,57,28), (466,678,0,0), (890,626,26,20), (626,890,28,20),
            (1194,834,24,20), (834,1194,24,20), (320,568,20,0), (375,533,0,20)
        ]
        for (w,h,top,bottom) in cases {
            let size = CGSize(width: w, height: h - top - bottom)
            let insets = EdgeInsets(top: top, bottom: bottom)
            let camera = CameraLayout(GeometryProxy(size: size, safeAreaInsets: insets, crease: nil))
            if w == 466 || w == 626 || w == 890 {
                assert(camera.fixedLever)
                if !camera.layout.outer {
                    assert(camera.grip.height >= CameraLayout.keyColumnHeight * camera.gripScale)
                    assert(camera.meter.maxY <= camera.grip.minY + 0.001)
                }
            }
            assert(camera.topBarWidth >= 270 && camera.topBarWidth <= camera.deck.width)
            if !camera.layout.outer {
                let topOffset = camera.topBarWidth / 2 - 30
                let bottomOffset = (camera.grip.width / 2 - 44) * camera.gripScale
                assert(abs(camera.deck.midX - camera.grip.midX) < 0.001)
                assert(abs(topOffset - max(105, bottomOffset)) < 0.001)
                if w == 440 { assert(camera.deck.midX - topOffset == 60) }
            }
            if camera.layout.split {
                assert(abs(camera.topPlate.maxY - camera.deck.maxY) < 0.001)
                assert(camera.topPlate.minY <= camera.deck.midY - 30)
                assert(camera.topPlate.maxY >= camera.deck.midY + 30)
                assert(!camera.topPlate.intersects(camera.finder))
            } else {
                assert(camera.topPlate.height == 64)
            }
            assert(camera.topPlate.minY == (camera.layout.tall ? camera.deck.minY : -top))
            assert(camera.topPlate.midX == camera.deck.midX && camera.topPlate.width == camera.deck.width)
            assert(MarkLayout.header == 62)
            if !camera.layout.split {
                assert(camera.deck.minY == 0 && camera.deck.height == MarkLayout.header)
                if !camera.layout.outer {
                    assert(camera.grip.minX == 16 && camera.grip.maxX == w - 16)
                    assert(camera.grip.midX == w / 2)
                    assert(camera.grip.midY + 44 == size.height - 10)
                    assert(camera.grip.width >= 3 * 88)
                    let strip = CameraLayout.stripHeight(camera.meter.height)
                    let leverBottom = camera.meter.maxY - strip / 2 + 17
                    let mxCenter = camera.grip.minY + 22 + camera.mxFaceOffset!
                    let latchTop = camera.grip.maxY - 22 - 14
                    assert(abs((mxCenter - 14 - leverBottom) - (latchTop - mxCenter - 14)) < 0.001)
                    assert(abs(camera.mxFaceOffset!) + 14 <= 22)
                    // The manual lever shares the upper row with the 204 pt readout.
                    assert(!camera.fixedLever)
                    assert(camera.meter.minX + camera.keyInset + 88 + 204 <= w)
                    assert(camera.meter.width >= 5 * 44 + 4)
                }
            }
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01)
            let finder = camera.finder
            assert(abs(finder.width * 4 - finder.height * 3) < 0.001)
            assert(finder.width >= 160)
            if w == 430 || w == 440 {
                assert(finder.width == w - 42)
                assert(camera.meter.height >= 103)
                assert(camera.meter.minY >= finder.maxY + 18)
                assert(camera.meter.maxY == camera.grip.minY)
            }
            assert(camera.grip.height >= 88 && camera.grip.width >= 88)
            let frames = [finder.insetBy(dx: -9, dy: -9), camera.grip, camera.meter, camera.deck]
            for (i, frame) in frames.enumerated() {
                assert(bounds.contains(frame), "\(w) \(h) \(frame)")
                for other in frames.prefix(i) {
                    assert(!frame.insetBy(dx: 0.1, dy: 0.1).intersects(other), "\(w) \(h) \(frame) \(other)")
                }
            }
            if w == 626 {
                assert(camera.layout.desk && camera.deck.minY + top == h / 2)
                assert(camera.layout.upperPane + MarkLayout.header + 14 + top == h / 2)
                assert(camera.layout.lowerPane + 14 + bottom == h / 2)
            }
            if w == 890 {
                assert(camera.layout.compactSpread && camera.deck.minX == w / 2)
                assert(camera.grip.minX > w / 2 && finder.maxX < w / 2)
            }
            if w == 466 {
                assert(camera.layout.outer && camera.grip.minX > camera.finder.maxX)
            }
        }
        // A floating iPad window can have the same dimensions as a phone cover.
        UIDevice.current.userInterfaceIdiom = .pad
        func window(_ w: Int, _ h: Int) -> CameraLayout {
            CameraLayout(GeometryProxy(size: CGSize(width: w, height: h), safeAreaInsets: EdgeInsets(), crease: nil))
        }
        for w in stride(from: 320, through: 1380, by: 5) {
            for h in stride(from: 480, through: 1360, by: 5) {
                let c = window(w, h)
                assert(!c.layout.outer && c.finder.width >= 159.999, "\(w) x \(h)")
                let zoom: CGFloat = c.meter.height >= 120 && (c.fixedLever || c.meter.width >= 326) ? 1.16 : 1
                assert(c.meter.height >= 44 * zoom + 2 + CameraLayout.stripHeight(c.meter.height))
                assert(c.grip.height >= 94 && c.grip.maxY <= CGFloat(h) + 0.001)
                let rim = c.finder.insetBy(dx: -8.99, dy: -8.99)
                assert(!rim.intersects(c.deck) && !rim.intersects(c.meter))
                assert(!c.meter.insetBy(dx: 0.01, dy: 0.01).intersects(c.grip))
            }
        }
        for h in [720, 760, 774, 842, 1150] {
            assert(abs(window(719, h).finder.width - window(720, h).finder.width) < 1)
        }
        UIDevice.current.userInterfaceIdiom = .phone
        // Fold reports are in local coordinates, even with asymmetric safe areas.
        let horizontal = CGRect(x: 0, y: 390, width: 626, height: 20)
        let vertical = CGRect(x: 419, y: 0, width: 14, height: 590)
        let desk = CameraLayout(GeometryProxy(size: CGSize(width: 626, height: 842),
            safeAreaInsets: EdgeInsets(top: 28, bottom: 20), crease: horizontal))
        let flat = CameraLayout(GeometryProxy(size: CGSize(width: 866, height: 590),
            safeAreaInsets: EdgeInsets(leading: 24), crease: vertical))
        assert(desk.deck.minY == 400 && flat.deck.minX == 426)
        let cover = CGSize(width: 382, height: 644)
        assert(MarkLayout.coverInset(size: cover, insets: EdgeInsets(bottom: 34, trailing: 84)) == 84)
        assert(MarkLayout.coverInset(size: cover, insets: EdgeInsets(bottom: 34)) == 0)
        assert(MarkLayout.coverInset(size: CGSize(width: 824, height: 590),
                                     insets: EdgeInsets(trailing: 66)) == 0)
        print("geometry passed")
        """.replace("LAYOUT", block(source("Theme/MarkII.swift"), "struct MarkLayout:")).replace(
            "CAMERA", block(source("Camera/MarkIIControls.swift"), "struct CameraLayout {"))
        self.assertIn("geometry passed", self.swift(code))

    def test_page_selection_zoom_navigation_and_actual_frame_numbers(self):
        album = source("Album/AlbumView.swift")
        code = r"""
        import Foundation
        typealias Frame = Int
        func filmPairs(_ frames: [Frame]) -> LazyMapCollection<Range<Int>, [Frame]> { PAIRS }
        func filmRebate(_ index: Int) -> String { REBATE }
        struct AlbumCursor: Equatable { CURSOR }
        for n in 0...74 {
            let pairs = filmPairs(Array(0..<n))
            assert(pairs.count == (n + 1) / 2)
            var c = AlbumCursor(count: n, page: -1)
            assert(c.page == 0 && c.total == pairs.count)
            c.turn(-1)
            if n == 0 {
                c.zoom()
                assert(c.range.isEmpty && c.target == nil)
                continue
            }
            for i in pairs.indices {
                c.jump(i)
                assert(Array(c.range) == pairs[i] && c.target == nil)
                c.select(0)
                if pairs[i].count == 1 {
                    assert(c.selected == nil)
                } else {
                    assert(c.selected == i * 2)
                    c.select(0)
                    assert(c.selected == nil)
                    c.select(1)
                    assert(c.selected == i * 2 + 1)
                    c.zoom(0)
                    c.turn(1)
                    c.zoom()
                    assert(c.selected == i * 2 + 1)
                }
                let before = c
                c.jump(-1)
                c.jump(c.total)
                if i == 0 { c.turn(-1) }
                if i == c.total - 1 { c.turn(1) }
                assert(before == c)
                c.zoom()
                assert(c.index == pairs[i].last! && c.total == n)
                c.turn(1)
                if i == pairs.count - 1 {
                    assert(c.index == n - 1)
                    c.zoom()
                    assert(before == c)
                } else {
                    assert(c.target == 2 * i + 2 && c.page == i + 1)
                    c.zoom()
                    assert(c.target == nil)
                }
            }
            for (slot, pair) in pairs.enumerated() {
                assert(filmRebate(pair[0] + 1) == "\(slot + 1)")
                if pair.count == 2 { assert(filmRebate(pair[1] + 1) == "\(slot + 1)A") }
            }
        }
        print("cursor passed")
        """.replace("CURSOR", block(album, "struct AlbumCursor:")).replace(
            "PAIRS", method(album, "filmPairs")).replace("REBATE", method(album, "filmRebate"))
        self.assertIn("cursor passed", self.swift(code))

    def test_date_back_uses_half_frame_orientation_and_local_gregorian_digits(self):
        code = """
        import Foundation
        enum HalfFrameDateBack { DATE_BACK }
        let shot = Date(timeIntervalSince1970: 0)
        var params: [String: Any] = ["film_format_mm": 24]
        HalfFrameDateBack.apply(to: &params, shotAt: shot, timeZone: TimeZone(secondsFromGMT: 0)!)
        precondition(params["date_imprint_text"] as? String == "'70 01 01")
        precondition(params["overscan_format"] as? String == "135_half")
        precondition(params["overscan_active"] == nil)
        precondition(params["date_imprint_active"] as? Bool == true)
        precondition(params["date_imprint_placement"] as? String == "frame")
        precondition(params["date_imprint_corner"] as? String == "br")
        precondition(JSONSerialization.isValidJSONObject(params))
        HalfFrameDateBack.apply(to: &params, shotAt: shot, timeZone: TimeZone(secondsFromGMT: -28800)!)
        precondition(params["date_imprint_text"] as? String == "'69 12 31")
        print("date passed")
        """.replace("DATE_BACK", block(source("Film/SpektraEngine.swift"), "enum HalfFrameDateBack {"))
        self.assertIn("date passed", self.swift(code))

    def test_clip_light_table_pitch_pocket_clearance_and_pixel_budget(self):
        code = """
        import Foundation
        import CoreGraphics
        struct ClipMount { MOUNT }
        for n in Array(1...150) + [500, 1000, 36000] {
            let mount = ClipMount(count: n)
            let bounds = CGRect(origin: .zero, size: mount.size)
            assert(mount.canvas.width * mount.canvas.height <= 32 * 1024 * 1024)
            assert(mount.columns <= n && mount.rows * mount.columns >= n)
            if n == 7 { assert(mount.columns == 3 && mount.rows == 3) }
            if n == 36 { assert(mount.columns == 6 && mount.rows == 6) }
            if n <= 6 {
                assert(mount.columns == [1, 2, 3, 2, 3, 3][n - 1])
                assert(mount.rows == (n <= 3 ? 1 : 2))
            }
            for i in 0..<n {
                let box = mount.rect(i)
                assert(bounds.contains(box.insetBy(dx: -5, dy: -5)) && box.minY > ClipMount.top)
                assert(box.width * 300 == box.height * 190)
                assert(abs(ClipMount.tilt(i)) < 0.006)
                if i % mount.columns > 0 {
                    assert(mount.rect(i - 1).maxX + 4 < box.minX)
                } else {
                    if i > 0 { assert(mount.rect(i - 1).maxY + 4 < box.minY) }
                    let last = mount.rect(min(n, i + mount.columns) - 1)
                    assert(abs(box.minX + last.maxX - mount.size.width) < 0.001)
                }
            }
        }
        print("table passed")
        """.replace("MOUNT", block(source("Album/PhotoExport.swift"), "struct ClipMount "))
        self.assertIn("table passed", self.swift(code))

    def test_preview_and_print_share_geometry_and_pixel_budget(self):
        code = """
        import Foundation
        import CoreGraphics
        struct FilmGeometry { GEOMETRY }
        assert(FilmGeometry.holesPerFrame == 6)
        let die = FilmGeometry.perforationPath(center: 0, row: 19).boundingBox
        assert(die.midX == 0 && die.midY == 19 && die.width == 9.75 && die.height == 12)
        assert(die.maxY < FilmGeometry.rebate)
        for count in [1, 2, 4] {
            let centers = FilmGeometry.holeCenters(frames: count)
            assert(centers.count == 6 * count + 1)
            for boundary in 0...count {
                assert(centers.filter { $0 == CGFloat(boundary) * FilmGeometry.pitch }.count == 1)
            }
            for (a, b) in zip(centers, centers.dropFirst()) {
                assert(abs(b - a - FilmGeometry.holeSpacing) < 0.0001)
            }
        }
        assert(FilmGeometry.holeSpacing * CGFloat(FilmGeometry.holesPerFrame) == FilmGeometry.pitch)
        let cap = 32 * 1024 * 1024
        let sample = CGSize(width: 720, height: 960)
        let raw = CGSize(width: 3024, height: 4032)
        let square = CGSize(width: 4096, height: 4096)
        for count in 1...2 {
            for bordered in [false, true] {
                let film = FilmGeometry(count: count, bordered: bordered)
                assert(film.pixelSize(for: [], maxPixels: cap) == nil)
                for source in [sample, raw, square, CGSize(width: 1920, height: 1080)] {
                    let sources = Array(repeating: source, count: count)
                    assert(film.pixelSize(for: sources, maxPixels: 1) == nil)
                    let output = film.pixelSize(for: sources, maxPixels: cap)!
                    assert(output.width * output.height <= CGFloat(cap))
                    let seam: CGFloat = !bordered && count == 2 ? (output.height / 160).rounded() : 0
                    assert(abs(output.width - output.height * film.aspect) <= 0.5)
                    if !bordered { assert(output.width == output.height * 0.75 * CGFloat(count) + seam) }
                    if source == sample {
                        assert(output == CGSize(width: CGFloat((bordered ? 760 : 720) * count) + seam, height: bordered ? 1200 : 960))
                    } else if !bordered && source == raw {
                        assert(output.height == 4032)
                    }
                    let preview = film.fitted(in: CGSize(width: 375, height: 455))
                    var right: CGFloat = 0
                    for slot in 0..<count {
                        let box = film.photo(slot, in: output)
                        let small = film.photo(slot, in: preview)
                        assert(abs(small.minX / preview.width - box.minX / output.width) < 0.00001 + 0.5 / output.width)
                        assert(abs(small.height / preview.height - box.height / output.height) < 0.00001)
                        assert(box.width * 4 == box.height * 3)
                        if bordered {
                            assert(abs(box.height / output.height - 0.8) < 0.00001)
                            assert(abs(box.midY - output.height / 2) < 0.00001)
                            if source == sample { assert(box.size == sample) }
                        } else { assert(box.minX == right + (slot == 1 ? seam : 0)) }
                        right = box.maxX
                        let filled = FilmGeometry.filled(source, in: box)
                        assert(filled.insetBy(dx: -0.001, dy: -0.001).contains(box))
                        assert(abs(filled.midX - box.midX) < 0.001 && abs(filled.midY - box.midY) < 0.001)
                    }
                    if !bordered { assert(right == output.width) }
                }
            }
        }
        print("geometry passed")
        """.replace("GEOMETRY", block(source("Album/FilmStrip.swift"), "struct FilmGeometry "))
        self.assertIn("geometry passed", self.swift(code))


    def test_insertion_opens_empty_before_loading(self):
        insertion = block(source("Camera/MarkIIControls.swift"), "struct RollInsertion {")
        code = """
        enum Phase { PHASES }
        let phases: [Phase] = [.ready, .released, .open, .insert, .thread, .caught, .seated, .locked]
        assert(phases.filter { $0.latched } == [.ready, .locked])
        assert(phases.filter { $0.closed } == [.ready, .released, .seated, .locked])
        assert(phases.filter { $0.waitingForCassette } == [.ready, .released, .open])
        print("insertion passed")
        """.replace("PHASES", block(insertion, "enum Phase"))
        self.assertIn("insertion passed", self.swift(code))
        cues = ['play("unlatch")', "move(.released", "move(.open", "move(.insert",
                "move(.thread", "move(.caught", "move(.seated", 'play("doorLock")', "move(.locked"]
        positions = [insertion.index(cue) for cue in cues]
        self.assertEqual(positions, sorted(positions))
        self.assertNotIn('play("unlatch")', source("Camera/LoadRollView.swift"))

    def test_removal_only_after_commit_and_no_second_rewind(self):
        controls = source("Camera/MarkIIControls.swift")
        camera = source("Camera/CameraView.swift")
        code = """
        import Foundation
        enum RollInsertion { enum Phase { PHASES } }
        struct Roll { let shotCount: Int; let canRewind: Bool }
        struct RollRemoval { REMOVAL }
        for shots in 0...14 {
            let roll = Roll(shotCount: shots, canRewind: shots >= 12)
            var removal = RollRemoval(roll: roll)
            assert(removal.turn == 0 && removal.stage.door == .locked)
            removal.stage = .winding
            assert(removal.turn == (1..<12 ~= shots ? 360 : 0))
            for stage in [RollRemoval.Stage.open, .lifted, .out] {
                assert(stage.door == .insert && stage.empty == (stage == .out))
            }
            assert(RollRemoval.Stage.closing.empty && RollRemoval.Stage.closing.door == .seated)
            assert(RollRemoval.Stage.locked.empty && RollRemoval.Stage.locked.door == .locked)
        }
        print("removal passed")
        """.replace("PHASES", block(block(controls, "struct RollInsertion {"), "enum Phase")).replace(
            "REMOVAL", block(controls, "struct RollRemoval {"))
        self.assertIn("removal passed", self.swift(code))
        finish = method(camera, "finishUnload")
        saved = finish.index("guard model.currentRollId == nil")
        self.assertLess(finish.index("model.forceUnload()"), saved)
        self.assertLess(finish.index("model.rewind()"), saved)
        self.assertLess(saved, finish.index("removal = RollRemoval"))
        self.assertLess(finish.index("guard !reduceMotion"), finish.index("removal = RollRemoval"))
        self.assertIn("model.showDarkbox && removal == nil", camera)

    def test_darkroom_signal_priority_and_strict_unload_from_frame_zero(self):
        models = source("Models.swift")
        code = """
        import Foundation
        func L(_ key: String) -> String { key }
        enum RollState { STATES }
        struct SeededRandom { RANDOM }
        enum AppConst {
            static let tutorialWaitSeconds: TimeInterval = 5
            static func waitRange(capacity: Int) -> ClosedRange<Int> { RANGE }
            static func waitMinutes(capacity: Int, seed: Int64) -> Int { WAIT }
            static func waitDuration(capacity: Int, seed: Int64, tutorial: Bool) -> TimeInterval { DURATION }
        }
        struct Roll {
            var state: RollState
            var developReadyAt: Date?
            var shotCount = 0
            let capacity = 12
            let rollSeed: Int64 = 64
            var isTutorial = false
            var pendingExposure: UUID?
            var tailFrames = 0
            var frameLimit: Int { FRAME_LIMIT }
            var canRewind: Bool { CAN_REWIND }
            var isFull: Bool { FULL }
            func allowsEarlyUnload(strict: Bool) -> Bool { UNLOAD }
        }
        enum LabSignal: Equatable { SIGNAL }
        let now = Date()
        var shoot = Roll(state: .shooting)
        for i in 0...12 {
            shoot.shotCount = i
            assert(!shoot.allowsEarlyUnload(strict: true))
            assert(shoot.allowsEarlyUnload(strict: false) == (i < 12))
            shoot.isTutorial = true
            assert(!shoot.allowsEarlyUnload(strict: false))
            shoot.isTutorial = false
        }
        let pending = Roll(state: .canDevelop)
        let wait = Roll(state: .waiting, developReadyAt: now.addingTimeInterval(120))
        let lesson = Roll(state: .waiting, developReadyAt: now.addingTimeInterval(2), isTutorial: true)
        let expired = Roll(state: .waiting, developReadyAt: now)
        let developed = Roll(state: .ready)
        assert(!pending.allowsEarlyUnload(strict: false))
        assert(LabSignal.resolve([shoot, developed], now: now) == .empty)
        assert(LabSignal.resolve([pending, shoot], now: now) == .pending)
        assert(LabSignal.resolve([pending, wait, lesson], now: now) == .washing(0.6))
        assert(LabSignal.resolve([lesson, wait, pending], now: now) == .washing(0.6))
        assert(LabSignal.resolve([wait, pending, expired], now: now) == .ready)
        assert(LabSignal.resolve([Roll(state: .developing), wait], now: now) == .ready)
        print("roll states passed")
        """.replace("STATES", block(models, "enum RollState:")).replace(
            "RANDOM", block(models, "struct SeededRandom ")).replace(
            "RANGE", method(models, "waitRange")).replace("WAIT", method(models, "waitMinutes")).replace(
            "DURATION", method(models, "waitDuration")).replace("FULL", block(models, "var isFull:")).replace(
            "FRAME_LIMIT", block(models, "var frameLimit:")).replace(
            "CAN_REWIND", block(models, "var canRewind:")).replace(
            "UNLOAD", method(models, "allowsEarlyUnload")).replace(
            "SIGNAL", block(source("Camera/MarkIIControls.swift"), "enum LabSignal:"))
        self.assertIn("roll states passed", self.swift(code))

    def test_develop_timeline_all_lengths_and_reduced_motion(self):
        code = """
        import Foundation
        struct DevelopTiming { TIMING }
        for pages in 1...36 {
            for quiet in [false, true] {
                let t = DevelopTiming(pages: pages, reduced: quiet)
                for fast in [false, true] {
                    var position = t.bathEnd
                    for _ in 0..<10 {
                        position = t.advance(from: position, delta: 5, ready: false, fast: fast).end
                        assert(position == t.bathEnd)
                    }
                    var reveals = 0
                    var handoffs = 0
                    var ticks = 0
                    while position < t.duration {
                        let tick = t.advance(from: position, delta: 0.033, ready: true, fast: fast)
                        assert(tick.end > position && tick.end <= t.duration)
                        if t.cue(from: tick.start, to: tick.end, rightPrint: true) == .reveal { reveals += 1 }
                        if position < t.hold && tick.end >= t.hold { handoffs += 1 }
                        position = tick.end
                        ticks += 1
                    }
                    assert(reveals == 1 && handoffs == 1)
                    if fast { assert(Double(ticks) * 0.033 < 2.3) }
                }
                assert(t.hold / t.rate + (t.duration - t.hold) < 10)
                assert(t.events.count == 7 && t.events == t.events.sorted())
                assert(t.step(at: -1) == 0 && t.step(at: t.duration) == 5)
                assert(t.page(at: t.reveal) == 0 && t.progress(at: t.hold) == 1)
                for interval in [0.033, 0.075, 0.18] {
                    var cues: [DevelopTiming.Cue] = []
                    var old = 0.0
                    while old < t.duration {
                        let now = min(t.duration, old + interval)
                        if let cue = t.cue(from: old, to: now, rightPrint: true) { cues.append(cue) }
                        old = now
                    }
                    assert(t.cue(from: t.bathEnd, to: t.bathEnd, rightPrint: true) == nil)
                    assert(t.cue(from: t.reveal, to: t.hold, rightPrint: false) == nil)
                    if quiet {
                        assert(cues == [.reveal])
                    } else {
                        let teeth = cues.filter { $0 == .tooth }.count
                        assert(teeth <= 10 && (pages <= 2 || teeth > 0))
                        var expected: [DevelopTiming.Cue] = [.feed, .feed, .lid, .lock, .pour,
                                                             .bubble, .bubble, .bubble, .pull]
                        expected += Array(repeating: .tooth, count: teeth)
                        if pages > 1 { expected.append(.seat) }
                        assert(cues == expected + [.reveal, .right])
                    }
                }
                if quiet { assert(t.duration == 3.40 && t.page(at: 0) == 0) }
                else {
                    assert(abs(t.duration - t.hold - 0.7) < 0.00001)
                    assert(t.page(at: t.bathEnd) == Double(min(3, pages) - 1))
                    assert(t.page(at: t.bathEnd + 0.42) == t.page(at: t.bathEnd))
                    assert(t.page(at: t.reveal - 0.31) == 0)
                    assert(t.image(at: t.reveal, slot: 0) == 0)
                    assert(t.image(at: t.reveal + 0.2, slot: 0) > 0)
                    assert(t.image(at: t.reveal + 0.2, slot: 1) == 0)
                }
                for slot in 0...1 {
                    assert(t.image(at: t.bathEnd, slot: slot) == 0 && t.image(at: t.hold, slot: slot) == 1)
                }
                var last = 0.0
                var previousPage = Double(pages)
                for x in stride(from: 0.0, through: t.duration + 1, by: 0.08) {
                    let current = t.progress(at: x)
                    assert(last <= current && current <= 1)
                    let page = t.page(at: x)
                    assert(page >= 0 && page <= previousPage)
                    previousPage = page
                    last = current
                }
            }
        }
        print("timing passed")
        """.replace("TIMING", block(source("Develop/DarkroomView.swift"), "struct DevelopTiming "))
        self.assertIn("timing passed", self.swift(code))

    def test_pairs_singles_repeated_exports_and_missing_middle_frame(self):
        model = source("AppModel.swift")
        code = """
        import Foundation
        struct Frame {
            let id = UUID()
            var exported = false
            var exportedAssetIds: [String] = []
            var exportedPairAssetIds: [String] = []
            var developed = true
            var posFileName: String? = "positive"
        }
        // Keep this isolated export test independent of analytics consent and networking.
        struct UsageAnalytics {
            enum Event { case trial_export, roll_export, export_pair, export_single }
            static let shared = UsageAnalytics()
            func record(_ event: Event) {}
        }
        struct Roll { let id = UUID(); var isTutorial = false; var frames = (1...7).map { _ in Frame() } }
        func filmPairs(_ frames: [Frame]) -> LazyMapCollection<Range<Int>, [Frame]> { PAIRS }
        final class Model {
            var rolls = [Roll()]
            func persistSoon() {}
            func markExported(rollId: UUID, frameIds: [UUID], assetId: String?, asPair: Bool) { MARK }
            PRINT_METHODS
            func hasUnexportedPrints(_ roll: Roll) -> Bool { HAS_PENDING }
            var pending: [[Frame]] { unexportedDumpGroups(in: rolls[0]) }
        }
        let m = Model()
        let r = m.rolls[0]
        func record(_ frames: [Int], _ asset: String) {
            m.markExported(rollId: r.id, frameIds: frames.map { r.frames[$0].id },
                           assetId: asset, asPair: frames.count == 2)
        }
        record([0], "single-left")
        record([1], "single-right")
        assert(m.pending.count == 4)
        record([0,1], "pair")
        record([0,1], "pair")
        record([0,1], "pair-copy")
        assert(m.rolls[0].frames[0].exportedPairAssetIds == ["pair", "pair-copy"])
        assert(m.pending.count == 3)
        record([2,3], "pair-two")
        assert(!m.rolls[0].frames[2].exported && m.pending.count == 2)
        record([6], "last")
        assert(m.pending.count == 1)
        m.rolls[0].frames[4].developed = false
        let rest = m.pending[0]
        assert(rest.map { $0.id } == [r.frames[4].id, r.frames[5].id])
        assert(rest.filter { $0.developed }.count == 1)
        record([5], "recovered-single")
        assert(m.pending.isEmpty)
        m.rolls[0].frames[4].developed = true
        assert(m.pending.count == 1 && m.pending[0].count == 2)
        for n in 0...72 {
            for seed in 0..<12 {
                var fixture = Roll()
                fixture.frames = (0..<n).map { i in
                    var f = Frame()
                    f.developed = (i + seed) % 5 != 0
                    if (i + seed) % 7 == 0 { f.posFileName = nil }
                    f.exported = (i + seed) % 3 == 0
                    f.exportedPairAssetIds = (i + seed) % 4 == 0 ? ["unique-\\(i)"] : ["a", "b"]
                    return f
                }
                var total = 0
                let expected = Array(filmPairs(fixture.frames)).filter { pair in
                    let ready = pair.filter { $0.developed && $0.posFileName != nil }
                    if ready.isEmpty { return false }
                    total += 1
                    if ready.count == 1 { return !ready[0].exported }
                    return Set(ready[0].exportedPairAssetIds).isDisjoint(with: ready[1].exportedPairAssetIds)
                }
                assert(m.hasUnexportedPrints(fixture) == !expected.isEmpty)
                assert(m.printCounts(in: fixture) == (expected.count, total))
                let actual = m.unexportedDumpGroups(in: fixture)
                assert(actual.map { $0.map { $0.id } } == expected.map { $0.map { $0.id } })
            }
        }
        print("independent copies passed")
        """.replace("MARK", method(model, "markExported")).replace(
            "PRINT_METHODS", model[model.index("    private func printSaved"):model.index("    func reconcileExportedPrints")]).replace(
            "HAS_PENDING", method(model, "hasUnexportedPrints")).replace(
            "PAIRS", method(source("Album/AlbumView.swift"), "filmPairs"))
        self.assertIn("independent copies passed", self.swift(code))

    def test_exposure_dates_single_minute_and_cross_day(self):
        code = """
        import Foundation
        struct Frame {
            let shotAt: Date
            var shotUTCOffset: Int? = nil
            struct Exposure { let shotAt: Date }
            var secondExposure: Exposure?
            var imprintZone: TimeZone { TimeZone(secondsFromGMT: shotUTCOffset ?? 0)! }
        }
        struct Roll {
            let frames: [Frame]
            func shootingRange(locale: Locale, calendar: Calendar) -> String { RANGE }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 28800)!
        let start = cal.date(from: DateComponents(year: 2026, month: 5, day: 31, hour: 23, minute: 59, second: 30))!
        for language in ["zh-Hans", "zh-Hant", "en", "ko", "ja"] {
            func stamp(_ offsets: [Double]) -> String {
                let frames = offsets.map { Frame(shotAt: start.addingTimeInterval($0)) }
                return Roll(frames: frames).shootingRange(locale: Locale(identifier: language), calendar: cal)
            }
            let travel = Roll(frames: [Frame(shotAt: start, shotUTCOffset: 9 * 3600)])
            assert(travel.shootingRange(locale: Locale(identifier: language), calendar: cal) == "2026.06.01 00:59")
            assert(stamp([]) == "—")
            assert(stamp([0]).hasSuffix(" 23:59"))
            assert(stamp([0, 3]).hasSuffix(" 23:59:30 – 23:59:33"))
            let span = stamp([0, 40]).components(separatedBy: " – ")
            assert(span.count == 2 && span[0] != span[1])
            assert(!span[1].contains(":"))
            let mx = Frame(shotAt: start, secondExposure: .init(shotAt: start.addingTimeInterval(40)))
            assert(Roll(frames: [mx]).shootingRange(locale: Locale(identifier: language), calendar: cal)
                   == stamp([0, 40]))
        }
        print("dates passed")
        """.replace("RANGE", method(source("Album/AlbumView.swift"), "shootingRange"))
        self.assertIn("dates passed", self.swift(code))


if __name__ == "__main__":
    unittest.main()
