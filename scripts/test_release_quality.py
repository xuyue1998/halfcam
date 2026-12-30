"""Release regressions.

Runtime tests execute production Foundation-only method bodies in small Swift
harnesses. They do not replace iPhone camera, Photos, GPU or StoreKit testing.
"""

from pathlib import Path
import json
import re
import shutil
import subprocess
import tempfile
import unittest

from test_camera_session import method
from test_crash_safety import TEMP_ROOT


ROOT = Path(__file__).resolve().parents[1]


def source(path):
    return (ROOT / "HalfCam" / path).read_text()


def block(text, marker):
    start = text.index("{", text.index(marker))
    depth = 1
    for end in range(start + 1, len(text)):
        depth += (text[end] == "{") - (text[end] == "}")
        if depth == 0:
            return text[start + 1:end]
    raise AssertionError(marker)


class ReleaseQualityChecks(unittest.TestCase):
    def test_album_delete_is_explicit_and_confirmed(self):
        album = source("Album/AlbumView.swift")
        entry = method(album, "entry")
        self.assertNotIn("DragGesture", entry)
        self.assertNotIn("onLongPressGesture", entry)
        actions = block(album, "private struct RollActions")
        self.assertIn('Image(systemName: "trash")', actions)
        self.assertIn('accessibilityIdentifier("album.deleteRoll")', actions)
        self.assertIn(".disabled(model.exportBusy)", actions)
        self.assertIn("roll.id != model.guideRollID", actions)
        self.assertNotIn("deleteAlbumRoll", actions)
        confirm = block(album, "if let roll = pendingDelete")
        self.assertIn("model.deleteAlbumRoll(roll.id)", confirm)
        self.assertIn("cancel: { pendingDelete = nil }", confirm)

    def test_moving_tray_drags_use_stable_coordinates(self):
        pull = block(source("RootView.swift"), "static func pull(")
        self.assertIn("DragGesture(minimumDistance: 12, coordinateSpace: .global)", pull)
        self.assertIn("close(value.velocity.height)", pull)
        for path, view, marker, offset in (
            ("Album/AlbumView.swift", "struct AlbumView:", "private var hatchDrag:", "hatchY"),
            ("Album/DarkboxView.swift", "struct DarkboxView:", "private var hatchDrag:", "hatchY"),
            ("Album/AlbumView.swift", "struct SettingsPanel:", "private var drag:", "dragY"),
        ):
            with self.subTest(view=view):
                body = block(source(path), view)
                self.assertIn(f"HalfMotion.pull(${offset})", block(body, marker))
                self.assertIn("resetTransaction: Transaction(animation: HalfMotion.restore)", body)

    @unittest.skipUnless(shutil.which("xcrun"), "Apple tools required")
    def test_ios_metal_device_enumeration_is_optional(self):
        for platform in ("iphoneos", "iphonesimulator"):
            with self.subTest(platform=platform):
                archive = ROOT / "vendor/spektralab/ios" / platform / "libspektrafilm_engine.a"
                result = subprocess.run(["nm", "-m", "-u", str(archive)],
                                        capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 0, result.stderr)
                entry_points = [line for line in result.stdout.splitlines()
                                if line.rstrip().endswith("_MTLCopyAllDevices")]
                self.assertTrue(entry_points)
                self.assertTrue(all("weak external" in line for line in entry_points))

    def test_simulator_metal_library_targets_simulator(self):
        library = ROOT / "vendor/spektralab/ios/iphonesimulator/spektrafilm.metallib"
        target = re.search(rb"air64(?:_v\d+)?-apple-ios[\d.]+-simulator", library.read_bytes())
        self.assertIsNotNone(target, "The Metal library must target the iOS simulator")

    @unittest.skipUnless(shutil.which("xcrun"), "Apple tools required")
    def test_simulator_gpu_dispatch_uses_uniform_threadgroups(self):
        archive = ROOT / "vendor/spektralab/ios/iphonesimulator/libspektrafilm_engine.a"
        result = subprocess.run(["nm", "-u", str(archive)], capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue("dispatchThreadgroups_threadsPerThreadgroup_" in result.stdout)
        self.assertFalse("dispatchThreads_threadsPerThreadgroup_" in result.stdout)

    @unittest.skipUnless(shutil.which("nm"), "Apple tools required")
    def test_each_bundled_gpu_backend_calls_the_foreground_gate(self):
        for platform in ("iphoneos", "iphonesimulator"):
            archive = ROOT / "vendor/spektralab/ios" / platform / "libspektrafilm_engine.a"
            symbols = subprocess.check_output(["nm", "-u", str(archive)], text=True, timeout=15)
            self.assertIn("_hc_spk_commit", symbols)
            self.assertIn("_hc_spk_note_metal_error", symbols)

    def test_photo_counter_changes_only_after_successful_write(self):
        body = method(source("AppModel.swift"), "commitShot")
        self.assertLess(body.index("await Task.detached"), body.index("guard let saved else"))
        self.assertLess(body.index("guard let saved else"), body.index("live.frames.append"))
        self.assertIn("live.id == rollId", body)
        self.assertIn("live.shotCount == roll.shotCount", body)
        self.assertNotIn("pendingWrites", source("AppModel.swift"))

    def test_roll_mutations_are_blocked_during_capture(self):
        text = source("AppModel.swift")
        for name in ("wind", "rewind", "forceUnload", "loadRoll", "resetOnboardingForTest"):
            with self.subTest(method=name):
                self.assertIn("!isCapturing", method(text, name))

    def test_capture_delegates_are_request_scoped(self):
        text = source("Camera/CameraSession.swift")
        self.assertIn("guard activeCaptureID == id", method(text, "finishCapture"))
        self.assertIn("let id = photo.resolvedSettings.uniqueID", text)
        self.assertIn("self.capturedPhotoData = data", text)
        self.assertIn("failed ? nil : self.capturedPhotoData", text)
        self.assertIn("self.queue.asyncAfter(deadline: .now() + 60", text)
        self.assertIn("self.wantsRunning = false", method(text, "stop"))
        self.assertIn("self.wantsRunning else", method(text, "requestAndRun"))

    def test_real_devices_do_not_save_simulator_photos(self):
        body = method(source("Camera/CameraSession.swift"), "capture")
        simulator, device = body.split("#if targetEnvironment(simulator)", 1)[1].split("#else", 1)
        self.assertIn("Self.mockJPEG()", simulator)
        self.assertIn("reject()", device.split("#endif", 1)[0])
        self.assertIn("DispatchQueue.main.async { onRejected() }", body)

    def test_shutter_submits_directly_and_expires_before_capture(self):
        view = source("Camera/CameraView.swift")
        self.assertIn("onPress: pressShutter", block(view, "private var shutterButton:"))
        press = method(view, "pressShutter")
        self.assertLess(press.index("model.camera.capture("), press.index('play("shutter", rate:'))
        self.assertIn("onExposureEnded: {", press)
        self.assertNotIn("milliseconds(80)", press)
        capture = method(source("Camera/CameraSession.swift"), "capture")
        self.assertLess(capture.index("DispatchTime.now() <= submitBy"), capture.index("photoOutput.capturePhoto("))
        self.assertIn("let submitBy = DispatchTime.now() +", capture)

    def test_failed_development_does_not_become_success(self):
        text = source("AppModel.swift")
        body = method(text, "runDevelop")
        self.assertNotIn("developProgress = 1", body)
        self.assertIn("stopDevelop(id, issue:", body)
        self.assertLess(body.index("verified.count == roll.frames.count"), body.index(".phase = .completed"))
        self.assertIn("frameId: frame.id", body)
        self.assertNotIn("frames[i]", body)
        self.assertIn("finished.frames.allSatisfy", method(text, "finishRitual"))
        engine = method(source("Film/SpektraEngine.swift"), "render")
        self.assertNotIn("positive: thumb", engine)
        self.assertIn('let positive = try reprint(session, tier: "full"', engine)
        self.assertIn("developRuns[id]?.phase == .completed", method(text, "finishRitual"))

    def test_export_generation_is_bounded_and_checks_missing_frames(self):
        text = source("AppModel.swift")
        body = method(text, "flushDumpGroups")
        self.assertIn("jobs.count == PhotoExport.batchSize", body)
        self.assertIn("batchBytes >= PhotoExport.batchByteLimit", body)
        self.assertIn("jobs.removeAll(keepingCapacity: true)", body)
        self.assertIn("urls.count == ready.count", body)
        self.assertIn("if failed { return .failed }", body)
        compose = method(source("Album/PhotoExport.swift"), "compose")
        self.assertIn("sources.count == urls.count", compose)
        self.assertIn("marks.indices.count == urls.count", compose)
        render = method(source("Album/PhotoExport.swift"), "makeStripJPEG")
        self.assertIn("CGImageSourceGetStatusAtIndex(source.image, 0) == .statusComplete", method(source("Album/PhotoExport.swift"), "drawSource"))
        self.assertIn("guard drawn else { return false }", render)
        self.assertIn("!hasJPEGEndMarker(url)", method(source("Album/PhotoExport.swift"), "readSource"))

    def test_limited_library_and_new_exports_are_not_treated_as_deleted(self):
        body = method(source("AppModel.swift"), "reconcileExportedPrints")
        self.assertNotIn("requestAuthorization", body)
        self.assertEqual(body.count("authorizationStatus(for: .readWrite) == .authorized"), 2)
        self.assertIn("ExportAudit.scan(rolls, fetch: PhotoExport.liveAssetIds)", body)
        audit = block(source("Album/PhotoExport.swift"), "struct ExportAudit:")
        self.assertIn("ids.subtract(fetch(ids))", audit)
        self.assertEqual(audit.count("filter { !missing.contains($0) }"), 2)

    def test_crypto_never_replaces_an_inaccessible_key(self):
        text = source("Film/FrameCrypto.swift")
        self.assertNotIn("SecItemDelete", text)
        self.assertIn("key(createIfMissing: false)", method(text, "open"))
        self.assertIn("status == errSecItemNotFound", method(text, "key"))
        self.assertIn("errSecDuplicateItem", text)
        self.assertIn("defer { lock.unlock() }", method(text, "key"))

    def test_unreadable_store_is_preserved_and_backed_up(self):
        text = source("AppModel.swift")
        persist = method(text, "persist")
        self.assertLess(persist.index("guard !persistenceReadFailed else"), persist.index("indexWriter.submit"))
        self.assertIn("return", persist.split("guard !persistenceReadFailed else")[1].split("}")[0])
        self.assertIn("store.backup.json", method(text, "persist"))
        self.assertIn("store.backup.json", method(text, "load"))
        self.assertIn("persistenceReadFailed = true", method(text, "load"))
        self.assertIn("model.flushPersistence()", source("HalfCamApp.swift"))

    def test_storekit_reentry_refunds_and_unfinished_purchases(self):
        text = source("Store/Entitlements.swift")
        self.assertIn("guard !purchasing", method(text, "buy"))
        self.assertIn("guard !purchasing", method(text, "restore"))
        self.assertIn("guard !refreshing", method(text, "refresh"))
        for name in ("buy", "listen", "reconcileSkipTransactions"):
            delivery = method(text, name)
            self.assertLess(delivery.index("guard let granted = applySkip"), delivery.index("await tx.finish()"))
        self.assertIn("deferredSkipIDs.insert(tx.id)", method(text, "applySkip"))
        self.assertIn("!deferredSkipIDs.contains(tx.id)", method(text, "reconcileSkipTransactions"))
        self.assertNotIn("trim(&skipRevokedIds)", text)
        reconcile = method(text, "reconcileSkipTransactions")
        self.assertLess(reconcile.index("Transaction.unfinished"), reconcile.index("Transaction.all"))

    def test_notification_callbacks_do_not_transfer_framework_objects_to_main(self):
        text = source("HalfCamApp.swift")
        self.assertEqual(text.count("nonisolated func userNotificationCenter("), 2)
        self.assertIn("pendingDarkboxOpen = true", text)

    def test_image_inflight_generation_survives_purge(self):
        text = source("AppModel.swift")
        body = method(text, "start")
        self.assertIn("nextGeneration &+= 1", body)
        self.assertNotIn("(inflight[key]?.gen ?? 0) + 1", body)
        self.assertIn("task.cancel()", method(text, "purge"))

    def test_focus_position_is_not_written_as_exif_aperture(self):
        body = method(source("Film/FilmRenderer.swift"), "writeMetadata")
        self.assertNotIn("exif[kCGImagePropertyExifFNumber] = lens", body)
        self.assertIn("iso.isFinite", body)
        self.assertIn("shutter.isFinite", body)


@unittest.skipUnless(shutil.which("swift"), "Swift required")
class NativeReleaseRegressions(unittest.TestCase):
    def swift(self, code):
        result = subprocess.run(
            ["swift", "-"], input=code, text=True, capture_output=True, timeout=60,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def test_develop_queue_unlock_preemption_and_repeated_retry(self):
        model = source("AppModel.swift")
        work = source("Develop/DevelopWork.swift")
        code = """
        import Foundation
        import Metal
        func hc_spk_last_error() -> UnsafePointer<CChar>? { nil }
        func hc_spk_status() -> Int32 { 0 }
        func hc_spk_metal_error() -> Int32 { 0 }
        var generation: UInt64 = 0
        func hc_spk_generation() -> UInt64 { generation }
        func hc_spk_set_active(_ on: Int) {
            if Int(generation & 1) != on { generation += 1 }
        }
        enum DevelopError: String, Error { ERROR_BODY }
        struct DevelopRun { RUN_BODY }
        enum State { case waiting, developing, ready }
        struct Roll { let id: UUID; let state: State }
        final class Model {
            var activeDevelopID: UUID?
            var ritualRollId: UUID?
            var showDarkroom = false
            var waitingForFirstUnlock = true
            var persistenceReadFailed = true
            var rolls: [Roll] = []
            var developRuns = [UUID: DevelopRun]()
            var developQueue = [UUID]()
            var opens = 0
            func openLibrary() { opens += 1 }
            func wakeDevelop() {}
            final class Writer {
                var cancellations = 0
                func cancelPrewarm() { cancellations += 1 }
            }
            let indexWriter = Writer()
            func setDevelopActive(_ active: Bool, unlocked: Bool) { CHANGE }
            func yieldDevelop(_ id: UUID, ticket: UInt64) -> Bool { YIELD }
            func enqueueDevelop(_ id: UUID) { ENQUEUE }
            func retryDevelop(_ id: UUID) { RETRY }
            func requestDevelop(_ id: UUID) { REQUEST }
        }
        let model = Model(), a = UUID(), b = UUID(), c = UUID()
        model.rolls = [Roll(id: a, state: .waiting), Roll(id: b, state: .developing), Roll(id: c, state: .ready)]
        model.setDevelopActive(true, unlocked: false)
        assert(model.opens == 0 && model.developQueue.isEmpty)
        model.setDevelopActive(true, unlocked: true)
        assert(model.opens == 1 && model.developQueue == [a, b])
        model.activeDevelopID = model.developQueue.removeFirst()
        let old = generation
        model.setDevelopActive(false, unlocked: false)
        assert(model.developRuns[a]?.phase == .locked)
        assert(model.indexWriter.cancellations == 2)
        model.setDevelopActive(true, unlocked: true)
        model.setDevelopActive(true, unlocked: true)
        assert(model.yieldDevelop(a, ticket: old))
        assert(model.opens == 1 && model.developQueue == [b, a])
        model.activeDevelopID = nil
        model.developQueue.removeAll()
        model.developRuns[a]?.phase = .stopped(.storage)
        model.developRuns[b]?.phase = .stopped(.storage)
        model.ritualRollId = b
        model.showDarkroom = true
        for _ in 0..<20 { model.retryDevelop(b) }
        assert(model.developQueue == [b, a])
        assert(DevelopError.io(CocoaError(.fileWriteOutOfSpace), fallback: .write) == .storage)
        assert(DevelopError.io(POSIXError(.ENOSPC), fallback: .write) == .storage)
        assert(!DevelopError.storage.retryable && !DevelopError.paused.retryable)
        print("queue recovery passed")
        """.replace("ERROR_BODY", block(work, "enum DevelopError:")).replace("RUN_BODY", block(work, "struct DevelopRun"))
        for key, name in (("CHANGE", "setDevelopActive"), ("YIELD", "yieldDevelop"),
                          ("ENQUEUE", "enqueueDevelop"), ("RETRY", "retryDevelop"), ("REQUEST", "requestDevelop")):
            code = code.replace(key, method(model, name))
        self.assertIn("queue recovery passed", self.swift(code))

    def test_export_rejects_truncated_jpeg_even_if_imageio_can_decode_it(self):
        body = method(source("Album/PhotoExport.swift"), "hasJPEGEndMarker")
        code = """
        import Foundation
        func hasJPEGEndMarker(_ url: URL) -> Bool { BODY }
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("partial.jpg")
        assert(!hasJPEGEndMarker(url))
        try Data([0xff, 0xd8, 0xff, 0xd9]).write(to: url)
        assert(hasJPEGEndMarker(url))
        try Data([0xff, 0xd8, 0x11, 0x22, 0xff]).write(to: url)
        assert(!hasJPEGEndMarker(url))
        print("JPEG end marker passed")
        """.replace("BODY", body)
        TEMP_ROOT.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="jpeg-end-", dir=TEMP_ROOT) as directory:
            result = subprocess.run(
                ["swift", "-", directory], input=code, text=True, capture_output=True, timeout=60,
            )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("JPEG end marker passed", result.stdout)

    def test_tutorial_touch_routing(self):
        text = source("Camera/CameraView.swift")
        for view, gate in (
            ("topBar", "guideAllowsTouch(.rewind)"),
            ("backCover", "guideAllowsTouch(.load)"),
            ("darkboxWindow", "guideAllowsTouch(.darkbox)"),
            ("albumWindow", "guideAllowsTouch()"),
            ("flashLamp", "guideAllowsTouch(.flash)"),
            ("amLever", "guideAllowsTouch(.manual)"),
            ("bottomBar", "guideAllowsTouch(.shutter, .ev)"),
            ("bottomBar", "guideAllowsTouch(.wind)"),
        ):
            with self.subTest(view=view, gate=gate):
                marker = "private func bottomBar(" if view == "bottomBar" else f"private var {view}:"
                self.assertIn(gate, block(text, marker))
        spotlight = block(text, "struct TutorialSpotlight:")
        self.assertTrue(block(spotlight, "var body:").rstrip().endswith(".allowsHitTesting(false)"))
        self.assertNotIn(".highPriorityGesture", spotlight)
        self.assertNotIn(".contentShape", spotlight)
        code = """
        import Foundation
        enum TutorialHole: Hashable { HOLES }
        struct Guide {
            var tutorialHole: TutorialHole?
            func guideAllowsTouch(_ holes: TutorialHole...) -> Bool { ALLOWS }
        }
        let individual: [TutorialHole] = [.wind, .rewind, .load, .flash, .manual, .darkbox]
        for hole in individual + [.shutter, .ev] {
            let guide = Guide(tutorialHole: hole)
            assert(!guide.guideAllowsTouch())
            assert(guide.guideAllowsTouch(.shutter, .ev) == (hole == .shutter || hole == .ev))
            for target in individual {
                assert(guide.guideAllowsTouch(target) == (hole == target))
            }
        }
        let guide = Guide(tutorialHole: nil)
        assert(guide.guideAllowsTouch())
        for target in individual + [.shutter, .ev] {
            assert(guide.guideAllowsTouch(target))
        }
        print("tutorial touch routing passed")
        """.replace("HOLES", block(text, "enum TutorialHole:")).replace(
            "ALLOWS", method(text, "guideAllowsTouch"))
        self.assertIn("tutorial touch routing passed", self.swift(code))

    def test_darkbox_progress_fits_narrow_cards(self):
        body = method(source("Album/DarkboxView.swift"), "sprocketProgress")
        layout = "\n".join(line.strip() for line in body.splitlines()
                           if line.strip().startswith(("let gap =", "let hole =")))
        code = """
        import Foundation
        struct Geometry { let size: CGSize }
        for width: CGFloat in [0, 200, 315, 330, 400] {
            let geo = Geometry(size: CGSize(width: width, height: 7))
            for count in [2, 12, 24, 36, 54, 72] {
                LAYOUT
                assert(gap >= 0 && hole >= 0)
                assert(gap * CGFloat(count - 1) + hole * CGFloat(count) <= width + 0.001)
            }
        }
        print("darkbox layout passed")
        """.replace("LAYOUT", layout)
        self.assertIn("darkbox layout passed", self.swift(code))

    def test_capture_completion_ignores_duplicate_and_stale_ids(self):
        body = method(source("Camera/CameraSession.swift"), "finishCapture")
        code = """
        import Foundation
        enum PerformanceTrace {
            static func event(_ name: StaticString, id: Int) {}
        }
        struct Callbacks {
            let trace: Int
            let completion: @MainActor @Sendable (Data?) -> Void
        }
        @MainActor final class Deliveries {
            var data = [Data?]()
        }
        final class Harness {
            let queue = DispatchQueue(label: "test.capture")
            var activeCaptureID: Int64?
            var captureCallbacks: Callbacks?
            var capturedPhotoData: Data?
            var captureTimeout: DispatchWorkItem?
            func finishCapture(_ data: Data?, id: Int64) { BODY }
        }
        let h = Harness()
        let first = Deliveries()
        let second = Deliveries()
        h.queue.sync {
            h.activeCaptureID = 1
            h.captureCallbacks = Callbacks(trace: 1) { first.data.append($0) }
            h.finishCapture(nil, id: 999)
            assert(h.activeCaptureID == 1)
            h.finishCapture(Data([1, 2]), id: 1)
            h.finishCapture(nil, id: 1)
            h.activeCaptureID = 2
            h.captureCallbacks = Callbacks(trace: 2) { second.data.append($0) }
            h.finishCapture(nil, id: 1)
            assert(h.activeCaptureID == 2)
            h.finishCapture(nil, id: 2)
            assert(h.activeCaptureID == nil)
        }
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                assert(first.data == [Data([1, 2])] && second.data == [nil])
                finished.resume()
            }
        }
        print("capture passed")
        """.replace("BODY", body)
        self.assertIn("capture passed", self.swift(code))

    def test_shutter_gesture_does_not_swallow_a_quick_tap_when_reset_is_disabled(self):
        body = method(source("Camera/WinderView.swift"), "finish")
        code = """
        import Foundation
        enum PerformanceTrace {
            static func event(_ name: StaticString, id: Int) {}
        }
        final class Shutter {
            var lastTap: TimeInterval?
            var touchTrace: Int?
            var draggingEV = false
            var resets = 0
            var presses = 0
            var evEdits = 0
            var releases = 0
            var canResetEV: (() -> Bool)?
            lazy var onResetEV: (() -> Void)? = { [unowned self] in resets += 1 }
            lazy var onPress: ((Int) -> Void)? = { [unowned self] _ in presses += 1 }
            lazy var onEVEnded: (() -> Void)? = { [unowned self] in evEdits += 1 }
            lazy var onRelease: (() -> Void)? = { [unowned self] in releases += 1 }
            func finish(tapAt: TimeInterval?) { BODY }
            func gesture(_ time: TimeInterval?, resetAllowed: Bool = false, dragged: Bool = false) {
                touchTrace = 1
                draggingEV = dragged
                canResetEV = { resetAllowed }
                finish(tapAt: time)
            }
        }
        let shutter = Shutter()
        shutter.gesture(1)
        shutter.gesture(1.1)
        assert(shutter.presses == 2 && shutter.resets == 0)
        shutter.gesture(1.2, resetAllowed: true, dragged: true)
        shutter.gesture(1.3, resetAllowed: true)
        shutter.gesture(1.4, resetAllowed: true)
        assert(shutter.presses == 3 && shutter.resets == 1 && shutter.evEdits == 1)
        shutter.gesture(2)
        shutter.gesture(nil)
        shutter.gesture(2.1, resetAllowed: true)
        shutter.finish(tapAt: 2.1)
        assert(shutter.presses == 5 && shutter.resets == 1 && shutter.releases == 8)
        print("shutter gestures passed")
        """.replace("BODY", body)
        self.assertIn("shutter gestures passed", self.swift(code))

    def test_cancelled_export_wait_does_not_spin_or_acquire_the_lock(self):
        body = method(source("AppModel.swift"), "beginExport")
        code = """
        import Foundation
        @MainActor final class Gate {
            var exportBusy = true
            func beginExport() async -> Bool { BODY }
        }
        let gate = await MainActor.run { Gate() }
        let cancelled = Task { @MainActor in await gate.beginExport() }
        cancelled.cancel()
        let result = await cancelled.value
        assert(!result)
        await MainActor.run { gate.exportBusy = false }
        let acquired = await gate.beginExport()
        assert(acquired)
        print("cancel passed")
        """.replace("BODY", body)
        self.assertIn("cancel passed", self.swift(code))

    def test_mx_blends_linear_light_and_center_crops_second_exposure(self):
        body = method(source("Film/Ingest.swift"), "linearRGB")
        graph = body[body.index("let gate ="):body.index("return try raster(composite")]
        code = """
        import CoreImage
        let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let ctx = CIContext(options: [.workingColorSpace: space])
        let first = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 60, height: 80))
        let white = CIImage(color: .white).cropped(to: CGRect(x: 60, y: 0, width: 20, height: 40))
        let other = white.composited(over: CIImage(color: .black))
            .cropped(to: CGRect(x: 0, y: 0, width: 120, height: 40))
        GRAPH
        precondition(composite.extent == first.extent)
        func sample(_ x: Int) -> Float {
            var pixel = [Float](repeating: 0, count: 4)
            ctx.render(composite, toBitmap: &pixel, rowBytes: 16,
                       bounds: CGRect(x: x, y: 30, width: 1, height: 1), format: .RGBAf, colorSpace: space)
            precondition(abs(pixel[3] - 1) < 0.002)
            return pixel[0]
        }
        precondition(abs(sample(10)) < 0.002)
        // Aspect fill extends the white patch to the right edge. Stretching would not.
        for x in [35, 55] { precondition(abs(sample(x) - 0.5) < 0.002) }
        print("MX passed")
        """.replace("GRAPH", graph)
        self.assertIn("MX passed", self.swift(code))

    def test_mx_opposite_aspects_and_inverted_quadrants(self):
        body = method(source("Film/Ingest.swift"), "linearRGB")
        graph = body[body.index("let gate ="):body.index("return try raster(composite")]
        code = """
        import CoreImage
        let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let ctx = CIContext(options: [.workingColorSpace: space])
        func fill(_ rect: CGRect, _ white: Bool) -> CIImage {
            CIImage(color: white ? .white : .black).cropped(to: rect)
        }
        for wide in [true, false] {
            let target = CGRect(x: 12, y: 6, width: wide ? 80 : 60, height: wide ? 60 : 80)
            let source = CGRect(x: -10, y: 8, width: wide ? 40 : 120, height: wide ? 120 : 40)
            // The first 10 source pixels after the center map to 20 output pixels.
            let patch = CGRect(x: source.midX, y: source.midY, width: 10, height: 10)
            for invert in [true, false] {
                let first = fill(target, invert)
                let other = fill(patch, !invert).composited(over: fill(source, invert))
                GRAPH
                precondition(composite.extent == target)
                for dx in [-22, -5, 5, 15, 24] {
                    for dy in [-22, -5, 5, 15, 24] {
                        let inside = (0..<20).contains(dx) && (0..<20).contains(dy)
                        let gray: Float = inside ? 0.5 : (invert ? 1 : 0)
                        var pixel = [Float](repeating: 0, count: 4)
                        let box = CGRect(x: target.midX + CGFloat(dx), y: target.midY + CGFloat(dy),
                                         width: 1, height: 1)
                        ctx.render(composite, toBitmap: &pixel, rowBytes: 16, bounds: box,
                                   format: .RGBAf, colorSpace: space)
                        precondition(zip(pixel, [gray, gray, gray, 1]).allSatisfy { abs($0 - $1) < 0.002 })
                    }
                }
            }
        }
        print("100 samples passed")
        """.replace("GRAPH", graph)
        self.assertIn("100 samples passed", self.swift(code))

    def test_raster_dimensions_reject_invalid_values_without_allocation(self):
        body = method(source("Film/Ingest.swift"), "rasterSize")
        code = """
        import Foundation
        import CoreGraphics
        func rasterSize(_ rect: CGRect) -> (Int, Int)? { BODY }
        assert(rasterSize(CGRect(x: 0, y: 0, width: 4032, height: 3024))!.0 == 4032)
        for rect in [
            CGRect.zero, CGRect.infinite, CGRect.null,
            CGRect(x: 0, y: 0, width: CGFloat.nan, height: 1),
            CGRect(x: CGFloat.infinity, y: 0, width: 1, height: 1),
            CGRect(x: 0, y: 0, width: 1e30, height: 2),
            CGRect(x: 0, y: 0, width: 8192, height: 8192),
            CGRect(x: 0, y: 0, width: 0.1, height: 0.1)
        ] {
            assert(rasterSize(rect) == nil)
        }
        print("dimensions passed")
        """.replace("BODY", body)
        self.assertIn("dimensions passed", self.swift(code))

    def test_capture_file_write_reports_failure_and_preserves_existing_files(self):
        body = method(source("AppModel.swift"), "writeCaptureData")
        # File protection is iOS-specific; exercise the actual directory/atomic-write
        # logic on macOS without changing the production iOS protection policy.
        body = body.replace("[.atomic, .completeFileProtection]", "[.atomic]")
        TEMP_ROOT.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="capture-write-", dir=TEMP_ROOT) as directory:
            code = """
            import Foundation
            func write(_ data: Data, to url: URL) throws { BODY }
            let root = URL(fileURLWithPath: DIRECTORY)
            let blocked = root.appendingPathComponent("existing-file")
            try Data([9]).write(to: blocked)
            var failed = false
            do { try write(Data([1]), to: blocked.appendingPathComponent("photo.neg")) }
            catch { failed = true }
            assert(failed)
            let original = try Data(contentsOf: blocked)
            assert(original == Data([9]))
            let photo = root.appendingPathComponent("roll/photo.neg")
            try write(Data([1, 2, 3]), to: photo)
            let saved = try Data(contentsOf: photo)
            assert(saved == Data([1, 2, 3]))
            print("writes passed")
            """.replace("BODY", body).replace("DIRECTORY", json.dumps(directory))
            self.assertIn("writes passed", self.swift(code))

    def test_image_header_checks_accept_nonzero_based_data_slices(self):
        raw = method(source("Film/Ingest.swift"), "isRAW")
        plain = method(source("Film/FrameCrypto.swift"), "looksPlain")
        code = """
        import Foundation
        func isRAW(_ data: Data) -> Bool { RAW_BODY }
        func looksPlain(_ data: Data) -> Bool { PLAIN_BODY }
        let prefix: [UInt8] = [0, 1, 2, 3]
        let jpeg = Data(prefix + [0xff, 0xd8] + Array(repeating: 0, count: 10)).dropFirst(4)
        assert(jpeg.startIndex != 0)
        assert(!isRAW(jpeg) && looksPlain(jpeg))
        let png = Data(prefix + [0x89, 0x50, 0x4e, 0x47] + Array(repeating: 0, count: 8)).dropFirst(4)
        assert(!isRAW(png) && looksPlain(png))
        assert(!isRAW(Data()) && !looksPlain(Data()))
        print("headers passed")
        """.replace("RAW_BODY", raw).replace("PLAIN_BODY", plain)
        self.assertIn("headers passed", self.swift(code))

    def test_engine_initialization_and_warmup_are_serialized(self):
        text = source("Film/SpektraEngine.swift")
        ready = method(text, "readyLocked")
        warmup = method(text, "warmUp")
        prepare = method(text, "prepare")
        code = """
        import Foundation
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var creates = 0
            var active = 0
            var peak = 0
            func enter() { lock.withLock { active += 1; peak = max(peak, active) } }
            func leave() { lock.withLock { active -= 1 } }
        }
        let counter = Counter()
        func hc_spk_ready(_ path: UnsafePointer<CChar>, _ device: UnsafeMutableRawPointer?) -> Int32 {
            counter.enter(); defer { counter.leave() }
            counter.lock.withLock { counter.creates += 1 }
            Thread.sleep(forTimeInterval: 0.025)
            return counter.creates == 1 ? 0 : 1
        }
        func hc_spk_warm_up(_ f: UnsafePointer<CChar>, _ p: UnsafePointer<CChar>) -> Int32 {
            counter.enter(); defer { counter.leave() }
            Thread.sleep(forTimeInterval: 0.002)
            return 0
        }
        var selections = [Int32]()
        func hc_spk_select_kumi(_ flag: Int32) { selections.append(flag) }
        func hc_spk_begin_work(_ ticket: UInt64) -> Int32 { 1 }
        func hc_spk_generation() -> UInt64 { 1 }
        func MTLCreateSystemDefaultDevice() -> NSObject? { NSObject() }
        enum DevelopError: Error {
            case paused, engine, solve
            static func native(_ e: Self) -> Self { e }
        }
        enum DevelopDiagnostics {
            static func record(_ e: DevelopError, film: String, attempt: Int) {}
        }
        final class Engine: @unchecked Sendable {
            let lock = NSLock()
            var cachedReady: Bool?
            var metalDevice: NSObject?
            func resourcesDir() -> String { "/unused" }
            func resetLocked() { cachedReady = nil }
            var usingKumi = false
            func prepare(_ ticket: UInt64, film: String) throws { PREPARE }
            func readyLocked() -> Bool { READY }
            func warmUp(film: String, paper: String, ticket: UInt64) { WARMUP }
        }
        let engine = Engine()
        assert(!engine.readyLocked())
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            engine.warmUp(film: "f", paper: "p", ticket: 1)
        }
        assert(engine.cachedReady == true && counter.creates == 2 && counter.peak == 1)
        assert(selections.isEmpty)
        for id in ["hc3_kumi400", "hc3_kumi400", "f", "g"] {
            engine.warmUp(film: id, paper: "p", ticket: 1)
        }
        assert(selections == [1, 0] && !engine.usingKumi)
        assert(engine.cachedReady == true && counter.creates == 4 && counter.peak == 1)
        print("engine passed")
        """.replace("PREPARE", prepare).replace("READY", ready).replace("WARMUP", warmup)
        self.assertIn("engine passed", self.swift(code))


if __name__ == "__main__":
    unittest.main()
