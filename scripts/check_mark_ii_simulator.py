#!/usr/bin/env python3
"""Exercise Mark II on a disposable simulator with a built HalfCam.app.

The tests drive the actual UI. They use the simulator's camera sample, only
write to its fresh Photos library and never initiate a StoreKit purchase.
"""

import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time
import uuid


os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
APP = "com.xuyue.HalfCam"
SCRIPTS = Path(__file__).resolve().parent


def sim(*args):
    # DATA enforces the boot timeout after acquiring its shared boot lock.
    queued = args[0] == "bootstatus" and os.environ.get("DATA_MARK_SET")
    return subprocess.check_output(["xcrun", "simctl", *args], text=True,
                                   timeout=None if queued else 180).strip()


def ident():
    return str(uuid.uuid4()).upper()


def library(root):
    """One fresh roll with a blocked destination, one seven-frame album."""
    now = int(time.time())
    samples = sorted((SCRIPTS.parent / "HalfCam/Resources/samples/kodak_portra_400").glob("*.jpg"))
    if len(samples) < 7:
        raise RuntimeError("Missing sample photographs")
    common = dict(filmId="kodak_portra_400", paperId="kodak_portra_endura", iso=400, capacity=12,
                  grain="medium", leak="off", dateStamp=False, rollSeed=23, isTutorial=False)
    roll = dict(common, id=ident(), loadedAt=now, state="shooting", frames=[], shotCount=0,
                armed=False, leaderConsumed=False)
    ready = dict(common, id=ident(), loadedAt=now - 10000, developedAt=now - 90, state="ready",
                 frames=[], shotCount=7, armed=False, leaderConsumed=True)
    folder = root / "rolls" / ready["id"]
    folder.mkdir(parents=True)
    for index, image in enumerate(samples[:7], 1):
        name = f"{index:03}.jpg"
        pos = f"{index:03}_pos.jpg"
        for path in (name, pos):
            shutil.copyfile(image, folder / path)
        ready["frames"].append(dict(id=ident(), index=index, shotAt=now - 9000 + 60 * index,
                                    fileName=name, posFileName=pos, developed=True,
                                    leakStrength=0, leakAngle=0, leakHue=0))
    store = dict(rolls=[roll, ready], currentRollId=roll["id"], hasCompletedOnboarding=True,
                 flashOn=False, soundOn=False, hapticOn=False, ambientSound=False, proRAW=False,
                 manualMode=False, strictMode=True, autoMacro=True, exportFilmBorder=True,
                 autoExportPrints=False, hasSeenHint=True, hasSeenBlackHint=True, hasSeenAlbumHint=True,
                 hasSeenRewindHint=True, hasSeenDarkboxHint=True, hasSeenEVHint=True, hasSeenFlashHint=True,
                 hasSeenExportHint=True, hasSeenManualHint=True, hasSeenKeepHint=True, loadsThisMonth=1,
                 loadMonthStamp=datetime.now().strftime("%Y-%m"), skipGranted=1, skipPurchased=0,
                 skipGrantQuota=1, skipCloudUpdatedAt=0)
    (root / "store.json").write_text(json.dumps(store))
    return roll["id"], ready["id"]


