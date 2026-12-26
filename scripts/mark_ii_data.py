"""Run the original XCUITests on a temporary DATA simulator via a local socket."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import time
from contextlib import contextmanager
from concurrent.futures import ThreadPoolExecutor


def verify_result(name, result):
    rows = [json.loads(line) for line in result.splitlines() if line.strip()]
    if (len(rows) != 1 or rows[0].get("methodName") != name or
            rows[0].get("passed") is not True or rows[0].get("crashed") is not False):
        raise AssertionError(f"Expected one passing {name}: {result[-1200:]}")


def verify_report(name, report):
    if (report["test"] != f"-[MarkIITests {name}]" or report["passed"] is not True
            or report["executions"] != 1 or report["skipped"] or report["failures"]):
        raise AssertionError(f"XCTest did not pass {name}: {report}")


def verify_target(device):
    token = Path(os.environ["DATA_QA_TOKEN"])
    root = Path(os.environ["DATA_MARK_SET"])
    if token.read_text() != device or root != Path("/Volumes/DATA/StudioBuild/Simulators"):
        raise RuntimeError("Wrong DATA device or set")
    # Waiting for DATA health must not launch a runner on an unverified device.
    tool = Path.home()/".local/bin/data-simctl"
    try:
        inventory = json.loads(subprocess.check_output(
            [tool, "list", "devices", "-j"], timeout=90, stderr=subprocess.PIPE))
    except subprocess.CalledProcessError as error:
        if "查询超时" not in (error.stderr or b"").decode(errors="replace"):
            raise
        print("DATA 查询超时，暂停启动并等共享队列恢复后重新核对设备", flush=True)
        while True:
            time.sleep(60)
            status = subprocess.run([tool, "queue"], capture_output=True, text=True, timeout=90)
            if status.returncode == 0:
                return verify_target(device)
            if "查询超时" not in status.stdout + status.stderr:
                raise RuntimeError(status.stdout + status.stderr) from error
    matches = [d for group in inventory["devices"].values() for d in group if d["udid"] == device]
    if (len(matches) != 1 or matches[0]["state"] != "Booted" or
            Path(matches[0]["dataPath"]).resolve() != root/device/"data"):
        raise RuntimeError("Temporary DATA target unavailable")
    return root


def install_host(device, work, sim):
    """Let idb own a trivial target so it cannot relaunch HalfCam between methods."""
    host = work/"LifecycleHost.app"
    host.mkdir()
    identifier = "com.xuyue.HalfCam.qa.lifecycle"
    (host/"Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=identifier, CFBundleExecutable="LifecycleHost",
        CFBundleName="LifecycleHost", CFBundlePackageType="APPL",
        CFBundleVersion="1", CFBundleShortVersionString="1.0",
        MinimumOSVersion="17.0", UIDeviceFamily=[1, 2], UILaunchScreen={})))
    source = work/"host.m"
    source.write_text("""#import <UIKit/UIKit.h>
