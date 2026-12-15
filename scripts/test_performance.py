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
        self.assertEqual(body.count("includeGPS: urls.count == 1"), 2)
        self.assertNotIn("let source = try? Data(contentsOf:", body)
        metadata = method(source("Film/FilmRenderer.swift"), "metadata")
        self.assertIn("CGImageSourceCreateWithURL", metadata)
        self.assertIn("kCGImageSourceShouldCache: false", metadata)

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
        self.assertIn("compressionQuality: 0.92", source("Album/PhotoExport.swift"))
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
            static func clampLens(_ pos: Float) -> Float { CLAMP }
            func setControls(_ controls: Controls) { values.append(controls) }
        }
        struct ShutterSpeed { var denominator: Int32 = 125 }
        struct Roll { var iso = 400 }
        final class Model {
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
            func setFocusLens(_ value: Float) { FOCUS }
        }
        let m = Model()
        m.setManualMode(true)
        m.setISO(800)
        m.setFocusLens(0.25)
        m.setFocusLens(0.25)
        assert(m.camera.values.count == 3)
        assert(m.camera.values.last == .init(iso: 800, lens: 0.25, ev: 1))
        m.shutterAuto = false
        m.applyExposureMode()
        assert(m.camera.values.last?.shutter == CMTime(value: 1, timescale: 125))
        m.setManualMode(false)
        assert(m.isoAuto && m.shutterAuto && m.focusAuto)
        assert(m.camera.values.last == .init(ev: 1))
        print("controls passed")
        """.replace("CONTROLS", block(camera, "struct Controls:")).replace(
            "CLAMP", method(camera, "clampLens")).replace("APPLY", method(app, "applyExposureMode")).replace(
            "MODE", method(app, "setManualMode")).replace("PICK", method(app, "setISO")).replace(
            "FOCUS", method(app, "setFocusLens"))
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
        let b = writer.submit(store, url: primary, backup: backup)
        assert(a.wait() == nil && b.wait() == nil)
        assert(disk(primary) == second && disk(backup) == first)
        roll.id = UUID()
        store.rolls.insert(roll, at: 0)
        store.rolls[1].frames = [Frame(id: UUID(), index: 1, shotAt: Date(),
            fileName: "001.neg", posFileName: nil, leakStrength: 0, leakAngle: 0, leakHue: 0, developed: false)]
        let third = try encoder.encode(store)
        assert(writer.submit(store, url: root, backup: backup).wait() != nil)
        assert(disk(primary) == second)
        assert(writer.submit(store, url: primary, backup: backup).wait() == nil)
        assert(disk(primary) == third && disk(backup) == second)
        writer.trim()
        store.rolls.removeAll()
        let empty = try encoder.encode(store)
        assert(writer.submit(store, url: primary, backup: backup).wait() == nil)
        assert(disk(primary) == empty && disk(backup) == third)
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
        body = method(source("Camera/CameraSession.swift"), "applyPhotoConfiguration")
        code = """
        import Foundation
        enum AVCapturePhotoOutput {
            enum QualityPrioritization: Equatable { case speed, balanced }
        }
        final class Output {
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
            var prepares = 0
            func prepareCapture() { prepares += 1 }
            func applyPhotoConfiguration() { BODY }
        }
        let h = Harness()
        h.queue.sync {
            h.applyPhotoConfiguration()
            assert(h.prepares == 0 && h.photoOutput.rawWrites == 0)
            h.proRAWEnabled = true
            h.applyPhotoConfiguration()
            assert(h.prepares == 0 && h.photoOutput.rawWrites == 1)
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
        print("configuration passed")
        """.replace("BODY", body)
        self.assertIn("configuration passed", self.swift(code))

    def test_unchanged_focus_signals_do_not_enqueue_repeated_ui_work(self):
        body = method(source("Camera/CameraSession.swift"), "publishMacroControl")
        body = body.replace("DispatchQueue.main.async", "publish")
        code = """
        import Foundation
        final class Harness {
            var zoomFactor: CGFloat = 1
            var publishedMacro: (zoom: CGFloat, visible: Bool, locked: Bool)?
            var currentZoom: CGFloat = 1
            var macroControlVisible = false
            var macroLocked = false
            var count = 0
            func publish(_ block: () -> Void) { count += 1; block() }
            func publishMacroControl(visible: Bool, locked: Bool) { BODY }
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
        assert(h.count == 4)
        print("signals passed")
        """.replace("BODY", body)
        self.assertIn("signals passed", self.swift(code))

    def test_url_metadata_export_preserves_pixels_and_metadata(self):
        renderer = source("Film/FilmRenderer.swift").replace(
            "import UIKit", "import Foundation\nimport CoreGraphics"
        )
        stubs = """
        struct Frame { var iso: Float?; var shutter: Double?; var shotAt: Date }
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
                    kCGImagePropertyExifExposureTime: 0.008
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
            let withoutGPS = FilmRenderer.stampExport(original, likeURL: url, includeGPS: false)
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
