"""Upgrade the actual 1.1, 2.0, 2.1 or 2.2 binary to 2.6.10 on an isolated simulator with synthetic records."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import time

from check_mark_ii_simulator import APP, ident, library, sim


def root_for(device):
    return Path(sim("get_app_container", device, APP, "data")) / "Library/Application Support/HalfCam"


def files(root):
    return {p.relative_to(root): hashlib.sha256(p.read_bytes()).digest()
            for p in (root / "rolls").rglob("*") if p.is_file()}


def seed(root):
    library(root)
    index = root / "store.json"
    store = json.loads(index.read_text())
    active, album = store["rolls"]
    for frame in album["frames"][:2]:
        frame.update(exportedPairAssetIds=["pair/1"])
    album["frames"][-1].update(exported=True, exportedAssetIds=["single/7"])
    waiting = dict(active, id=ident(), state="waiting", rewindAt=time.time() - 1,
                   developReadyAt=time.time() + 3000)
    store["rolls"].append(waiting)
    for roll in (active, waiting):
        folder = root / "rolls" / roll["id"]
        folder.mkdir()
        frame = dict(album["frames"][2], id=ident(), index=1, developed=False)
        del frame["posFileName"]
        name = frame["fileName"]
        shutil.copyfile(root / "rolls" / album["id"] / name, folder / name)
        roll.update(leaderConsumed=True, shotCount=1, armed=roll is active, frames=[frame])
    store.update(autoExportPrints=True, loadsThisMonth=2, skipPurchased=3)
    index.write_text(json.dumps(store))
    return store


def check(device, apps, diagnostics=None):
    sim("bootstatus", device, "-b")
    original_version = plistlib.loads((apps[0] / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    assert original_version in ("1.1.0", "2.0.0", "2.1.0", "2.2.0", "2.2.3")
    for app, version in zip(apps, [original_version, "2.6.10"]):
        info = plistlib.loads((app / "Info.plist").read_bytes())
        assert info["CFBundleIdentifier"] == APP and info["CFBundleShortVersionString"] == version
        sim("install", device, app)
        root = root_for(device)
        if version == original_version:
            assert device in root.parts and not root.exists()
            original = seed(root)
            hashes = files(root)
        sim("privacy", device, "grant", "camera", APP)
        pid = sim("launch", device, APP)
        time.sleep(4)
        if diagnostics:
            diagnostics.mkdir(parents=True, exist_ok=True)
            def record(phase):
                raw = (root / "store.json").read_bytes()
                (diagnostics / f"{version}-{phase}.json").write_bytes(raw)
                print(version, phase, pid, len(raw), "showsGrid" in json.loads(raw), flush=True)
            record("4s")
            time.sleep(16)
            record("20s")
        sim("launch", device, "com.apple.Preferences")
        time.sleep(2)
        if diagnostics:
            record("background-2s")
            time.sleep(8)
            record("background-10s")
        sim("terminate", device, APP)
        saved = json.loads((root / "store.json").read_text())
        assert files(root).items() >= hashes.items()
        for key in ("currentRollId", "autoExportPrints", "skipPurchased", "loadsThisMonth", "strictMode"):
            assert saved[key] == original[key], key
        for roll in original["rolls"]:
            actual = next(r for r in saved["rolls"] if r["id"] == roll["id"])
            for key in ("state", "shotCount", "armed", "developReadyAt"):
                assert actual.get(key) == roll.get(key), key
            assert len(roll["frames"]) == len(actual["frames"])
            for before, after in zip(roll["frames"], actual["frames"]):
                for key in ("id", "fileName", "exportedPairAssetIds", "exportedAssetIds"):
                    assert before.get(key, []) == after.get(key, []), key
                assert "shotUTCOffset" not in after
        assert ("showsGrid" in saved) == (version != "1.1.0"), "Expected a real index rewrite"
        if version == "2.6.10":
            assert saved["stereoUsed"] == 0 and saved["stereoPrinted"] == []
        print(version, "passed", len(hashes), "files, active/waiting/ready, exports, preferences and credits")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apps", nargs=2, type=Path)
    parser.add_argument("--diagnostics", type=Path, help="Save synthetic indexes with extended launch and background waits")
    args = parser.parse_args()
    device = sim("create", "HalfCam Upgrade QA", "com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro",
                 "com.apple.CoreSimulator.SimRuntime.iOS-17-5")
    try:
        check(device, args.apps, args.diagnostics)
    finally:
        sim("delete", device)
