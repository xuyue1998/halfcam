"""Performance invariants and native, isolated helper tests; not iPhone FPS tests."""

from pathlib import Path
import json
import shutil
import subprocess
import sys
import tempfile
import unittest

from test_camera_session import method
from test_crash_safety import TEMP_ROOT
from test_release_quality import block


ROOT = Path(__file__).resolve().parents[1]


def source(path):
    return (ROOT / "HalfCam" / path).read_text()


class PerformanceSourceChecks(unittest.TestCase):
    def test_camera_redraws_do_not_gate_capture_or_skip_motion_samples(self):
        publish = method(source("Camera/CameraSession.swift"), "publishControlReadiness")
        deduplicate = publish.index("guard publishedControlsReady != ready")
        self.assertLess(publish.index("submitIfReady()"), deduplicate)
        self.assertLess(deduplicate, publish.index("DispatchQueue.main.async"))
        knob = block(source("Camera/WinderView.swift"), "final class WinderKnob:")
        moved = method(knob, "touchesMoved")
        self.assertIn("track(point)", block(moved, "for point in"))
        self.assertNotIn("renderTurn(", method(knob, "track"))
        self.assertEqual(moved.count("renderTurn("), 1)
        self.assertIn("renderTurn(", method(knob, "touchesEnded"))
        self.assertIn("display.targetTimestamp", method(knob, "step"))

    def test_insertion_uses_one_camera_without_modal_exit(self):
        camera = source("Camera/CameraView.swift")
        shelf = source("Camera/LoadRollView.swift")
        transport = block(source("Camera/MarkIIControls.swift"), "struct RollInsertion {")
        self.assertNotIn(".fullScreenCover(isPresented: $showLoader", camera)
        self.assertNotIn("CameraView(", transport)
        self.assertNotIn("CameraView(", shelf)
        self.assertIn("LoadRollView(insertion: $insertion", camera)
        self.assertIn("removalChamber ?? loadingChamber", camera)
        self.assertIn("RollInsertion.play($insertion", camera)
        self.assertIn("RollInsertion.play($insertion", shelf)
        self.assertIn("insertion.wrappedValue?.phase = next", transport)
        success = block(camera, "onLoaded: {")
        self.assertLess(success.index("wakingRoll = model.currentRollId"), success.index("insertion = nil"))
        self.assertIn("showLoader = false", success)

    def test_shelf_prewarm_is_optional_and_insertion_keeps_fallback(self):
        view = source("Camera/LoadRollView.swift")
        scene = block(view, ".onChange(of: scenePhase, initial: true)")
        self.assertIn("model.prepareRollIndex(whenIdle: true)", scene)
        self.assertIn("model.cancelRollIndexPreparation()", scene)
        self.assertIn(".onDisappear { model.cancelRollIndexPreparation() }", view)
        insert = view[view.index("inserting = true"):]
        playback = insert.index("await RollInsertion.play($insertion, reduced: reduceMotion")
        self.assertLess(insert.index("model.prepareRollIndex()"), playback)
        self.assertIn("defer { model.cancelRollIndexPreparation() }", insert[:playback])
        self.assertLess(playback, insert.index("model.loadRoll("))
        prep = method(source("AppModel.swift"), "prepareRollIndex")
        self.assertIn("!whenIdle || canWarmCovers", prep)
        self.assertIn("memoryCooldown", prep)
        self.assertIn("!persistenceReadFailed", prep)

    def test_launch_and_roll_edits_leave_the_main_thread_free(self):
        text = source("AppModel.swift")
        read = method(text, "load")
        self.assertLess(read.index("await Task.detached"), read.index("StoreReader.firstValid"))
        self.assertIn("guard libraryReady", method(text, "flushPersistence"))
        self.assertIn("await model?.waitForLibrary()", source("Album/BackupService.swift"))
        for name in ("loadRoll", "submitDevelop"):
            body = method(text, name)
            self.assertIn("await commitLibraryEdit", body)
            self.assertNotIn("persistNow()", body)
        self.assertIn("synchronous: false", method(text, "commitLibraryEdit"))

    def test_primary_library_is_not_eagerly_decoded_with_its_backup(self):
        body = method(source("AppModel.swift"), "load")
        self.assertIn("StoreReader.firstValid", body)
        self.assertNotIn(".compactMap", body)
        self.assertNotIn("Data(contentsOf:", body)
        self.assertIn("restored.url == url ? restored.data : nil", body)

    def test_negative_preview_shares_decode_without_holding_a_worker(self):
        body = method(source("AppModel.swift"), "loadNegative")
        self.assertLess(body.index("await self.loadPreview"), body.index("self.imageWork.run"))
        self.assertNotIn("Self.decode(", body)

    def test_priority_upgrade_does_not_restart_image_work(self):
        body = method(source("AppModel.swift"), "start")
        self.assertIn("if var existing = inflight[key]", body)
        self.assertNotIn(".task.cancel()", body)

    def test_memory_pressure_keeps_visible_requests_alive(self):
        body = method(source("AppModel.swift"), "trimMemory")
        self.assertNotIn(".cancel()", body)
        self.assertNotIn("inflight.remove", body)
        self.assertIn("model?.developMemoryWarning()", source("HalfCamApp.swift"))
        self.assertIn("trimMemory()", method(source("AppModel.swift"), "developMemoryWarning"))

    def test_export_reads_metadata_by_url_without_a_full_source_data_copy(self):
        body = method(source("Album/PhotoExport.swift"), "compose")
        self.assertIn("likeURL: urls[0]", body)
        # One metadata path for clean and bordered outputs. A pair must
        # never inherit the location of just one of its frames.
        self.assertEqual(body.count("FilmRenderer.stampExport("), 1)
        self.assertEqual(body.count("pairedWith: urls.count == 2 ? urls[1] : nil"), 1)
        self.assertIn("if !filmBorder, urls.count == 1", body)
        self.assertNotIn("let source = try? Data(contentsOf:", body)
        metadata = method(source("Film/FilmRenderer.swift"), "metadata")
        self.assertIn("CGImageSourceCreateWithURL", metadata)
        self.assertIn("kCGImageSourceShouldCache: false", metadata)

    def test_contact_bitmap_does_not_escape_serial_encoding_job(self):
        body = method(source("Album/PhotoExport.swift"), "contactJPEGs")
        self.assertEqual(body.count("composeWork.run"), 1)
        job = block(body, "composeWork.run")
        self.assertIn("renderContact(", job)
        self.assertIn(".jpegData(compressionQuality: 0.98)", job)
        self.assertNotIn("await contactPreview", body)

    def test_cancelled_export_cannot_commit_after_authorization_prompt(self):
        body = method(source("Album/PhotoExport.swift"), "saveJPEGs")
        before_commit = body[body.index("await PHPhotoLibrary.requestAuthorization"):body.index(".performChanges")]
        self.assertIn("guard !Task.isCancelled else { return .failed }", before_commit)

    def test_unchanged_photo_configuration_does_not_reprepare(self):
        body = method(source("Camera/CameraSession.swift"), "applyPhotoConfiguration")
        self.assertIn("rawChanged || qualityChanged", body)
        self.assertIn("session.isRunning", body)

    def test_recovery_image_validation_is_not_repeated_on_main(self):
        body = method(source("AppModel.swift"), "runDevelop")
        self.assertIn("let completed = await Task.detached", body)
        self.assertIn("if completed[frame.id] != nil", body)
        self.assertNotIn("positiveExists(", body)

    def test_quality_limits_and_durability_are_unchanged(self):
        self.assertIn("static let exportEdge: CGFloat = 4032", source("Film/SpektraEngine.swift"))
        self.assertIn("compressionQuality: 0.98", source("Album/PhotoExport.swift"))
        self.assertIn("try data.write(to: url, options: [.atomic, .completeFileProtection])",
                      method(source("AppModel.swift"), "writeCaptureData"))

    def test_camera_launch_does_not_unconditionally_create_the_spectral_engine(self):
        text = source("AppModel.swift")
        initializer = block(text[text.index("final class AppModel"):], "    init()")
        self.assertNotIn("SpektraEngine.shared.isAvailable", initializer)
        self.assertIn("SpektraEngine.shared.warmUp", method(text, "loadRoll"))


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "macOS Swift required")
class NativePerformanceTests(unittest.TestCase):
    def swift(self, code):
        result = subprocess.run(["swift", "-"], input=code, text=True,
                                capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def test_finder_resume_waits_for_live_controls_and_cancels_on_reopen(self):
        code = """
        import Foundation
        @MainActor func waitForFinder(_ ready: () -> Bool) async -> Bool { WAIT }
        var checks = 0
        let resumed = await waitForFinder {
            checks += 1
            return checks == 3
        }
        precondition(resumed && checks == 3)
        let old = Task { @MainActor in await waitForFinder { false } }
        old.cancel()
        let stale = await old.value
        precondition(!stale)
        let interrupted = await waitForFinder { false }
        precondition(interrupted)
        print("finder resumed")
        """.replace("WAIT", method(source("Camera/ViewfinderView.swift"), "waitForFinder"))
        self.assertIn("finder resumed", self.swift(code))

    def test_display_deadlines_and_adaptive_refresh(self):
        code = source("Performance/PerformanceTrace.swift") + """
        for hz in [60.0, 80, 90, 120] {
            var meter = FrameCadence()
            let dt = 1 / hz
            assert(meter.missed(timestamp: 0, target: dt) == 0)
            assert(meter.missed(timestamp: dt, target: 2 * dt) == 0)
            assert(meter.missed(timestamp: 3 * dt, target: 4 * dt) == 1)
            assert(meter.missed(timestamp: 7 * dt, target: 8 * dt) == 3)
            assert(meter.missed(timestamp: 9 * dt, target: 11 * dt) == 0)
            assert(meter.missed(timestamp: 11 * dt, target: 13 * dt) == 0)
        }
        print("cadence passed")
        """
        self.assertIn("cadence passed", self.swift(code))

    def test_pickup_reversals_ignore_superseded_tasks(self):
        text = source("Album/PickupReview.swift")
        code = """
        import Foundation
        struct Animation { static func smooth(duration: Double) -> Self { Self() } }
        func withAnimation(_ a: Animation, _ action: () -> Void) { action() }
        struct Feedback {
            static let shared = Self()
            enum Kind { case envelope }
            func begin(_ kind: Kind, duration: Double) {}
            func tick() {}
            func play(_ name: String, rate: Double) {}
        }
        typealias InteractionMonitor = Feedback
        typealias Haptics = Feedback
        typealias Soundboard = Feedback
        @MainActor final class Envelope {
            var includePhotos = true, open = true, saving = false, loading = false, closing = false
            var quick = false, reduced = false, saved = false, message = ""
            var foldTask: Task<Void, Never>?
            var foldTarget: Bool?
            var wantsPhotos: Bool { INTENT }
            func toggleEnvelope() { TOGGLE }
        }
        let e = Envelope()
        e.toggleEnvelope()
        assert(!e.wantsPhotos && !e.open && e.includePhotos)
        e.toggleEnvelope()
        await e.foldTask?.value
        assert(e.open && e.includePhotos && e.foldTarget == nil)
        e.toggleEnvelope()
        await e.foldTask?.value
        assert(!e.includePhotos && !e.open)
        e.toggleEnvelope()
        assert(e.wantsPhotos && e.includePhotos && !e.open)
        e.toggleEnvelope()
        await e.foldTask?.value
        assert(!e.includePhotos && !e.open && e.foldTarget == nil)
        e.reduced = true
        e.toggleEnvelope()
        assert(e.open && e.includePhotos)
        e.saving = true
        e.toggleEnvelope()
        assert(e.open && e.includePhotos)
        print("reversal passed")
        """.replace("INTENT", block(text, "private var wantsPhotos:")).replace("TOGGLE", method(text, "toggleEnvelope"))
        self.assertIn("reversal passed", self.swift(code))

    def test_shared_ingest_matches_bitmap_and_releases_input(self):
        text = source("Film/Ingest.swift")
        ingest = text[text.index("enum Ingest {"):text.index("    static func linearRGB")]
        ingest += text[text.index("    private static func rasterSize"):]
        ingest = ingest.replace("private static func raster(", "static func raster(")
        code = """
        import Foundation
        import CoreImage
        import Metal
        enum DevelopError: Error { case paused, permission, memory, ingest }
        class SpektraEngine {
            static let shared = SpektraEngine()
            var metalDevice: MTLDevice?
        }
        func hc_spk_generation() -> UInt64 { 1 }
        func hc_pack_rgbaf_to_rgb(_ ptr: UnsafeMutablePointer<Float>, _ count: UInt32) {
            for i in 0..<Int(count) {
                for c in 0..<3 { ptr[i*3+c] = ptr[i*4+c] }
            }
        }
        """ + ingest + """
        guard let device = MTLCreateSystemDefaultDevice() else { print("no GPU"); exit(0) }
        for width in [256, 257] {
            let h = 127
            let input = (0..<(width*h*4)).map { UInt8(($0 % 4 == 3) ? 255 : ($0 % 251)) }
            let image = CIImage(bitmapData: Data(input), bytesPerRow: width*4,
                size: CGSize(width: width, height: h), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            func pixels(_ gpu: MTLDevice?) throws -> Data {
                SpektraEngine.shared.metalDevice = gpu
                var frame = try Ingest.raster(image, ticket: 1)!
                if gpu != nil && width == 256 {
                    guard case .shared = frame.storage else { fatalError("shared path skipped") }
                }
                let result: Data? = frame.consumeRGB { Data(bytes: $0, count: width*h*12) }
                guard case .bitmap(let rest) = frame.storage, rest.isEmpty else { fatalError("retained input") }
                return result!
            }
            // One CIContext for both paths. Only the destination changes.
            SpektraEngine.shared.metalDevice = device
            let shared = try pixels(device)
            let fallback = try pixels(nil)
            precondition(shared == fallback)
            do { _ = try Ingest.raster(image, ticket: 0); fatalError() }
            catch DevelopError.paused {}
        }
        print("identical RGB")
        """
        result = self.swift(code)
        if "no GPU" in result:
            self.skipTest("Metal unavailable")
        self.assertIn("identical RGB", result)

    def test_export_scan_shares_lookup_and_rechecks_permissions_and_live_assets(self):
        text = source("AppModel.swift")
        code = """
        import Foundation
        struct Frame {
            var exported = true
            var exportedAssetIds = ["old", "old"]
            var exportedPairAssetIds = ["missing", "live"]
        }
        struct Roll { let id = UUID(); var frames = [Frame()] }
        struct ExportAudit: Sendable { AUDIT }
        enum PerformanceTrace {
            static func measure<T>(_ name: String, _ work: () -> T) -> T { work() }
        }
        enum PHPhotoLibrary {
            enum Access { case readWrite }
            enum Status { case limited, authorized }
            @MainActor static var status = Status.authorized
            @MainActor static func authorizationStatus(for: Access) -> Status { status }
        }
        final class Gate: @unchecked Sendable {
            let entered = DispatchSemaphore(value: 0)
            let resume = DispatchSemaphore(value: 0)
        }
        enum PhotoExport {
            static let gate = Gate()
            static func liveAssetIds(_ ids: Set<String>) -> Set<String> {
                assert(ids == ["old", "missing", "live"])
                gate.entered.signal()
                precondition(gate.resume.wait(timeout: .now() + 5) == .success)
                return ["live"]
            }
        }
        @MainActor final class Model {
            var exportAudit: Task<ExportAudit, Never>?
            var rolls = [Roll()]
            var writes = 0
            func persistSoon() { writes += 1 }
            func reconcileExportedPrints() async { SYNC }
        }
        let m = Model()
        let gate = PhotoExport.gate
        let a = Task { @MainActor in await m.reconcileExportedPrints() }
        await Task.detached { gate.entered.wait() }.value
        m.rolls[0].frames[0].exportedAssetIds.append("new")
        Task { @MainActor in gate.resume.signal() }
        await m.reconcileExportedPrints()
        await a.value
        let f = m.rolls[0].frames[0]
        assert(m.writes == 1 && m.exportAudit == nil)
        assert(f.exported && f.exportedAssetIds == ["new"] && f.exportedPairAssetIds == ["live"])
        m.rolls = [Roll()]
        let c = Task { @MainActor in await m.reconcileExportedPrints() }
        await Task.detached { gate.entered.wait() }.value
        PHPhotoLibrary.status = .limited
        gate.resume.signal()
        await c.value
        assert(m.rolls[0].frames[0].exported && m.writes == 1)
        await m.reconcileExportedPrints()
        let audit = ExportAudit.scan(m.rolls) { _ in [] }
        assert(audit.apply(to: &m.rolls[0]))
        assert(!m.rolls[0].frames[0].exported && m.rolls[0].frames[0].exportedPairAssetIds.isEmpty)
        assert(!audit.apply(to: &m.rolls[0]))
        print("audit passed")
        """.replace("AUDIT", block(source("Album/PhotoExport.swift"), "struct ExportAudit:")).replace(
            "SYNC", method(text, "reconcileExportedPrints"))
        self.assertIn("audit passed", self.swift(code))

    def test_settings_counts_invalidate_on_nested_edits_and_tutorial_changes(self):
        text = source("AppModel.swift")
        code = """
        import Foundation
        import Observation
        enum State { case ready, waiting }
        struct Roll { let id = UUID(); var state = State.ready; var pending = [2] }
        @Observable final class Model {
            LIBRARY
            var isOnboarding = false
            var guideRollID: UUID?
            @ObservationIgnored var calls = 0
            func printCounts(in roll: Roll) -> (pending: Int, total: Int) {
                calls += 1
                return (roll.pending[0], 3)
            }
            TOTALS
        }
        let m = Model()
        m.rolls = [Roll(), Roll(), Roll(state: .waiting)]
        assert(m.unexportedFrameCount == 4 && m.unexportedRollCount == 2 && m.calls == 2)
        m.guideRollID = m.rolls[1].id
        assert(m.unexportedFrameCount == 2 && m.calls == 3)
        m.isOnboarding = true
        assert(m.unexportedFrameCount == 4)
        m.rolls[0].pending[0] = 0
        assert(m.unexportedFrameCount == 2 && m.unexportedRollCount == 1)
        m.rolls[2].state = .ready
        assert(m.unexportedFrameCount == 4)
        m.rolls.removeAll()
        assert(m.unexportedRollCount == 0)
        print("totals passed")
        """.replace("LIBRARY", text[text.index("    var rolls: [Roll] = []"):text.index("    @ObservationIgnored private var exportAudit")]).replace(
            "TOTALS", text[text.index("    private var printTotals:"):text.index("    func libraryStorage(")])
        self.assertIn("totals passed", self.swift(code))

    def test_batch_export_awaits_checkpoint_before_next_transaction(self):
        text = source("AppModel.swift")
        code = """
        import Foundation
        enum PhotoExport {
            static let batchSize = 2
            enum Outcome { case saved(Int,[String]), noPrints, failed, noPermission }
            static func saveJPEGs(_ data: [Data]) async -> Outcome {
                .saved(data.count, data.map { String($0.first!) })
            }
        }
        struct DumpJob { JOB }
        final class Model {
            enum PrintIssue { case checkpoint, missingIdentifier }
            var issueSeen: PrintIssue?
            var marks = [String](), checkpoints = [Int](), committed = [Int]()
            var fail = true
            func markExported(rollId: UUID, frameIds: [UUID], assetId: String?, asPair: Bool) {
                marks.append(assetId!)
            }
            func saveProgress() async -> Int? {
                await Task.yield()
                checkpoints.append(marks.count)
                return fail ? 1 : nil
            }
            func flushDumpJobs(rollId: UUID, jobs: [DumpJob], issue: ((PrintIssue) -> Void)? = nil, didSave: ((Int) -> Void)? = nil) async -> PhotoExport.Outcome { FLUSH }
        }
        let jobs = (1...5).map { DumpJob(frameIds: [UUID()], data: Data([UInt8($0)]), asPair: false) }
        let m = Model()
        if case .failed = await m.flushDumpJobs(rollId: UUID(), jobs: jobs, issue: { m.issueSeen = $0 }, didSave: { m.committed.append($0) }) {} else { fatalError() }
        assert(m.issueSeen == .checkpoint && m.marks == ["1","2"] && m.checkpoints == [2] && m.committed == [2])
        let n = Model()
        n.fail = false
        if case .saved(5, _) = await n.flushDumpJobs(rollId: UUID(), jobs: jobs, didSave: { n.committed.append($0) }) {} else { fatalError() }
        assert(n.marks == ["1","2","3","4","5"] && n.checkpoints == [2,4,5] && n.committed == [2,2,1])
        print("checkpoints passed")
        """.replace("JOB", block(text, "private struct DumpJob")).replace("FLUSH", method(text, "flushDumpJobs"))
        self.assertIn("checkpoints passed", self.swift(code))

    def test_transient_zoom_skips_cache_and_cover_work_stops_when_busy(self):
        model = source("AppModel.swift")
        code = """
        import Foundation
        typealias UIImage = Int
        enum PerformanceTrace {
            static func measure<T>(_ name: String, _ work: () -> T) -> T { work() }
        }
        struct Worker {
            func run<T>(priority: TaskPriority, _ work: () -> T) async -> T? { work() }
        }
        struct Roll { var frames = Array(0..<74) }
        final class Images {
            let imageWork = Worker()
            enum Kind { case display }
            var cached = [String: Int]()
            var warmed = [Int]()
            var canWarmCovers = true, isCapturing = false
            func display(_ key: String) -> Int? { cached[key] }
            func remember(_ kind: Kind, key: String, image: Int) { cached[key] = image }
            static func decode(_ url: URL, maxSide: CGFloat) -> Int? { Int(maxSide) }
            func coalesce(_ key: String, priority: TaskPriority = .userInitiated, trace: String, _ work: () async -> Int?) async -> Int? {
                await work()
            }
            func loadPreview(roll: Roll, frame: Int, priority: TaskPriority) async {
                warmed.append(frame)
            }
            func warmupCover(of roll: Roll, priority: TaskPriority = .utility) async { COVER }
            func loadDisplay(key: String, url: URL, maxSide: CGFloat = 1200, fallback: URL? = nil,
                             cacheResult: Bool = true) async -> UIImage? { DISPLAY }
        }
        let store = Images()
        let url = URL(fileURLWithPath: "/fixture")
        let display = await store.loadDisplay(key: "display", url: url)
        let zoom = await store.loadDisplay(key: "zoom", url: url, maxSide: 2560, cacheResult: false)
        assert(zoom == 2560 && display == 1200 && store.cached == ["display":1200])
        await store.warmupCover(of: Roll())
        assert(store.warmed == [0,1])
        store.canWarmCovers = false
        await store.warmupCover(of: Roll())
        assert(store.warmed == [0,1])
        await store.warmupCover(of: Roll(frames: [9]), priority: .userInitiated)
        assert(store.warmed == [0,1,9])
        print("cache policy passed")
        """.replace("COVER", method(model, "warmupCover")).replace("DISPLAY", method(model, "loadDisplay"))
        self.assertIn("cache policy passed", self.swift(code))

    def test_macro_requires_a_fresh_approach_and_suppressed_icon_tracks_distance(self):
        code = """
        import Foundation
        struct MacroGate { GATE }
        var gate = MacroGate()
        var suppressed = false
        func sample(_ t: Double, _ lens: Float, ultra: Bool = false, hunting: Bool = false) {
            _ = gate.update(now: t, onUltra: ultra, lens: lens, hunting: hunting, suppressed: suppressed)
        }
        sample(0, 0.1)
        sample(0.2, 0.6)
        sample(0.4, 0.1)
        sample(0.6, 0.15)
        assert(!gate.allowed)
        sample(0.71, 0.15)
        assert(gate.allowed)
        sample(1, 0.9, ultra: true)
        sample(2, 0.9, ultra: true)
        sample(3, 0.6, hunting: true)
        assert(!gate.allowed && !gate.near)
        sample(3.1, 0.1)
        sample(3.39, 0.1)
        assert(!gate.allowed)
        sample(3.41, 0.1)
        assert(gate.allowed)
        sample(3.5, 0.6, ultra: true)
        suppressed = true
        sample(3.55, 0.6, ultra: true)
        sample(3.6, 0.12)
        assert(!gate.allowed && gate.near)
        sample(3.7, 0.55)
        assert(!gate.near && !gate.allowed)
        sample(5, 0.1)
        sample(5.31, 0.1)
        assert(gate.near && !gate.allowed)
        suppressed = false
        sample(5.32, 0.1)
        assert(gate.allowed && gate.near)
        gate.reset()
        assert(!gate.allowed && !gate.near)
        print("macro gate passed")
        """.replace("GATE", block(source("Camera/CameraSession.swift"), "struct MacroGate "))
        self.assertIn("macro gate passed", self.swift(code))

    def test_legacy_meter_releases_slow_shutter_and_tracks_scene_changes(self):
        code = """
        import Foundation
        struct PriorityExposure { PAIR }
        func target(_ t: Double, _ iso: Float, _ offset: Float,
                    gain: Float? = 400, time: Double? = nil, ev: Float = 0) -> PriorityExposure {
            PriorityExposure.metered(seconds: t, iso: iso, offset: offset, bias: 0, ev: ev,
                                     fixedSeconds: time, fixedISO: gain)!
        }
        let released = target(1, 400, 0)
        assert(released.seconds <= 1.0/24 && released.iso == 400)
        let normal = target(1, 400, 7)
        assert(abs(normal.seconds - 1.0/128) < 0.00001)
        let newISO = target(normal.seconds, 400, 0, gain: 800)
        assert(newISO.iso == 800 && newISO.seconds == normal.seconds / 2)
        assert(target(normal.seconds, 400, -1).seconds == normal.seconds * 2)
        let faster = target(normal.seconds, 400, 0, gain: nil, time: 1.0/256)
        assert(faster.iso == 800 && faster.seconds == 1.0/256)
        assert(target(normal.seconds, 400, 0, ev: 1).seconds == normal.seconds * 2)
        print("meter passed")
        """.replace("PAIR", block(source("Camera/CameraSession.swift"), "struct PriorityExposure "))
        self.assertIn("meter passed", self.swift(code))

    def test_manual_changes_submit_one_complete_value_and_auto_releases_all_locks(self):
        app = source("AppModel.swift")
        camera = source("Camera/CameraSession.swift")
        code = """
        import Foundation
        import CoreMedia
        final class CameraSession {
            struct Controls: Equatable { CONTROLS }
            var values: [Controls] = []
            var apertureStops: [Float] = [1.48, 1.8, 2.8, 4]
            static func clampLens(_ pos: Float) -> Float { CLAMP }
            func setControls(_ controls: Controls) { values.append(controls) }
        }
        struct ShutterSpeed { var denominator: Int32 = 125 }
        struct Roll { var iso = 400 }
        struct BodySpy {
            enum Action { case mode }
            var touches: [Int] = []
            mutating func touch(_ action: Action, on tier: Int) { touches.append(tier) }
        }
        final class Model {
            var bodyHistory = BodySpy()
            let tier = 2
            var currentRoll: Roll? = Roll()
            let camera = CameraSession()
            var shutter = ShutterSpeed()
            var ev: Float = 1, focusLens: Float = 1
            var manualMode = false, isoAuto = true, shutterAuto = true, focusAuto = true
            var isoValue = 400
            var aperture: Float?
            func persistSoon() {}
            func applyExposureMode(restoring: Bool = false) { APPLY }
            func setManualMode(_ on: Bool) { MODE }
            func setISO(_ value: Int) { PICK }
            func setAperture(_ value: Float?) { IRIS }
            func setFocusLens(_ value: Float) { FOCUS }
        }
        let m = Model()
        m.setAperture(1.8)
        assert(m.aperture == nil && m.camera.values.isEmpty)
        m.setManualMode(true)
        m.setManualMode(true)
        assert(m.bodyHistory.touches == [m.tier])
        m.setISO(800)
        m.setFocusLens(0.25)
        m.setFocusLens(0.25)
        assert(m.camera.values.count == 3)
        assert(m.camera.values.last == .init(iso: 800, lens: 0.25, ev: 1))
        m.setAperture(1.8)
        m.setAperture(3)
        m.setAperture(.nan)
        assert(m.camera.values.count == 4 && m.camera.values.last?.aperture == 1.8)
        m.setAperture(nil)
        assert(m.camera.values.last == .init(iso: 800, lens: 0.25, ev: 1))
        m.setAperture(4)
        m.shutterAuto = false
        m.applyExposureMode()
        assert(m.camera.values.last?.shutter == CMTime(value: 1, timescale: 125))
        m.setManualMode(false)
        assert(m.bodyHistory.touches == [m.tier, m.tier])
        assert(m.isoAuto && m.shutterAuto && m.focusAuto && m.aperture == nil)
        assert(m.camera.values.last == .init(ev: 1))
        print("controls passed")
        """.replace("CONTROLS", block(camera, "struct Controls:")).replace(
            "CLAMP", method(camera, "clampLens")).replace("APPLY", method(app, "applyExposureMode")).replace(
            "MODE", method(app, "setManualMode")).replace("PICK", method(app, "setISO")).replace(
            "FOCUS", method(app, "setFocusLens")).replace("IRIS", method(app, "setAperture"))
        self.assertIn("controls passed", self.swift(code))

    def test_shutter_waiting_for_manual_settings_completes_once_or_cancels(self):
        camera = source("Camera/CameraSession.swift")
        code = """
        import Foundation
        enum Readiness { case ready, busy }
        final class Output { var captureReadiness = Readiness.busy }
        final class Camera: @unchecked Sendable {
            let queue = DispatchQueue(label: "camera-test")
            let photoOutput = Output()
            struct WaitingShutter { WAITING }
            var waitingShutter: WaitingShutter?
            var controlsFailed = false, exposurePending = true, lensLockInFlight = true
            var shots = 0, rejected = 0
            func submitIfReady() { READY }
            func cancelWaitingShutter() { CANCEL }
            func tap() {
                waitingShutter = WaitingShutter(deadline: .now() + 1, submit: { self.shots += 1 },
                                                reject: { self.rejected += 1 })
            }
        }
        let c = Camera()
        c.queue.sync {
            c.tap()
            c.photoOutput.captureReadiness = .ready
            c.submitIfReady()
            c.exposurePending = false
            c.submitIfReady()
            assert(c.shots == 0)
            c.lensLockInFlight = false
            c.submitIfReady()
            c.submitIfReady()
            c.cancelWaitingShutter()
            assert(c.shots == 1 && c.rejected == 0)
            c.tap()
            c.photoOutput.captureReadiness = .busy
            c.submitIfReady()
            c.cancelWaitingShutter()
            c.photoOutput.captureReadiness = .ready
            c.submitIfReady()
            c.cancelWaitingShutter()
            assert(c.shots == 1 && c.rejected == 1)
        }
        print("ready gate passed")
        """.replace("WAITING", block(camera, "struct WaitingShutter ")).replace(
            "READY", method(camera, "submitIfReady")).replace("CANCEL", method(camera, "cancelWaitingShutter"))
        self.assertIn("ready gate passed", self.swift(code))

    def test_lost_control_callbacks_verify_readback_and_retry_only_once(self):
        camera = source("Camera/CameraSession.swift")
        code = """
        import Foundation
        import CoreMedia
        enum PerformanceTrace {
            static func makeID() -> Int { 0 }
            static func event(_ name: StaticString, id: Int) {}
        }
        final class Scheduler {
            var expired: (() -> Void)?
            func asyncAfter(deadline: DispatchTime, execute: @escaping () -> Void) { expired = execute }
        }
        final class AVCaptureDevice {
            enum Mode { case locked, custom }
            var focusMode = Mode.locked, exposureMode = Mode.custom
            var exposureDuration = CMTime(value: 1, timescale: 125)
            var iso: Float = 400, lensPosition: Float = 0.5, exposureTargetBias: Float = 0
            var lensAperture: Float = 1.8
        }
        final class Camera {
            enum PendingControl { PENDING }
            struct Controls { var lens: Float? }
            let queue = Scheduler()
            let session = (isInterrupted: false, running: true)
            var device: AVCaptureDevice? = AVCaptureDevice()
            var requested = Controls(lens: 0.5), applied: Controls? = nil
            var activeCaptureID: Int?
            var exposureTicket = 1, focusTicket = 1
            var exposurePending = true, lensLockInFlight = false, wantsRunning = true
            var controlsFailed = false, retriedMissingCallback = false
            var retries = 0, cancelled = 0, ready = 0
            func publishControlReadiness() {
                if !controlsFailed && !exposurePending && !lensLockInFlight { ready += 1 }
            }
            func scheduleMeterUpdate() {}
            func cancelWaitingShutter() { cancelled += 1 }
            func invalidateControls() {
                exposurePending = false; lensLockInFlight = false
                exposureTicket += 1; focusTicket += 1
            }
            func applyControls() { retries += 1 }
            func completeFocus(ticket: Int, position: Float) { FOCUS }
            func completeExposure(ticket: Int) { EXPOSURE }
            func watchControl(_ control: PendingControl, ticket: Int, device: AVCaptureDevice) { WATCH }
        }
        let c = Camera()
        let target = Camera.PendingControl.custom(seconds: 0.008, iso: 400)
        c.watchControl(target, ticket: 1, device: c.device!)
        c.queue.expired!()
        c.completeExposure(ticket: 1)
        assert(c.ready == 1 && !c.exposurePending && c.retries == 0)
        c.lensLockInFlight = true
        c.watchControl(.focus(0.5), ticket: 1, device: c.device!)
        c.queue.expired!()
        assert(!c.lensLockInFlight && c.ready == 2)
        c.lensLockInFlight = true
        c.watchControl(.focus(0.7), ticket: 1, device: c.device!)
        c.focusTicket += 1
        c.queue.expired!()
        assert(c.lensLockInFlight && c.retries == 0)
        c.watchControl(.focus(0.7), ticket: 2, device: c.device!)
        c.queue.expired!()
        assert(c.cancelled == 1 && c.retries == 1 && !c.lensLockInFlight)
        c.exposurePending = true
        c.watchControl(.bias(1), ticket: c.exposureTicket, device: c.device!)
        c.queue.expired!()
        assert(c.cancelled == 2 && c.retries == 1 && !c.exposurePending && c.controlsFailed)
        let iris = Camera()
        iris.watchControl(.custom(seconds: nil, iso: nil, aperture: 4), ticket: 1, device: iris.device!)
        iris.queue.expired!()
        assert(iris.ready == 0 && iris.cancelled == 1 && iris.retries == 1)
        print("watchdog passed")
        """.replace("PENDING", block(camera, "enum PendingControl ")).replace(
            "FOCUS", method(camera, "completeFocus")).replace("EXPOSURE", method(camera, "completeExposure")).replace(
            "WATCH", method(camera, "watchControl"))
        self.assertIn("watchdog passed", self.swift(code))

    def test_index_writer_handles_reordered_and_changed_rolls_and_failed_commits(self):
        code = source("Models.swift") + """
        func L(_ key: String) -> String { key }
        struct FilmRecipe { let name: String }
        """ + source("Performance/PerformanceTrace.swift") + source("Performance/LibraryIndexWriter.swift") + """
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let primary = root.appendingPathComponent("store.json")
        let backup = root.appendingPathComponent("backup.json")
        var roll = Roll(id: UUID(), filmId: "测试 / 🎞", iso: 400, capacity: 36, shotCount: 0,
            state: .shooting, grain: .fine, leak: .off, diffusion: .off, dateStamp: false,
            rollSeed: 12, loadedAt: Date(), rewindAt: nil, developedAt: nil,
            leaderConsumed: true, armed: false, frames: [])
        var store = PersistStore(rolls: [roll], currentRollId: roll.id, flashOn: false,
            soundOn: false, hapticOn: false, hasSeenHint: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        let writer = LibraryIndexWriter()
        func disk(_ url: URL) -> Data { try! Data(contentsOf: url) }
        let first = try encoder.encode(store)
        let a = writer.submit(store, url: primary, backup: backup)
        store.rolls[0].armed = true
        let second = try encoder.encode(store)
        let previousStore = store
        let b = writer.submit(store, url: primary, backup: backup)
        assert(a.wait() == nil && b.wait() == nil)
        assert(disk(primary) == second && disk(backup) == first)
        roll.id = UUID()
        store.rolls.insert(roll, at: 0)
        store.rolls[1].frames = [Frame(id: UUID(), index: 1, shotAt: Date(),
            fileName: "001.neg", posFileName: nil, leakStrength: 0, leakAngle: 0, leakHue: 0, developed: false)]
        let third = try encoder.encode(store)
        var warm = LibraryIndexEncoder()
        try warm.prewarm(store.rolls.prefix(1))
        assert(try! warm.encode(store) == third)
        var changed = store
        changed.rolls[0].armed.toggle()
        changed.rolls.removeLast()
        try warm.prewarm(store.rolls[...])
        assert(try! warm.encode(changed) == encoder.encode(changed))
        writer.restore(previousStore, primary: second)
        writer.trim()
        writer.prewarmForLoad()
        writer.prewarmForLoad()
        assert(writer.submit(previousStore, url: primary, backup: backup).wait() == nil)
        assert(disk(primary) == second && disk(backup) == first)
        writer.cancelPrewarm()
        writer.restore(previousStore, primary: second)

        assert(writer.submit(store, url: root, backup: backup).wait() != nil)
        assert(disk(primary) == second)
        assert(writer.submit(store, url: primary, backup: backup).wait() == nil)
        assert(disk(primary) == third && disk(backup) == second)
        writer.trim()
        store.rolls.removeAll()
        let empty = try encoder.encode(store)
        assert(writer.submit(store, url: primary, backup: backup).wait() == nil)
        assert(disk(primary) == empty && disk(backup) == third)
        // A staged load does not consume quota or overwrite the primary on failure.
        store.currentRollId = nil
        store.loadsThisMonth = 2
        store.manualSettings = ManualSettings(iso: 800, ev: 1)
        var draft = store
        var load = LibraryEdit.load(roll)
        assert(load.stage(in: &draft))
        assert(draft.currentRollId == roll.id && draft.loadsThisMonth == 3 && draft.rolls == [roll])
        assert(draft.manualSettings?.iso == nil && draft.manualSettings?.ev == 1)
        assert(!load.stage(in: &draft))
        assert(writer.submit(draft, url: root, backup: backup).wait() != nil)
        assert(store.rolls.isEmpty && store.loadsThisMonth == 2 && store.manualSettings?.iso == 800)
        assert(disk(primary) == empty)
        var guide = roll
        guide.isTutorial = true
        var lesson = LibraryEdit.load(guide)
        var tutorial = store
        assert(lesson.stage(in: &tutorial) && tutorial.guideRollID == roll.id && tutorial.loadsThisMonth == 2)
        let ready = Date()
        var send = LibraryEdit.submit(roll.id, ready)
        assert(!send.stage(in: &draft))
        draft.rolls[0].state = .canDevelop
        assert(send.stage(in: &draft) && !send.stage(in: &draft))
        assert(draft.rolls[0].state == .waiting && draft.rolls[0].developReadyAt == ready)
        var exposed = previousStore.rolls[0]
        exposed.capacity = 1
        exposed.shotCount = 2
        exposed.frames = (1...2).map { Frame(id: UUID(), index: $0, shotAt: ready,
            fileName: "frame.neg", posFileName: nil, leakStrength: 0, leakAngle: 0, leakHue: 0, developed: false) }
        var shot = LibraryEdit.shot(exposed)
        var capture = previousStore
        assert(shot.stage(in: &capture))
        guard case .shot(let stamped) = shot else { fatalError() }
        assert(stamped.returnTicket == true && capture.returnTicketIssued == true && capture.rolls[0] == stamped)
        var repeatShot = LibraryEdit.shot(exposed)
        assert(repeatShot.stage(in: &capture) && capture.rolls[0].returnTicket != true)
        print("ordered commits passed")
        """
        self.assertIn("ordered commits passed", self.swift(code))

    def test_reader_stops_after_primary_and_recovers_corrupt_or_missing_primary(self):
        code = source("Performance/StoreReader.swift") + """
        struct Payload: Codable { let value: Int }
        enum Missing: Error { case file }
        let primary = URL(fileURLWithPath: "/unused/primary")
        let backup = URL(fileURLWithPath: "/unused/backup")
        let valid = Data(#"{"value":7}"#.utf8)
        var reads: [URL] = []
        let first = StoreReader.firstValid(Payload.self, urls: [primary, backup],
            decoder: JSONDecoder()) { url in
                reads.append(url); return valid
            }
        assert(reads == [primary] && first?.value.value == 7)
        assert(first?.data == valid && first?.url == primary)
        for corrupt in [false, true] {
            reads = []
            let recovered = StoreReader.firstValid(Payload.self, urls: [primary, backup],
                decoder: JSONDecoder()) { url in
                    reads.append(url)
                    if url == primary {
                        if corrupt { return Data("broken".utf8) }
                        throw Missing.file
                    }
                    return valid
                }
            assert(reads == [primary, backup] && recovered?.url == backup)
        }
        let missing = StoreReader.firstValid(Payload.self, urls: [primary, backup],
            decoder: JSONDecoder()) { _ in throw Missing.file }
        assert(missing == nil)
        print("reader passed")
        """
        self.assertIn("reader passed", self.swift(code))

    def test_bounded_workers_finish_and_never_exceed_the_limit(self):
        code = source("Performance/BoundedWorkQueue.swift") + """
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var active = 0
            var peak = 0
            func begin() { lock.withLock { active += 1; peak = max(peak, active) } }
            func end() { lock.withLock { active -= 1 } }
        }
        let counter = Counter()
        let queue = BoundedWorkQueue(name: "test", maximumConcurrentOperations: 2)
        let result = await withTaskGroup(of: Int?.self, returning: [Int].self) { group in
            for i in 0..<24 {
                group.addTask {
                    await queue.run {
                        counter.begin(); defer { counter.end() }
                        Thread.sleep(forTimeInterval: 0.003)
                        return i
                    }
                }
            }
            var values: [Int] = []
            for await value in group { if let value { values.append(value) } }
            return values.sorted()
        }
        assert(result == Array(0..<24))
        assert(counter.peak <= 2 && counter.active == 0)
        print("workers passed")
        """
        self.assertIn("workers passed", self.swift(code))

    def test_cancellation_before_execution_and_while_running_does_not_hang(self):
        code = source("Performance/BoundedWorkQueue.swift") + """
        let queue = BoundedWorkQueue(name: "cancel", maximumConcurrentOperations: 1)
        let cancelled = Task { @MainActor in await queue.run { 99 } }
        cancelled.cancel()
        let skipped = await cancelled.value
        assert(skipped == nil)

        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let running = Task {
            await queue.run { started.signal(); release.wait(); return 1 }
        }
        await Task.detached { started.wait() }.value
        running.cancel()
        release.signal()
        let abandoned = await running.value
        assert(abandoned == nil)
        let next = await queue.run { 2 }
        assert(next == 2)
        print("cancel passed")
        """
        self.assertIn("cancel passed", self.swift(code))

    def test_priority_escalation_shares_one_task_and_waiter_finishes_once(self):
        text = source("AppModel.swift")
        start = method(text, "start")
        end = method(text, "end")
        waiter = block(text, "private final class ImageWaiter:")
        code = """
        import Foundation
        typealias UIImage = Int
        final class Counter: @unchecked Sendable {
            let lock = NSLock(); var count = 0
            func increment() { lock.withLock { count += 1 } }
        }
        final class Waiter: @unchecked Sendable { WAITER }
        final class Harness {
            let lock = NSLock()
            var nextGeneration = 0
            struct Inflight {
                let gen: Int
                let task: Task<UIImage?, Never>
                var waiters: Int
            }
            var inflight: [String: Inflight] = [:]
            func start(_ key: String, priority: TaskPriority,
                work: @escaping @Sendable () async -> UIImage?) -> Inflight { START }
            func end(_ key: String, gen: Int) { END }
        }
        let h = Harness()
        let count = Counter()
        let first = h.start("same", priority: .utility) {
            count.increment()
            try? await Task.sleep(for: .milliseconds(15))
            return 7
        }
        let second = h.start("same", priority: .userInitiated) {
            count.increment(); return 8
        }
        assert(first.gen == second.gen && second.waiters == 2)
        let a = await first.task.value
        let b = await second.task.value
        assert(a == 7 && b == 7 && count.count == 1)
        h.end("same", gen: first.gen); h.end("same", gen: second.gen)
        assert(h.inflight.isEmpty)

        let waiter = Waiter()
        let once = Counter()
        DispatchQueue.concurrentPerform(iterations: 100) { _ in
            waiter.finish { once.increment() }
        }
        assert(once.count == 1)
        print("sharing passed")
        """.replace("WAITER", waiter).replace("START", start).replace("END", end)
        self.assertIn("sharing passed", self.swift(code))

    def test_purge_does_not_hold_the_lock_during_synchronous_cancellation_handlers(self):
        text = source("AppModel.swift")
        purge = method(text, "purge")
        prefix = block(text, "func purge(prefix:")
        code = """
        import Foundation
        final class Cache {
            func removeAllObjects() {}
            func removeObject(forKey: NSString) {}
        }
        final class Harness: @unchecked Sendable {
            struct Inflight { let task: Task<Int?, Never> }
            let lock = NSLock()
            var inflight: [String: Inflight] = [:]
            var previewKeys: Set<String> = ["roll-a/1"]
            var displayKeys: Set<String> = ["roll-a/1"]
            var negativeKeys: Set<String> = ["roll-a/1"]
            let previews = Cache(), displays = Cache(), negatives = Cache()
            var cancellations = 0
            func purge() { PURGE_BODY }
            func purge(prefix: String) { PREFIX_BODY }
        }
        for prefixOnly in [false, true] {
            let h = Harness()
            let started = DispatchSemaphore(value: 0)
            let task = Task.detached { () -> Int? in
                await withTaskCancellationHandler {
                    started.signal()
                    try? await Task.sleep(for: .seconds(30))
                    return nil
                } onCancel: {
                    h.lock.withLock { h.cancellations += 1 }
                }
            }
            h.inflight["p:roll-a/1"] = Harness.Inflight(task: task)
            await Task.detached { started.wait() }.value
            if prefixOnly { h.purge(prefix: "roll-a") } else { h.purge() }
            _ = await task.value
            assert(h.cancellations == 1 && h.inflight.isEmpty && h.previewKeys.isEmpty)
        }
        print("purge passed")
        """.replace("PURGE_BODY", purge).replace("PREFIX_BODY", prefix)
        self.assertIn("purge passed", self.swift(code))

    def test_repeated_photo_configuration_only_prepares_on_actual_changes(self):
        camera = source("Camera/CameraSession.swift")
        body = method(camera, "applyPhotoConfiguration")
        publish = method(camera, "publishRAWStatus").replace("DispatchQueue.main.async", "deliver")
        raw_type = block(camera, "private var appleRawType: OSType?")
        code = """
        import Foundation
        enum AVCapturePhotoOutput {
            enum QualityPrioritization: Equatable { case speed, balanced }
            static func isAppleProRAWPixelFormat(_ value: UInt32) -> Bool { value == 2 }
        }
        final class Output {
            var availableRawPhotoPixelFormatTypes: [UInt32] = [1, 2]
            var isAppleProRAWSupported = true
            var rawWrites = 0, qualityWrites = 0
            var isAppleProRAWEnabled = false { didSet { rawWrites += 1 } }
            var maxPhotoQualityPrioritization: AVCapturePhotoOutput.QualityPrioritization = .speed {
                didSet { qualityWrites += 1 }
            }
        }
        final class Session { var isRunning = false }
        final class Harness {
            let queue = DispatchQueue(label: "photo-config")
            let photoOutput = Output()
            let session = Session()
            var cameraAvailable = true
            var proRAWEnabled = false
            var proRAWSupported = false, proRAWActive = false
            var publishedRAW: (supported: Bool, active: Bool)?
            var appleRawType: UInt32? { RAW_TYPE }
            func deliver(_ block: () -> Void) { block() }
            func publishRAWStatus() { PUBLISH }
            var prepares = 0
            func prepareCapture() { prepares += 1 }
            func applyPhotoConfiguration() { BODY }
        }
        let h = Harness()
        h.queue.sync {
            h.applyPhotoConfiguration()
            assert(h.prepares == 0 && h.photoOutput.rawWrites == 0)
            assert(h.proRAWSupported && !h.proRAWActive)
            h.proRAWEnabled = true
            h.applyPhotoConfiguration()
            assert(h.prepares == 0 && h.photoOutput.rawWrites == 1)
            assert(h.proRAWActive)
            h.photoOutput.availableRawPhotoPixelFormatTypes = [1]
            h.publishRAWStatus()
            assert(h.proRAWSupported && !h.proRAWActive)
            h.photoOutput.isAppleProRAWSupported = false
            h.publishRAWStatus()
            assert(h.proRAWSupported && !h.proRAWActive)
            h.photoOutput.isAppleProRAWSupported = true
            h.photoOutput.availableRawPhotoPixelFormatTypes = [2]
            h.publishRAWStatus()
            assert(h.proRAWActive)
            h.session.isRunning = true
            h.prepareCapture() // requestAndRun prepares once after startRunning.
            for _ in 0..<10 { h.applyPhotoConfiguration() }
            assert(h.prepares == 1 && h.photoOutput.rawWrites == 1)
            h.proRAWEnabled = false
            h.applyPhotoConfiguration()
            assert(h.prepares == 2 && h.photoOutput.rawWrites == 2)
            for _ in 0..<10 { h.applyPhotoConfiguration() }
            assert(h.prepares == 2 && h.photoOutput.qualityWrites == 2)
        }
        assert(!h.proRAWActive)
        let unsupported = Harness()
        unsupported.queue.sync {
            unsupported.proRAWEnabled = true
            unsupported.photoOutput.isAppleProRAWSupported = false
            unsupported.applyPhotoConfiguration()
            assert(!unsupported.proRAWSupported && !unsupported.proRAWActive)
        }
        print("configuration passed")
        """.replace("BODY", body).replace("RAW_TYPE", raw_type).replace("PUBLISH", publish)
        self.assertIn("configuration passed", self.swift(code))

    def test_unchanged_focus_signals_do_not_enqueue_repeated_ui_work(self):
        body = method(source("Camera/CameraSession.swift"), "publishMacroControl")
        body = body.replace("DispatchQueue.main.async", "publish")
        code = """
        import Foundation
        final class Harness {
            var zoomFactor: CGFloat = 1
            var publishedMacro: (zoom: CGFloat, visible: Bool, locked: Bool, primary: ObjectIdentifier?)?
            var currentZoom: CGFloat = 1
            var macroControlVisible = false
            var macroLocked = false
            var apertureReads = 0
            var count = 0
            func refreshApertures() { apertureReads += 1 }
            func publish(_ block: () -> Void) { count += 1; block() }
            func publishMacroControl(visible: Bool, locked: Bool, primary: ObjectIdentifier? = nil) { BODY }
        }
        let h = Harness()
        for _ in 0..<1000 { h.publishMacroControl(visible: false, locked: false) }
        assert(h.count == 1)
        h.publishMacroControl(visible: true, locked: false)
        h.publishMacroControl(visible: true, locked: true)
        h.zoomFactor = 2
        h.publishMacroControl(visible: true, locked: true)
        assert(h.count == 4 && h.currentZoom == 2 && h.macroLocked)
        for _ in 0..<1000 { h.publishMacroControl(visible: true, locked: true) }
        assert(h.count == 4 && h.apertureReads == 4)
        let wide = NSObject(), tele = NSObject()
        for lens in [wide, wide, tele, tele, wide] {
            h.publishMacroControl(visible: true, locked: true, primary: ObjectIdentifier(lens))
        }
        assert(h.count == 7 && h.apertureReads == 7)
        print("signals passed")
        """.replace("BODY", body)
        self.assertIn("signals passed", self.swift(code))

    def test_url_metadata_export_preserves_pixels_and_metadata(self):
        renderer = source("Film/FilmRenderer.swift").replace(
            "import UIKit", "import Foundation\nimport CoreGraphics"
        )
        stubs = """
        struct Frame {
            struct Position { let latitude: Double; let longitude: Double }
            var iso: Float?; var shutter: Double?; var shotAt = Date(); var position: Position?
        }
        struct FilmRecipe { var name: String }
        """
        TEMP_ROOT.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="metadata-quality-", dir=TEMP_ROOT) as directory:
            code = renderer + stubs + """
            let space = CGColorSpace(name: CGColorSpace.displayP3)!
            let context = CGContext(data: nil, width: 32, height: 24,
                bitsPerComponent: 8, bytesPerRow: 32 * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(red: 0.7, green: 0.2, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
            let image = context.makeImage()!
            let buffer = NSMutableData()
            let destination = CGImageDestinationCreateWithData(buffer, "public.jpeg" as CFString, 1, nil)!
            let properties: [CFString: Any] = [
                kCGImagePropertyExifDictionary: [
                    kCGImagePropertyExifFNumber: 2.8,
                    kCGImagePropertyExifISOSpeedRatings: [400],
                    kCGImagePropertyExifExposureTime: 0.008,
                    kCGImagePropertyExifDateTimeOriginal: "2026:12:20 11:22:33"
                ],
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 35.25,
                    kCGImagePropertyGPSLatitudeRef: "N",
                    kCGImagePropertyGPSLongitude: 117.75,
                    kCGImagePropertyGPSLongitudeRef: "E"
                ],
                kCGImageDestinationLossyCompressionQuality: 0.92
            ]
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            assert(CGImageDestinationFinalize(destination))
            let original = buffer as Data
            let url = URL(fileURLWithPath: DIRECTORY).appendingPathComponent("source.jpg")
            try original.write(to: url)
            let baseline = FilmRenderer.stampExport(original, like: original)
            let optimized = FilmRenderer.stampExport(original, likeURL: url)
            func pixels(_ data: Data) -> Data {
                let source = CGImageSourceCreateWithData(data as CFData, nil)!
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
                return image.dataProvider!.data! as Data
            }
            assert(pixels(baseline) == pixels(optimized))
            let old = CGImageSourceCreateWithData(baseline as CFData, nil)!
            let new = CGImageSourceCreateWithData(optimized as CFData, nil)!
            let a = CGImageSourceCopyPropertiesAtIndex(old, 0, nil)! as NSDictionary
            let b = CGImageSourceCopyPropertiesAtIndex(new, 0, nil)! as NSDictionary
            assert(a.isEqual(b))
            assert(b[kCGImagePropertyGPSDictionary] != nil)
            let other = url.deletingLastPathComponent().appendingPathComponent("other.jpg")
            func pair(_ latitude: Double, _ longitude: Double) throws -> Data {
                let frame = Frame(position: .init(latitude: latitude, longitude: longitude))
                let print = FilmRenderer.stamp(original, original: original, frame: frame, recipe: nil)
                try print.write(to: other)
                return FilmRenderer.stampExport(original, likeURL: url, pairedWith: other)
            }
            func gps(_ data: Data) -> [CFString: Any]? {
                let source = CGImageSourceCreateWithData(data as CFData, nil)!
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
                return props[kCGImagePropertyGPSDictionary] as? [CFString: Any]
            }
            // Exercise both the untouched JPEG and the metadata-stamped path.
            assert(FilmRenderer.containsGPS([url]))
            assert(FilmRenderer.removingGPS(Data([0,1,2])) == nil)
            for input in [original, optimized] {
                let clean = FilmRenderer.removingGPS(input)!
                assert(gps(clean) == nil && gps(input) != nil)
                assert(pixels(clean) == pixels(input))
                let src = CGImageSourceCreateWithData(clean as CFData, nil)!
                let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil)! as NSDictionary
                let exif = props[kCGImagePropertyExifDictionary] as! NSDictionary
                assert(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:20 11:22:33")
                try clean.write(to: other)
                assert(!FilmRenderer.containsGPS([other]))
                assert(FilmRenderer.containsGPS([other, url]))
                assert(gps(FilmRenderer.removingGPS(clean)!) == nil)
            }
            let near = try pair(35.25089, 117.75)
            assert(gps(near)?[kCGImagePropertyGPSLatitude] as? Double == 35.25)
            let far = try pair(35.25091, 117.75)
            assert(gps(far) == nil)
            let withoutGPS = try pair(-35.25, -117.75)
            let single = FilmRenderer.stampExport(original, likeURL: other)
            assert(gps(single)?[kCGImagePropertyGPSLatitudeRef] as? String == "S")
            assert(gps(single)?[kCGImagePropertyGPSLongitudeRef] as? String == "W")
            try withoutGPS.write(to: other)
            assert(gps(FilmRenderer.stampExport(original, likeURL: url, pairedWith: other)) == nil)
            assert(gps(FilmRenderer.stampExport(original, likeURL: other, pairedWith: url)) == nil)
            let stripped = CGImageSourceCreateWithData(withoutGPS as CFData, nil)!
            let c = CGImageSourceCopyPropertiesAtIndex(stripped, 0, nil)! as NSDictionary
            assert(c[kCGImagePropertyGPSDictionary] == nil)
            assert(c[kCGImagePropertyExifDictionary] as? NSDictionary == b[kCGImagePropertyExifDictionary] as? NSDictionary)
            assert(pixels(withoutGPS) == pixels(optimized))
            print("quality passed")
            """.replace("DIRECTORY", json.dumps(directory))
            self.assertIn("quality passed", self.swift(code))


if __name__ == "__main__":
    unittest.main()