def upgrade_capture(device, old, app, work):
    """Exercise a real shutter and a cold launch on the same disposable DATA device."""
    from check_upgrade_simulator import seed, files
    from hashlib import sha256

    def container():
        root = Path(sim("get_app_container", device, APP, "data")) / "Library/Application Support/HalfCam"
        assert device in root.parts
        return root

    def launch():
        return sim("launch", device, APP, "-halfcam.language", "zh-Hans", "-AppleLanguages", "(zh-Hans)").split()[-1]

    def snapshot(*, advanced=False, audited=False):
        folder = container()
        data = json.loads((folder / "store.json").read_text())
        assert data["currentRollId"] == original["currentRollId"]
        assert data["skipPurchased"] == original["skipPurchased"]
        assert data["ticketJournal"]["parts"]
        for key in ("strictMode", "loadsThisMonth", "autoExportPrints"):
            assert data[key] == original[key], key
        assert files(folder).items() >= hashes.items()
        for before in original["rolls"]:
            after = next(r for r in data["rolls"] if r["id"] == before["id"])
            assert after["state"] == before["state"]
            for i, frame in enumerate(before["frames"]):
                keys = ["id", "fileName"]
                if not audited or before["state"] != "ready":
                    keys.extend(["exportedPairAssetIds", "exportedAssetIds"])
                for key in keys:
                    assert after["frames"][i].get(key, []) == frame.get(key, [])
        active = next(r for r in data["rolls"] if r["id"] == data["currentRollId"])
        assert active["shotCount"] == len(active["frames"]) == 2 and active["armed"] == advanced
        assert "showsGrid" in data and data["stereoUsed"] == 0 and data["stereoPrinted"] == []
        frame = active["frames"][-1]
        raw = (folder / "rolls" / active["id"] / frame["fileName"]).read_bytes()
        assert len(raw) > 1024 and frame["id"] != active["frames"][0]["id"]
        assert frame["fileName"] != active["frames"][0]["fileName"]
        print("Verified", len(hashes), "original files and new negative", len(raw), sha256(raw).hexdigest(), flush=True)
        return frame["id"], sha256(raw).digest()

    sim("bootstatus", device, "-b")
    logs = Path(os.environ["DATA_MARK_LOG"])
    from mark_ii_data import companion, verify_target
    with companion(device, verify_target(device), work, logs, "upgrade") as client:
        def shot(name):
            client("screenshot", str(logs / (name + ".png")))

        def element(identifier, value="", timeout=120, pid=None):
            deadline = time.monotonic() + timeout
            raw = ""
            while time.monotonic() < deadline:
                try:
                    raw = client("ui", "describe-all", "--json")
                except subprocess.CalledProcessError:
                    # SpringBoard can report no frontmost app while switching processes.
                    if time.monotonic() >= deadline:
                        raise
                    time.sleep(2)
                    continue
                (logs / "upgrade-ui.json").write_text(raw)
                rows = json.loads(raw)
                if any("HALF CAM" in (r.get("AXLabel") or "") and "通知" in r["AXLabel"] for r in rows):
                    decline = next(r for r in rows if r.get("AXLabel") == "不允许")
                    press(decline["frame"])
                    print("Declined simulator notifications", flush=True)
                    time.sleep(2)
                    continue
                if pid and any(str(r.get("pid")) == pid and r.get("frame", {}).get("width", 0) > 0
                               and r.get("type") != "Application" for r in rows):
                    print("Baseline UI ready", pid, flush=True)
                    return
                for item in rows:
                    if identifier is None:
                        break
                    if item.get("AXUniqueId") == identifier and value in str(item.get("AXValue", "")):
                        print(identifier, item.get("AXValue"), flush=True)
                        return item["frame"]
                time.sleep(1)
            raise AssertionError((identifier, value, raw[:450]))

        def tap(key, value=""):
            press(element(key, value))

        def press(f):
            client("ui", "tap", str(round(f["x"] + f["width"]/2)), str(round(f["y"] + f["height"]/2)))

        for path in (old, app):
            info = plistlib.loads((path / "Info.plist").read_bytes())
            assert info["CFBundleIdentifier"] == APP and "iPhoneSimulator" in info["CFBundleSupportedPlatforms"]
            if path == old:
                assert info["CFBundleShortVersionString"] == "1.1.0"
            sim("install", device, path)
            installed = Path(sim("get_app_container", device, APP, "app"))
            for name in ("HalfCam", "HalfCam.debug.dylib"):
                if (path / name).exists():
                    assert (installed / name).read_bytes() == (path / name).read_bytes()
            print("Installed", info["CFBundleShortVersionString"], info["CFBundleVersion"], flush=True)
            sim("privacy", device, "grant", "camera", APP)
            if path == old:
                root = container()
                assert not root.exists()
                original = seed(root)
                hashes = files(root)
                old_pid = launch()
                element(None, pid=old_pid, timeout=150)
                shot("baseline")
                sim("launch", device, "com.apple.Preferences")
                time.sleep(3)
                sim("terminate", device, APP)
                assert "showsGrid" not in json.loads((root / "store.json").read_text())

        def cold_launch(label):
            pid = launch()
            print(label, pid, flush=True)
            time.sleep(8)
            shot(label)
            return pid

        try:
            first = cold_launch("after-install")
            tap("camera.shutter", "第 2 格 · 可拍")
            element("camera.shutter", "请过片")
            shot("captured")
            saved = snapshot()
            sim("terminate", device, APP)
            second = cold_launch("reopened")
            assert first != second
            element("camera.shutter", "请过片")
            assert snapshot() == saved
            print("Cold launch verified", first, second, flush=True)
            sim("terminate", device, APP)
            sim("privacy", device, "grant", "photos-add", APP)
            sim("privacy", device, "grant", "photos", APP)
            time.sleep(3)
            launch()
            for i in range(2):
                if i == 0:
                    tap("camera.album")
                tap("album.rollMenu")
                tap("album.deleteRoll")
                element("confirm.exportFirst")
                rows = json.loads((logs / "upgrade-ui.json").read_text())
                message = next(item["AXLabel"] for item in rows if "张未导出" in (item.get("AXLabel") or ""))
                print(message, flush=True)
                full = "无法确认" not in message
                assert ("还有 4 张未导出" if full else "还有 2 张未导出") in message
                shot("warning" + str(i))
                tap("confirm.cancel")
                element("album.rollMenu")
            assert files(container()).items() >= hashes.items()
            data = json.loads((container() / "store.json").read_text())
            album = next(r for r in data["rolls"] if r["state"] == "ready")
            if full:
                assert not any(f.get("exportedPairAssetIds") or f.get("exportedAssetIds") for f in album["frames"])
            else:
                assert album["frames"][0]["exportedPairAssetIds"] == ["pair/1"]
                assert album["frames"][-1]["exportedAssetIds"] == ["single/7"]
                print("Unverified warning only. Full Photos audit not exercised.", flush=True)
            print("Checked warnings and cancelled twice. Original files intact.", flush=True)
            sim("terminate", device, APP)
            launch()
            f = element("camera.wind")
            import math
            def point(angle):
                return [str(round(f["x"] + (0.5 + 0.428 * math.cos(angle))*f["width"])),
                        str(round(f["y"] + (0.5 + 0.428 * math.sin(angle))*f["height"]))]
            for index, duration in enumerate(("0.065", "0.08", "0.05", "0.09", "0.06", "0.07")):
                angle = (index-1)*math.pi/2
                client("ui","swipe", *point(angle), *point(angle+1.93), "--duration", duration, "--delta", "2")
                try:
                    element("camera.shutter", "第 3 格 · 可拍", timeout=2)
                    break
                except AssertionError:
                    if index == 5:
                        raise
            shot("advanced")
            sim("launch", device, "com.apple.Preferences")
            time.sleep(2)
            assert snapshot(advanced=True, audited=full) == saved
        except Exception:
            shot("stalled")
            raise


def check(device, app, work, contact_only=False, album_only=False, library_only=False, mx_only=False, layout=None, large_text=False, polish_only=False, layout_finish=None, express_only=False, lights_only=False, pickup_only=False, play_only=False, unload_only=False, guide_only=False, quality_only=False):
    sim("bootstatus", device, "-b")
    sim("install", device, app)
    if os.environ.get("DATA_MARK_SET"):
        from mark_ii_data import session
        with session(device, APP, work, sim) as test:
            exercise(device, test, contact_only, album_only, library_only, mx_only, layout, large_text, polish_only, layout_finish, express_only, lights_only, pickup_only, play_only, unload_only, guide_only, quality_only)
    else:
        exercise(device, xcode_tests(device, work), contact_only, album_only, library_only, mx_only, layout, large_text, polish_only, layout_finish, express_only, lights_only, pickup_only, play_only, unload_only, guide_only, quality_only)


def xcode_tests(device, work):
    tests = work / "MarkIITests"
    shutil.copytree(SCRIPTS / tests.name, tests)
    command = ["xcodebuild", "-project", tests / "MarkIITests.xcodeproj", "-scheme", tests.name,
               "-destination", f"platform=iOS Simulator,id={device}", "-derivedDataPath", work / "build",
               "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
               "COMPILER_INDEX_STORE_ENABLE=NO", "-quiet"]

    def test(name):
        print(f"Running {name}", flush=True)
        result = work / f"{name}.xcresult"
        run = subprocess.run([*command, "-resultBundlePath", result, "test-without-building",
                              f"-only-testing:MarkIITests/MarkIITests/{name}"], timeout=180)
        if not result.exists():
            run.check_returncode()
            raise RuntimeError(f"Missing xcresult for {name}")
        summary = json.loads(subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result],
            text=True, timeout=30))
        if run.returncode or summary["passedTests"] != 1 or summary["failedTests"] or summary["skippedTests"]:
            failures = json.dumps(summary.get("testFailures", []), ensure_ascii=False)
            raise AssertionError(f"{name} did not run and pass exactly once. {failures}")

    subprocess.run([*command, "build-for-testing"], check=True, timeout=240)
    return test