@interface Host : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow *window;
@end
@implementation Host
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"Host"); }
}
""")
    subprocess.run(["/usr/bin/xcrun", "--sdk", "iphonesimulator", "clang", "-target",
                    "arm64-apple-ios17.0-simulator", "-fobjc-arc", "-framework", "UIKit",
                    "-framework", "Foundation", source, "-o", host/"LifecycleHost"],
                   check=True, timeout=90)
    subprocess.run(["/usr/bin/codesign", "-s", "-", host], check=True, timeout=30)
    sim("install", device, host)
    return identifier


@contextmanager
def session(device, app_id, work, sim):
    root = verify_target(device)
    host_id = install_host(device, work, sim)
    project = work/"MarkIITests"
    shutil.copytree(Path(__file__).with_name("MarkIITests"), project)
    platform = Path(os.environ["DEVELOPER_DIR"])/"Platforms/iPhoneSimulator.platform/Developer"
    # Xcode 27 supplies Swift XCTest support outside the simulator runtime.
    runpaths = " ".join(str(platform/d) for d in ("usr/lib", "Library/Frameworks", "Library/PrivateFrameworks"))
    # The DATA wrapper queues this build behind other projects. Do not time out while waiting for a slot.
    subprocess.run(["xcodebuild", "-project", project/"MarkIITests.xcodeproj",
                    "-scheme", "MarkIITests", "-destination", "generic/platform=iOS Simulator",
                    "-derivedDataPath", work/"build", "ARCHS=arm64", "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DATA_UI", "COMPILER_INDEX_STORE_ENABLE=NO",
                    "LD_RUNPATH_SEARCH_PATHS=$(inherited) "+runpaths, "-quiet", "build-for-testing"], check=True)
    runner = work/"build/Build/Products/Debug-iphonesimulator/MarkIITests-Runner.app"
    sim("install", device, runner)
    runner_id = "com.xuyue.HalfCam.qa.MarkIITests.xctrunner"
    reports = Path(sim("get_app_container", device, runner_id, "data"))/"Documents"
    if root/device not in reports.resolve().parents:
        raise RuntimeError("Unexpected XCTest container")
    bundle = runner/"PlugIns/MarkIITests.xctest"
    logs = Path(os.environ["DATA_MARK_LOG"])
    def test(name, checkpoint=None, language=None):
        if language:
            (reports/"layout-language.txt").write_text(language)
        # Xcode 27's XCTest identifier classes cannot be initialized twice
        # by idb 1.8 in one process. Keep the simulator and app alive.
        with companion(device, root, work, logs, name) as client:
            installed = client("xctest", "install", "--json", bundle)
            identifier = json.loads(installed.strip().splitlines()[-1])["installedTestBundleId"]
            verify_target(device)
            print(f"Running {name}", flush=True)
            before = set(reports.glob("*.xctest.json"))
            # The layout tour runs over twenty screens and waits for asynchronous
            # sample rendering. Keep individual XCTest assertions time-bounded.
            run_timeout = 360 if name == "testLayoutTour" else 150
            args = ("xctest", "run", "ui", "--json", "--timeout", str(run_timeout),
                    "--tests-to-run=MarkIITests/"+name, identifier, host_id, runner_id)
            with ThreadPoolExecutor(max_workers=1) as executor:
                future = executor.submit(client, *args, timeout=run_timeout + 30)
                if checkpoint:
                    request = reports/"retry.request"
                    while not future.done() and not request.exists():
                        time.sleep(.1)
                    if request.exists():
                        verify_target(device)
                        checkpoint()
                        request.unlink()
                result = future.result()
            (logs/(name+".jsonl")).write_text(result)
            files = set(reports.glob("*.xctest.json")) - before
            if len(files) != 1:
                raise AssertionError(f"Expected one new XCTest report, got {len(files)}")
            report = json.loads(files.pop().read_text())
            (logs/(name+".json")).write_text(json.dumps(report, indent=2, ensure_ascii=False))
            print(report, flush=True)
            if not report["passed"] and (reports/"failure.png").exists():
                shutil.copyfile(reports/"failure.png", logs/(name+".png"))
            if name in ("testAddOnStorageNotices", "testWriteFailureThenRetry", "testProtectedDelete", "testDeniedGuide", "testFreshGuide", "testResumeFreshGuide", "testSaveFreshGuide", "testFinishFreshGuide", "testGuideAndReturn", "testAlbumPagingAfterGuide", "testReleaseNotesSwipe", "testContactOdd", "testRefinishBody", "testAlbumFavorites", "testHundredRollFilter", "testLayoutTour", "testPhotoAssignment", "testPickupFlow", "testExpressOrder", "testExpressPickup", "testStereoEntryLights"):
                for shot in reports.glob("layout-*.png"):
                    shutil.copyfile(shot, logs/shot.name)
            verify_report(name, report)
            if result.strip():
                verify_result(name, result)
    yield test


@contextmanager
def companion(device, root, work, logs, name):
    tools = Path.home()/".local/share/data-simctl/idb-1.8.0"
    socket = work/"ui.sock"
    socket.unlink(missing_ok=True)
    with (logs/(name+".log")).open("w") as log:
        process = subprocess.Popen([tools/"idb/idb_companion", "--only", "simulator",
            "--device-set-path", root, "--udid", device, "--grpc-domain-sock", socket],
            stdout=log, stderr=subprocess.STDOUT)
        try:
            def client(*args, timeout=60):
                if process.poll() is not None:
                    raise RuntimeError(f"idb exited, see {logs}")
                return subprocess.check_output([tools/"cli/bin/idb", "--companion", socket, *args],
                                               timeout=timeout, text=True)
            for _ in range(300):
                if socket.exists() or process.poll() is not None:
                    break
                time.sleep(.1)
            if not socket.exists():
                raise RuntimeError(f"DATA companion unavailable, see {logs}")
            info = json.loads(client("describe", "--json"))
            (logs/"target.json").write_text(json.dumps(info, indent=2))
            if info.get("udid") != device:
                raise RuntimeError(f"Unexpected target, see {logs}")
            yield client
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
