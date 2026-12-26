"""Run the actual backup lifecycle with deterministic iOS scheduling and network doubles."""
import plistlib
import shutil
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "HalfCam"


class BackgroundBackupTests(unittest.TestCase):
    def test_registration(self):
        info = plistlib.loads((ROOT / "AppInfo.plist").read_bytes())
        self.assertIn("processing", info["UIBackgroundModes"])
        service = (ROOT / "Album/BackupService.swift").read_text()
        self.assertIn('let identifier = "' + info["BGTaskSchedulerPermittedIdentifiers"][0] + '"', service)
        self.assertIn("BackupService.shared.register(model: model)", (ROOT / "HalfCamApp.swift").read_text())

    @unittest.skipUnless(shutil.which("swift"), "Swift required")
    def test_background_lifecycle(self):
        src = (ROOT / "Album/BackupService.swift").read_text()
        methods = src[src.index("    private static let identifier"):src.index("    nonisolated static func historyFolder")]
        code = """
        import Foundation
        final class AppModel {}
        func L(_ s: String) -> String { s }
        final class BGTask {
            var expirationHandler: (() -> Void)?
            var completions = [Bool]()
            func setTaskCompleted(success: Bool) { completions.append(success) }
        }
        final class BGProcessingTaskRequest {
            init(identifier: String) {}
            var requiresNetworkConnectivity = false
            var earliestBeginDate: Date?
        }
        final class BGTaskScheduler {
            static let shared = BGTaskScheduler()
            var launch: ((BGTask) -> Void)?
            var requests = 0
            func register(forTaskWithIdentifier: String, using: DispatchQueue, handler: @escaping (BGTask) -> Void) {
                launch = handler
            }
            func submit(_ request: BGProcessingTaskRequest) throws {
                precondition(request.requiresNetworkConnectivity)
                requests += 1
            }
        }
        enum UIBackgroundTaskIdentifier { case invalid, valid }
        final class UIApplication {
            static let shared = UIApplication()
            var isProtectedDataAvailable = true
            var expire: (() -> Void)?
            var ended = 0
            func beginBackgroundTask(withName: String, handler: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
                expire = handler
                return .valid
            }
            func endBackgroundTask(_ id: UIBackgroundTaskIdentifier) { ended += 1 }
        }
        struct Path {
            enum Interface { case wifi }
            enum Status { case satisfied }
            var status = Status.satisfied
            let wifi: Bool
            func usesInterfaceType(_ type: Interface) -> Bool { wifi }
        }
        final class NWPathMonitor {
            var pathUpdateHandler: ((Path) -> Void)?
            func start(queue: DispatchQueue) {}
            func cancel() {}
        }
        @MainActor final class BackupService {
            static let shared = BackupService()
            var enabled = true, needsFolder = false, active = false, busy = false, dirty = false
            var wifi = false, configuring = false, status = "", runs = 0
            var worker: Task<Void, Never>?, scheduled: Task<Void, Never>?
            var monitor: NWPathMonitor?, model: AppModel?
            var changes = 0
            func changed() { dirty = true; changes += 1 }
            func run() async {
                precondition(!active && wifi && (grace != .invalid || processing != nil))
                runs += 1
                finishBackground(success: true)
            }
            METHODS
        }
        @MainActor func check() async {
            let s = BackupService.shared, m = AppModel(), app = UIApplication.shared
            let scheduler = BGTaskScheduler.shared
            s.register(model: m)
            func path(_ wifi: Bool) async {
                s.monitor!.pathUpdateHandler!(Path(wifi: wifi))
                for _ in 0..<10 { await Task.yield() }
            }
            s.setActive(true, model: m)
            await path(true)
            s.busy = true
            s.worker = Task { try? await Task.sleep(for: .seconds(10)) }
            s.setActive(false, model: m)
            s.setActive(false, model: m)
            precondition(!s.worker!.isCancelled && scheduler.requests == 1 && s.runs == 0)
            let expire = app.expire!
            expire()
            expire()
            precondition(s.worker!.isCancelled && app.ended == 1)
            s.busy = false
            s.setActive(true, model: m)
            s.setActive(false, model: m)
            expire()
            for _ in 0..<10 { await Task.yield() }
            precondition(s.runs == 1 && app.ended == 2)
            app.isProtectedDataAvailable = false
            let locked = BGTask()
            scheduler.launch!(locked)
            precondition(locked.completions == [false])
            app.isProtectedDataAvailable = true
            let cellular = BGTask()
            scheduler.launch!(cellular)
            await path(false)
            precondition(cellular.completions == [false] && s.runs == 1)
            let retry = BGTask()
            scheduler.launch!(retry)
            await path(true)
            precondition(retry.completions == [true] && s.runs == 2)
            let interrupted = BGTask()
            scheduler.launch!(interrupted)
            s.protectedDataUnavailable()
            await path(true)
            precondition(interrupted.completions == [false] && s.runs == 2)
            s.setActive(true, model: m)
            s.protectedDataUnavailable()
            let before = s.changes
            app.isProtectedDataAvailable = false
            s.protectedDataAvailable()
            precondition(s.changes == before)
            app.isProtectedDataAvailable = true
            s.protectedDataAvailable()
            precondition(s.changes == before + 1)
            s.enabled = false
            let disabled = BGTask()
            scheduler.launch!(disabled)
            precondition(disabled.completions == [false] && s.runs == 2)
        }
        await check()
        """.replace("METHODS", methods.replace("@ObservationIgnored ", ""))
        result = subprocess.run(["swift", "-"], input=code, text=True, capture_output=True, timeout=120)
        self.assertEqual(result.returncode, 0, result.stderr)