def exercise(device, test, contact_only, album_only, library_only, mx_only, layout, large_text, polish_only, layout_finish, express_only, lights_only, pickup_only, play_only, unload_only, guide_only, quality_only):
    container = Path(sim("get_app_container", device, APP, "data"))
    root = container / "Library/Application Support/HalfCam"
    if device not in container.parts or root.exists():
        raise RuntimeError("Expected an empty HalfCam sandbox on the new device")
    language = layout[0] if layout else "zh-Hans"
    if os.environ.get("DATA_MARK_SET"):
        # idb can relaunch the app without simctl's initial language arguments.
        prefs = container / "Library/Preferences" / (APP + ".plist")
        prefs.parent.mkdir(exist_ok=True)
        values = plistlib.loads(prefs.read_bytes()) if prefs.exists() else {}
        values.update({"halfcam.language": language, "AppleLanguages": [language]})
        # These seeded UI scenarios start after the upgrade guide. The guide itself
        # is tested separately on fresh installations and upgrades.
        bundle = Path(sim("get_app_container", device, APP, "app"))
        version = plistlib.loads((bundle / "Info.plist").read_bytes())["CFBundleShortVersionString"]
        if guide_only not in ("fresh", "access"):
            values["halfcam.release.seen." + version + ".guide"] = True
            values["halfcam.guide.returning." + version] = True
        if library_only:
            values.update({"halfcam.album.photos": True, "halfcam.album.favorites": True})
        if layout:
            # Only seed the disposable layout sandbox. Keep all locales on the same finish.
            values["halfcam.bodySeries"] = "PZ5ENFFGC6TRR9"
            worn = {
                "free": 8911, "service.free": 1711, "first.free": 1761696000,
                "use.free.advance": 6994, "priorWind.free": 1711, "pairs.free": 138,
                "pad.free.0": 3211, "pad.free.3": 1419, "pad.free.4": 1850, "pad.free.8": 720,
                "measured.free.7": 5084, "measured.free.0": 1910,
                "tooth.free.2": 265000, "tooth.free.3": 160000, "tooth.free.4": 149000,
                "wheel.free.7": 5084, "wheel.free.0": 1910, "ev.up.free": 81, "ev.down.free": 6,
                "use.free.latch": 130, "use.free.mode": 290, "use.free.mx": 138,
                "use.free.rewind": 168, "since.free": 20550, "left.free": 4630, "right.free": 720, "middle.free": 1850
            }
            finish = layout_finish or "free"
            if layout_finish:
                values["halfcam.debugTier"] = layout_finish
            values["halfcam.shutters"] = {"free": 1600, "yearly": 600, "lifetime": 36}
            values["halfcam.shutters"].update({k.replace("free", finish): v for k, v in worn.items()})
        if large_text:
            values["UIPreferredContentSizeCategoryName"] = "UICTContentSizeCategoryAccessibilityXXXL"
        prefs.write_bytes(plistlib.dumps(values))
    if guide_only == "access":
        sim("privacy", device, "revoke", "camera", APP)
        sim("launch", device, APP, "-halfcam.language", language, "-AppleLanguages", f"({language})")
        test("testDeniedGuide")
        stored = json.loads((root / "store.json").read_text())
        assert stored["hasCompletedOnboarding"] and not stored["rolls"] and stored["loadsThisMonth"] == 0
        return
    if guide_only == "fresh":
        sim("privacy", device, "revoke", "photos-add", APP)
        sim("privacy", device, "grant", "camera", APP)
        sim("launch", device, APP, "-halfcam.language", language, "-AppleLanguages", f"({language})")
        # Force the first write to fail only in this initially empty, disposable sandbox.
        destination = root / "rolls"
        def block_first_frame():
            stored = json.loads((root / "store.json").read_text())
            assert stored["guideRollID"] == stored["currentRollId"]
            first = stored["rolls"][0]
            assert first["isTutorial"] and not first["frames"] and first["id"] == stored["guideRollID"]
            folder = destination / str(uuid.UUID(first["id"])).upper()
            destination.mkdir(exist_ok=True)
            if folder.is_dir():
                folder.rmdir()
            folder.touch(exist_ok=False)

        test("testFreshGuide", checkpoint=block_first_frame)
        stored = json.loads((root / "store.json").read_text())
        first = stored["rolls"][0]
        assert first["armed"] and not first["frames"] and first["shotCount"] == 0
        (destination / str(uuid.UUID(first["id"])).upper()).unlink()
        sim("terminate", device, APP)
        sim("launch", device, APP, "-halfcam.language", language, "-AppleLanguages", f"({language})")
        dcim = Path(os.environ["DATA_MARK_SET"]) / device / "data/Media/DCIM"
        def photos():
            return {f for f in dcim.glob("*/*") if f.suffix.lower() in (".jpeg", ".jpg", ".heic")}
        before = photos()
        test("testResumeFreshGuide")
        stored = json.loads((root / "store.json").read_text())
        assert not stored["hasCompletedOnboarding"] and photos() == before
        assert not any(f.get("exportedPairAssetIds") for f in stored["rolls"][0]["frames"])
        sim("terminate", device, APP)
        sim("privacy", device, "grant", "photos-add", APP)
        sim("launch", device, APP, "-halfcam.language", language, "-AppleLanguages", f"({language})")
        test("testSaveFreshGuide")
        stored = json.loads((root / "store.json").read_text())
        left, right = stored["rolls"][0]["frames"]
        assert len(left["exportedPairAssetIds"]) == 1 and left["exportedPairAssetIds"] == right["exportedPairAssetIds"]
        saved = photos() - before
        assert len(saved) == 1, saved
        from PIL import Image
        with Image.open(next(iter(saved))) as image:
            assert image.format == "JPEG" and image.width > image.height
            image.load()
            h = image.height
            w = h * 3 // 4
            gap = max(1, int(h / 160 + 0.5))
            assert image.width == w * 2 + gap, image.size
            # Ignore JPEG ringing at the two edges and check both actual photographs.
            from PIL import ImageStat
            gray = image.convert("L")
            seam = gray.crop((w + 1, 0, w + gap - 1, h))
            assert ImageStat.Stat(seam).mean[0] < 5
            for start in (0, w + gap):
                assert ImageStat.Stat(gray.crop((start, 0, start + w, h))).stddev[0] > 10
            print("Tutorial photo saved:", image.size, "black seam:", gap, flush=True)
        sim("terminate", device, APP)
        sim("launch", device, APP, "-halfcam.language", language, "-AppleLanguages", f"({language})")
        test("testFinishFreshGuide")
        assert photos() - before == saved
        stored = json.loads((root / "store.json").read_text())
        assert stored["hasCompletedOnboarding"] and stored["loadsThisMonth"] == 0
        assert len(stored["rolls"]) == 1 and stored["rolls"][0]["shotCount"] == 2
        assert stored["rolls"][0]["state"] == "ready" and not stored.get("currentRollId")
        test("testFirstStandardRollAfterGuide")
        stored = json.loads((root / "store.json").read_text())
        current = next(r for r in stored["rolls"] if r["id"] == stored["currentRollId"])
        assert current["capacity"] == 12 and not current.get("isTutorial")
        assert stored["loadsThisMonth"] == 1 and len(stored["rolls"]) == 2
        return
    shooting, ready = library(root)

    def launch():
        sim("launch", device, APP, "-halfcam.language", language, "-AppleLanguages", f"({language})")

    def snapshot():
        return json.loads((root / "store.json").read_text())

    def roll(rid):
        return next(r for r in snapshot()["rolls"] if r["id"] == rid)

    def expect(predicate, description):
        deadline = time.monotonic() + 8
        while not predicate():
            if time.monotonic() >= deadline:
                raise AssertionError(description)
            time.sleep(0.1)

    sim("privacy", device, "grant", "photos-add", APP)
    sim("privacy", device, "grant", "camera", APP)
    if guide_only:
        launch()
        if guide_only == "settings":
            test("testReleaseNotesSwipe")
            return
        test("testGuideAndReturn")
        expect(lambda: snapshot().get("currentRollId") == shooting, "Tutorial did not restore the parked roll")
        assert snapshot()["loadsThisMonth"] == 1 and snapshot()["skipGranted"] == 1
        test("testAlbumExperiments")
        test("testAlbumPagingAfterGuide")
        test("testReleaseNotesSwipe")
        return
    if unload_only:
        data = snapshot()
        data["rolls"] = [roll(ready)]
        data.pop("currentRollId")
        (root / "store.json").write_text(json.dumps(data))
        launch()
        test("testLoadedRollModeChange")
        stored = snapshot()
        current = roll(stored["currentRollId"])
        assert current["shotCount"] == 0 and stored["strictMode"] and stored["loadsThisMonth"] == 2
        print("Same loaded roll, strict on/off/on and cancel passed.")
        return
    if lights_only:
        from PIL import Image
        launch()
        test("testStereoEntryLights")
        logs = Path(os.environ["DATA_MARK_LOG"])
        for phase in ("entry", "return", "resume"):
            seen = set()
            for path in logs.glob(f"layout-lights-{phase}-*.png"):
                with Image.open(path) as image:
                    strip = image.convert("RGB").resize((100, 30))
                    for slot in range(4):
                        r, g, b = strip.getpixel((19 + 19 * slot, 15))
                        if r > 165 and 115 < g < 220 and b < 155 and r > b + 65:
                            seen.add(slot)
            assert seen == set(range(4)), (phase, seen)
            print("Four active positions verified:", phase, flush=True)
        return
    if express_only:
        data = snapshot()
        waiting = roll(ready)
        waiting.pop("developedAt")
        waiting.update(state="canDevelop")
        data["rolls"] = [waiting]
        data.pop("currentRollId")
        (root / "store.json").write_text(json.dumps(data))
        launch()
        def check_cancel():
            nonlocal deadline
            assert snapshot()["skipGranted"] == 1 and "expressSeconds" not in roll(ready)
            deadline = roll(ready)["developReadyAt"]
        deadline = None
        test("testExpressOrder", checkpoint=check_cancel)
        saved = roll(ready)
        assert saved["expressSeconds"] > 0
        assert abs(deadline - saved["developReadyAt"] - saved["expressSeconds"]) <= 1
        assert snapshot()["skipGranted"] == snapshot()["skipPurchased"] == 0
        sim("terminate", device, APP)
        launch()
        test("testExpressPickup")
        assert roll(ready)["state"] == "ready" and roll(ready)["expressSeconds"] == saved["expressSeconds"]
        assert snapshot()["skipGranted"] == snapshot()["skipPurchased"] == 0
        print("Express confirmation, last ticket, relaunch and pickup passed.")
        return
    if layout:
        data = snapshot()
        data["rolls"] = [roll(ready)]
        data.pop("currentRollId")
        (root / "store.json").write_text(json.dumps(data))
        logs = Path(os.environ["DATA_MARK_LOG"])
        for index, language in enumerate(layout):
            if index:
                sim("terminate", device, APP)
            launch()
            destination = logs / language
            destination.mkdir(exist_ok=True)
            try:
                if pickup_only:
                    def inspect_output():
                        from PIL import Image
                        ext = "jpg" if language == "zh-Hans" else "png"
                        # Encoding the 16 MP export can outlast the share animation.
                        pattern = "*/HALF-CAM." + ext
                        expect(lambda: any((container / "tmp").glob(pattern)), "Missing pickup " + ext)
                        files = list((container / "tmp").glob(pattern))
                        assert len(files) == 1, files
                        with Image.open(files[0]) as image:
                            # Simulator always uses the 9x high-resolution 400 x 500 print.
                            assert image.size == (3600, 4500), image.size
                            if ext == "png":
                                assert image.mode == "RGBA" and image.getpixel((0, 0))[3] == 0
                            print("Pickup output", image.size, image.mode, flush=True)
                        shutil.copyfile(files[0], destination / ("pickup." + ext))
                    test("testPickupFlow", language=language, checkpoint=inspect_output)
                    assert (destination / ("pickup.jpg" if language == "zh-Hans" else "pickup.png")).exists()
                else:
                    test("testLayoutTour", language=language)
            finally:
                for shot in [*logs.glob("layout-*.png"), *logs.glob("testLayoutTour.*"), *logs.glob("testPickupFlow.*")]:
                    shot.replace(destination / shot.name)
        if layout_finish:
            sim("terminate", device, APP)
            launch()
            test("testRefinishBody")
            expected = dict(values["halfcam.shutters"])
            expected["service." + finish] = expected[finish]
            expected["priorWind." + finish] += expected["use." + finish + ".advance"]
            for key in list(expected):
                if key.startswith(("measured.", "tooth.", "pad.", "cloth.", "base.", "use.", "wheel.", "ev.", "since.", "left.", "middle.", "right.", "wipe.", "cleanBase.")) and finish in key.split("."):
                    del expected[key]
            # Verify restoration in a fresh app process. cfprefsd may defer its file flush.
            sim("terminate", device, APP)
            launch()
            test("testReopenedBody")
            deadline = time.monotonic() + 30
            while True:
                saved = plistlib.loads(prefs.read_bytes())
                actual = saved["halfcam.shutters"]
                if actual == expected:
                    break
                if time.monotonic() >= deadline:
                    raise AssertionError(f"Expected {expected}, found {actual}")
                time.sleep(0.25)
            assert saved["halfcam.bodySeries"] == values["halfcam.bodySeries"]
            print("Verified refinish persistence and independent body histories.", flush=True)
        return
    if polish_only or play_only:
        # Exercise two real failure boundaries using only this disposable simulator.
        data = snapshot()
        active = next(item for item in data["rolls"] if item["id"] == shooting)
        active.update(shotCount=12, tailFrames=2, leaderConsumed=True)
        folder = root / "rolls" / shooting
        folder.mkdir(exist_ok=True)
        for i in range(12):
            sample = roll(ready)["frames"][i % 7]
            name = f"{i + 1:03}.jpg"
            shutil.copyfile(root / "rolls" / ready / sample["fileName"], folder / name)
            active["frames"].append(dict(id=ident(), index=i+1, shotAt=sample["shotAt"], fileName=name,
                                         developed=False, leakStrength=0, leakAngle=0, leakHue=0))
        (root / "store.json").write_text(json.dumps(data))
        launch()
        test("testTailAndMX")
        expect(lambda: roll(shooting)["state"] == "canDevelop", "Could not rewind after +2")
        assert roll(shooting)["shotCount"] == 14 and roll(shooting)["frames"][-1]["secondExposure"]
        sim("terminate", device, APP)
        assert roll(shooting)["returnTicket"] and snapshot()["returnTicketIssued"]
        if play_only:
            # Provide synthetic positives for the freshly earned ticket.
            data = snapshot()
            earned = next(item for item in data["rolls"] if item["id"] == shooting)
            earned.update(state="ready", developedAt=int(time.time()))
            for i, frame in enumerate(earned["frames"]):
                sample = roll(ready)["frames"][i % 7]
                name = f"{i+1:03}_pos.jpg"
                shutil.copyfile(root / "rolls" / ready / sample["posFileName"], folder / name)
                frame.update(developed=True, posFileName=name)
            (root / "store.json").write_text(json.dumps(data))
            launch()
            test("testPhotoAssignment")
            current = snapshot()
            fresh = roll(current["currentRollId"])
            assert fresh["assignmentID"] == "walk" and fresh["shotCount"] == 1 and not fresh.get("promptsPaused")
            return
        # Make the first pair unreadable, then restore it after the other three prints commit.
        original = snapshot()
        path = root / "rolls" / ready / roll(ready)["frames"][0]["posFileName"]
        hidden = path.with_suffix(".hold")
        path.rename(hidden)
        launch()
        def recover():
            frames = roll(ready)["frames"]
            assert not frames[0].get("exportedPairAssetIds") and frames[-1]["exportedAssetIds"]
            hidden.rename(path)
        test("testResumeUnwrittenPrints", recover)
        sim("terminate", device, APP)
        def verify_exports():
            frames = roll(ready)["frames"]
            for i in (0, 2, 4):
                ids = frames[i]["exportedPairAssetIds"]
                assert len(ids) == 1 and ids == frames[i+1]["exportedPairAssetIds"]
            assert len(frames[-1]["exportedAssetIds"]) == 1
        verify_exports()
        # Start with a clean synthetic selection. Block only the primary index after loading.
        index = root / "store.json"
        index.write_text(json.dumps(original))
        # idb can relaunch the process while the primary is blocked. The
        # previous scenario's backup has three prints already marked.
        (root / "store.backup.json").write_text(json.dumps(original))
        launch()
        time.sleep(3)
        index.rename(root / "original.json")
        index.mkdir()
        (index / "block").touch()
        def allow_index():
            (index / "block").unlink()
            index.rmdir()
        test("testRetryPrintRecord", allow_index)
        verify_exports()
        print("Tail +2, MX, partial export and checkpoint-only retry passed.")
        return
    if mx_only:
        import hashlib
        data = snapshot()
        next(item for item in data["rolls"] if item["id"] == shooting)["capacity"] = 2
        (root / "store.json").write_text(json.dumps(data))
        launch()
        test("testMXKeepAndResume")
        sim("terminate", device, APP)
        current = roll(shooting)
        first = current["pendingExposure"]
        folder = root / "rolls" / shooting
        assert current["shotCount"] == 1 and current["armed"] and not current["frames"][0].get("secondExposure")
        original = hashlib.sha256((folder / first["fileName"]).read_bytes()).digest()
        print("MX toggles, cancellation, keep and final pending exposure passed.", flush=True)
        launch()
        test("testMXFinishAndExport")
        expect(lambda: roll(shooting)["frames"][-1].get("exportedPairAssetIds"), "Missing pair asset")
        sim("terminate", device, APP)
        result = roll(shooting)
        left, right = result["frames"]
        assert result["shotCount"] == 2 and result["state"] == "ready" and not result.get("pendingExposure")
        assert right["id"] == first["id"] and right["fileName"] == first["fileName"]
        assert hashlib.sha256((folder / right["fileName"]).read_bytes()).digest() == original
        names = {left["fileName"], right["fileName"], right["secondExposure"]["fileName"]}
        assert len(names) == 3 and all((folder / name).stat().st_size > 0 for name in names)
        assert all(f["developed"] and (folder / f["posFileName"]).stat().st_size > 0 for f in (left, right))
        assert left["exportedPairAssetIds"] == right["exportedPairAssetIds"] and len(left["exportedPairAssetIds"]) == 1
        assert snapshot()["skipGranted"] == 0 and snapshot()["loadsThisMonth"] == 1
        print("MX resume, rewind, rush ticket, pickup, three negatives, two prints and pair export passed.", flush=True)
        launch()
        test("testSingleAfterMX")
        expect(lambda: snapshot().get("currentRollId") and roll(snapshot()["currentRollId"])["shotCount"] == 1,
               "New roll did not record a single exposure")
        new = roll(snapshot()["currentRollId"])
        assert new["capacity"] == 12 and new["id"] != shooting and snapshot()["loadsThisMonth"] == 2
        assert not new.get("pendingExposure") and not new["frames"][0].get("secondExposure")
        assert hashlib.sha256((folder / right["fileName"]).read_bytes()).digest() == original
        print("New 12-frame roll, first ordinary exposure and previous MX negative verified.")
        return
    launch()
    if library_only:
        import copy
        sim("terminate", device, APP)
        sim("privacy", device, "revoke", "photos-add", APP)
        launch()
        test("testDeniedRollExport")
        sim("terminate", device, APP)
        assert not any(f.get("exported") or f.get("exportedAssetIds") or f.get("exportedPairAssetIds")
                       for f in roll(ready)["frames"])
        sim("privacy", device, "grant", "photos-add", APP)
        launch()
        test("testGrantedRollExport")
        expect(lambda: roll(ready)["frames"][-1].get("exportedAssetIds"), "Missing odd-frame asset")
        sim("terminate", device, APP)
        frames = roll(ready)["frames"]
        assets = set(frames[-1]["exportedAssetIds"])
        for left, right in zip(frames[0:6:2], frames[1:6:2]):
            pair = left["exportedPairAssetIds"]
            assert pair == right["exportedPairAssetIds"] and len(pair) == 1
            assets.update(pair)
        assert len(assets) == 4 and snapshot()["currentRollId"] == shooting
        print("Cancellation, denial, regrant, three pairs and one single passed.", flush=True)

        # Populate only the disposable device's sandbox, leaving all seven source files intact.
        data = snapshot()
        original = roll(ready)
        data["rolls"] = [roll(shooting)]
        for index in range(100):
            item = copy.deepcopy(original)
            item.update(id=ident(), albumName=f"QA-{index:03}", developedAt=original["developedAt"] - (99-index)*86400,
                        filmId="kodak_gold_200" if index % 2 else "kodak_portra_400")
            folder = root / "rolls" / item["id"]
            folder.mkdir()
            for frame in item["frames"]:
                frame.update(id=ident(), shotAt=item["developedAt"]-100+frame["index"], exported=False,
                             exportedAssetIds=[], exportedPairAssetIds=[])
                for name in ("fileName", "posFileName"):
                    os.link(root / "rolls" / ready / frame[name], folder / frame[name])
            # Both ends of the sort must have a full-length strip on first
            # appearance. Give each frame its own path and no cached preview.
            if index in (0, 99):
                item.update(capacity=72, shotCount=72)
                for number in range(8, 73):
                    source = original["frames"][(number - 1) % 7]
                    extra = dict(source, id=ident(), index=number,
                                 shotAt=item["developedAt"] - 100 + number,
                                 exported=False, exportedAssetIds=[], exportedPairAssetIds=[],
                                 fileName=f"{number:03}.jpg", posFileName=f"{number:03}_pos.jpg")
                    for name in ("fileName", "posFileName"):
                        os.link(root / "rolls" / ready / source[name], folder / extra[name])
                    item["frames"].append(extra)
            data["rolls"].append(item)
        assert sum(len(r["frames"]) for r in data["rolls"]) == 830
        (root / "store.json").write_text(json.dumps(data))
        launch()
        if os.environ.get("DATA_MARK_SET"):
            dcim = Path(os.environ["DATA_MARK_SET"]) / device / "data/Media/DCIM"
            before_print = set(dcim.glob("*/*"))
        test("testHundredRollFilter")
        assert len(snapshot()["rolls"]) == 101
        print("100 rolls, 830 frames including two 72-frame rolls, stock filter, ascending sort and viewer passed.", flush=True)
        if os.environ.get("DATA_MARK_SET"):
            from PIL import Image, ImageStat
            if before_print:
                prints = [f for f in set(dcim.glob("*/*")) - before_print if f.suffix.lower() in (".jpeg", ".jpg")]
                assert len(prints) == 1, prints
                with Image.open(prints[0]) as image:
                    assert image.format == "JPEG" and image.width > image.height
                    image.verify()
                shutil.copyfile(prints[0], Path(os.environ["DATA_MARK_LOG"]) / "clip-print.jpg")
            for page in (1, 2):
                with Image.open(Path(os.environ["DATA_MARK_LOG"]) / f"layout-cold-{page}.png") as image:
                    w, h = image.size
                    for x in (0.25, 0.75):
                        cell = image.crop((int(w*(x-.18)), int(h*.22), int(w*(x+.18)), int(h*.78)))
                        assert max(ImageStat.Stat(cell.convert("RGB")).stddev) > 5, (page, x, "blank preview")
            sim("terminate", device, APP)
            data = snapshot()
            ordered = sorted((r for r in data["rolls"] if r["state"] == "ready"), key=lambda r:r["developedAt"])
            # The filter test persisted ascending order. Seed another roll
            # with one unsaved favorite and one already individually saved.
            # A single composite must leave all original photo checkpoints untouched.
            assert all(not f.get("exported") and not f.get("exportedPairAssetIds") and
                       not f.get("exportedAssetIds") for r in ordered for f in r["frames"])
            other = ordered[-1]["frames"]
            other[2]["favorite"] = other[6]["favorite"] = True
            other[6].update(exported=True, exportedAssetIds=list(frames[-1]["exportedAssetIds"]))
            (root / "store.json").write_text(json.dumps(data))
            launch()
            test("testAlbumFavorites")
            with Image.open(Path(os.environ["DATA_MARK_LOG"]) / "layout-ascending.png") as image:
                w, h = image.size
                for x in (0.25, 0.75):
                    cell = image.crop((int(w*(x-.18)), int(h*.22), int(w*(x+.18)), int(h*.78)))
                    assert max(ImageStat.Stat(cell.convert("RGB")).stddev) > 5, (x, "ascending blank preview")
            sim("terminate", device, APP)
            singles = [f for r in snapshot()["rolls"] for f in r["frames"] if f.get("exportedAssetIds")]
            assert len(singles) == 4 and all(f.get("favorite") and not f.get("exportedPairAssetIds") for f in singles)
            ids = {f["exportedAssetIds"][0] for f in singles}
            assert len(ids - assets) == 3 and all(len(f["exportedAssetIds"]) == 1 for f in singles)
            print("First four previews, two-roll favorites, three new Photos identifiers, no duplicate passed.")
        return
    if album_only:
        original = roll(ready)
        folder = root / "rolls" / ready
        expected = {
            frame["id"]: tuple((folder / frame[key]).read_bytes() for key in ("fileName", "posFileName"))
            for frame in original["frames"]
        }
        test("testAlbumTools")
        recovered = roll(ready)
        assert recovered["albumName"] == "Kyoto" and recovered["state"] == "ready"
        assert snapshot()["currentRollId"] == shooting and snapshot()["loadsThisMonth"] == 1
        assert [f["id"] for f in recovered["frames"]] == [f["id"] for f in original["frames"]]
        for frame in recovered["frames"]:
            actual = tuple((folder / frame[key]).read_bytes() for key in ("fileName", "posFileName"))
            assert actual == expected[frame["id"]]
            assert not any(frame.get(key) for key in ("exported", "exportedAssetIds", "exportedPairAssetIds"))
        print("Filter, naming, password export, delete, restore and album index passed.")
        return
    if contact_only:
        test("testContactOdd")
        sim("terminate", device, APP)
        import base64
        notes = json.loads(base64.b64decode(roll(ready)["contactNotes"]))
        assert sorted(notes["marked"]) == [1, 6] and notes["name"] == "Dec 20"
        assert len(notes["lines"]) == 1 and len(notes["lines"][0]["points"]) >= 2
        assert not any(f.get("exported") or f.get("exportedPairAssetIds") for f in roll(ready)["frames"])
        stored = snapshot()
        album = next(r for r in stored["rolls"] if r["id"] == ready)
        samples = sorted((SCRIPTS.parent / "HalfCam/Resources/samples").glob("*/*.jpg"))
        folder = root / "rolls" / ready
        album.update(capacity=72, shotCount=72)
        for i in range(72):
            if i >= 7:
                pos = f"{i + 1:03}_pos.jpg"
                shutil.copyfile(samples[i % len(samples)], folder / pos)
                album["frames"].append(dict(album["frames"][0], id=ident(), index=i + 1, posFileName=pos))
            album["frames"][i]["exportedPairAssetIds"] = [f"asset-{i // 2}"]
        (root / "store.json").write_text(json.dumps(stored))
        launch()
        test("testContactLong")
        sim("terminate", device, APP)
        assert [f["exportedPairAssetIds"] for f in roll(ready)["frames"]] == [[f"asset-{i // 2}"] for i in range(72)]
        # The second page must not silently skip an unreadable photo.
        (folder / album["frames"][-1]["posFileName"]).write_bytes(b"truncated")
        launch()
        test("testContactMissingLastFrame")
        print("Odd, fully exported 72-frame and damaged contact sheets passed.")
        return
    if quality_only:
        test("testAddOnStorageNotices")
    # A file occupying the new roll's directory forces a real write error.
    blocker = root / "rolls" / shooting
    if blocker.is_dir():
        blocker.rmdir()
    blocker.touch(exist_ok=False)
    def allow_retry():
        expect(lambda: roll(shooting)["armed"], "Failed shot did not preserve the armed frame")
        assert roll(shooting)["shotCount"] == 0 and snapshot()["loadsThisMonth"] == 1
        blocker.unlink()

    if os.environ.get("DATA_MARK_SET"):
        test("testWriteFailureThenRetry", allow_retry)
    else:
        test("testStrictAndWriteFailure")
        allow_retry()
        test("testRetryAndSelection")
    expect(lambda: roll(shooting)["shotCount"] == 1, "Retry did not save exactly one frame")
    assert not roll(shooting)["armed"]
    assert (blocker / roll(shooting)["frames"][0]["fileName"]).stat().st_size > 0
    expect(lambda: roll(ready)["frames"][4].get("exportedAssetIds"), "The fifth frame was not saved")
    assert [f["index"] for f in roll(ready)["frames"] if f.get("exportedAssetIds")] == [5]
    assert not any(f.get("exportedPairAssetIds") for f in roll(ready)["frames"])

    sim("terminate", device, APP)
    launch()
    assert "shotUTCOffset" in roll(shooting)["frames"][0]
    # A failed backup checkpoint must block unlink, even after a successful export.
    backup = root / "store.backup.json"
    backup.unlink(missing_ok=True)
    backup.mkdir()
    test("testProtectedDelete")
    expect(lambda: ready in snapshot().get("pendingRollRemovals", []), "Missing durable cleanup marker")
    assert ready not in [r["id"] for r in snapshot()["rolls"]]
    assert (root / "rolls" / ready).is_dir()
    sim("terminate", device, APP)
    backup.rmdir()
    launch()
    expect(lambda: not (root / "rolls" / ready).exists(), "Cleanup retry failed")
    expect(lambda: not snapshot().get("pendingRollRemovals"), "Cleanup marker not retired")
    assert ready not in [r["id"] for r in json.loads(backup.read_text())["rolls"]]
    assert (blocker / roll(shooting)["frames"][0]["fileName"]).is_file()
    if quality_only:
        print("Add-on notices, manual retry, export, archive handoff and protected deletion passed.")
        return
    test("testGuideAndReturn")
    expect(lambda: snapshot().get("currentRollId") == shooting, "Tutorial did not restore the parked roll")
    assert snapshot()["loadsThisMonth"] == 1 and snapshot()["skipGranted"] == 1
    assert roll(shooting)["shotCount"] == 1
    sim("terminate", device, APP)
    stored = snapshot()
    next(item for item in stored["rolls"] if item["id"] == shooting)["armed"] = True
    (root / "store.json").write_text(json.dumps(stored))
    sim("privacy", device, "revoke", "camera", APP)
    launch()
    test("testBlockedCapture")
    assert roll(shooting)["shotCount"] == 1 and roll(shooting)["armed"]
    sim("terminate", device, APP)
    sim("privacy", device, "grant", "camera", APP)
    launch()
    test("testOptionalUnload")
    expect(lambda: snapshot().get("currentRollId") is None, "Confirmed unload left the roll in the camera")
    assert not snapshot()["strictMode"] and snapshot()["loadsThisMonth"] == 1
    assert roll(shooting)["state"] == "canDevelop" and roll(shooting)["shotCount"] == 1
    assert not roll(shooting)["armed"]
    print("Mark II UI, storage failure, retry, single export, guide restoration, revocation and unload passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--upgrade-from", type=Path, help="Run capture and relaunch after 1.1.0 through DATA UI")
    parser.add_argument("--runtime", default="com.apple.CoreSimulator.SimRuntime.iOS-17-5")
    parser.add_argument("--contact-only", action="store_true")
    parser.add_argument("--album-only", action="store_true")
    parser.add_argument("--library-only", action="store_true")
    parser.add_argument("--lights-only", action="store_true")
    parser.add_argument("--express-only", action="store_true")
    parser.add_argument("--play-only", action="store_true")
    parser.add_argument("--polish-only", action="store_true")
    parser.add_argument("--mx-only", action="store_true")
    parser.add_argument("--layout", nargs="+", choices=["zh-Hans", "zh-Hant", "en", "ja", "ko"])
    parser.add_argument("--layout-finish", choices=["free", "yearly", "lifetime"],
                        help="Inspect a worn finish with Debug membership overrides on the layout device.")
    parser.add_argument("--large-text", action="store_true")
    parser.add_argument("--device-type", default="iPhone-15-Pro")
    parser.add_argument("--pickup-only", action="store_true", help="Exercise photo selection and export with --layout")
    parser.add_argument("--unload-only", action="store_true", help="Check live strict mode on a newly loaded roll")
    guides = parser.add_mutually_exclusive_group()
    guides.add_argument("--settings-only", dest="guide_only", action="store_const", const="settings",
                        help="Check settings navigation, backup details and release notes")
    guides.add_argument("--guide-only", action="store_true", help="Check the tutorial and release notes from Settings")
    parser.add_argument("--fresh-guide", action="store_true", help="Start --guide-only without a seeded library")
    parser.add_argument("--denied-guide", action="store_true", help="Check denied access and skipping on a fresh install")
    parser.add_argument("--quality-only", action="store_true", help="Check add-ons, shutter recovery and protected deletion")
    args = parser.parse_args()
    if args.quality_only and (not os.environ.get("DATA_MARK_SET") or args.layout or any(
            value for key, value in vars(args).items() if key.endswith("_only") and key != "quality_only")):
        parser.error("Run --quality-only separately through data-simctl qa mark_ii")
    if args.fresh_guide or args.denied_guide:
        if args.guide_only is not True or (args.fresh_guide and args.denied_guide):
            parser.error("Choose one fresh scenario together with --guide-only")
        args.guide_only = "fresh" if args.fresh_guide else "access"
    if args.guide_only and (not os.environ.get("DATA_MARK_SET") or args.layout or any(
            value for key, value in vars(args).items() if key.endswith("_only") and key != "guide_only")):
        parser.error("Run --guide-only separately through data-simctl qa mark_ii")
    if args.unload_only and (not os.environ.get("DATA_MARK_SET") or any(
            [args.layout, args.contact_only, args.album_only, args.library_only, args.mx_only, args.play_only,
             args.polish_only, args.lights_only, args.express_only, args.pickup_only])):
        parser.error("Run --unload-only separately through data-simctl qa mark_ii")
    if args.play_only and (not os.environ.get("DATA_MARK_SET") or any(
            [args.layout, args.contact_only, args.album_only, args.library_only, args.mx_only,
             args.polish_only, args.lights_only, args.express_only])):
        parser.error("Run --play-only separately through data-simctl qa mark_ii")
    if args.pickup_only and not args.layout:
        parser.error("--pickup-only requires --layout")
    if args.lights_only and (not os.environ.get("DATA_MARK_SET") or any(
            [args.layout, args.contact_only, args.album_only, args.library_only, args.mx_only, args.polish_only, args.express_only])):
        parser.error("Run --lights-only separately through data-simctl qa mark_ii")
    if args.express_only and (not os.environ.get("DATA_MARK_SET") or any(
            [args.layout, args.contact_only, args.album_only, args.library_only, args.mx_only, args.polish_only])):
        parser.error("Run --express-only separately through data-simctl qa mark_ii")
    if args.polish_only and (not os.environ.get("DATA_MARK_SET") or any(
            [args.layout, args.contact_only, args.album_only, args.library_only, args.mx_only])):
        parser.error("Run --polish-only separately through data-simctl qa mark_ii")
    if args.layout and (not os.environ.get("DATA_MARK_SET") or any(
            [args.contact_only, args.album_only, args.library_only, args.mx_only])):
        parser.error("Run --layout separately through data-simctl qa mark_ii")
    if not args.layout and (args.layout_finish or ((args.large_text or args.device_type != "iPhone-15-Pro") and not args.guide_only)):
        parser.error("--layout-finish requires --layout. Text size and device type need --layout or --guide-only.")
    info = plistlib.loads((args.app / "Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != APP or "iPhoneSimulator" not in info.get("CFBundleSupportedPlatforms", []):
        parser.error("Expected an iOS Simulator build of HalfCam.app")
    local = Path.home()/".local/bin/data-simctl"
    if (local.is_symlink() or local.exists() or "DATA_MARK_SET" in os.environ) and not (
            os.environ.get("DATA_MARK_SET") and os.environ.get("DATA_QA_TOKEN")
            and shutil.which("xcrun") and Path(shutil.which("xcrun")).resolve() == local.resolve()):
        parser.error("Use ~/.local/bin/data-simctl qa mark_ii")
    if args.upgrade_from and (not os.environ.get("DATA_MARK_SET") or args.layout or any(
            value for key, value in vars(args).items() if key.endswith("_only"))):
        parser.error("Run --upgrade-from separately through data-simctl qa mark_ii")
    device = sim("create", "HalfCam Mark II UI QA", "com.apple.CoreSimulator.SimDeviceType." + args.device_type,
                 args.runtime)
    try:
        with tempfile.TemporaryDirectory(prefix="halfcam-ui-") as work:
            if args.upgrade_from:
                upgrade_capture(device, args.upgrade_from.resolve(), args.app.resolve(), Path(work))
            else:
                check(device, args.app.resolve(), Path(work), args.contact_only, args.album_only, args.library_only, args.mx_only,
                  args.layout, args.large_text, args.polish_only, args.layout_finish, args.express_only, args.lights_only, args.pickup_only, args.play_only, args.unload_only, args.guide_only, args.quality_only)
    finally:
        sim("delete", device)
