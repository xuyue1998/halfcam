#!/usr/bin/env python3
"""Run a built HalfCam.app against synthetic rolls on a disposable simulator.

Requires Pillow and the requested iOS runtime. Never boots or modifies an
existing simulator. Only the installed test copy sees injected faults.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time
import uuid

from PIL import Image, ImageDraw


os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
APP = "com.xuyue.HalfCam"


def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=120).strip()


def until(predicate, description, timeout=90):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if predicate():
            return
        time.sleep(0.25)
    raise AssertionError("Timed out: " + description)


def digest(file):
    return hashlib.sha256(file.read_bytes()).digest()


def ident():
    return str(uuid.uuid4()).upper()


def fixture(directory, size):
    image = Image.new("RGB", size, "#243993")
    ImageDraw.Draw(image).rectangle((0, 0, size[0], size[1] // 2), fill="#f3c786")
    image.save(directory / "source.png")
    out = directory / "source.heic"
    subprocess.run(["sips", "-s", "format", "heic", directory / "source.png", "--out", out],
                   check=True, stdout=subprocess.DEVNULL)
    return out.read_bytes()


def check(device, app, long_rolls):
    sim("bootstatus", device, "-b")
    sim("install", device, app)
    container = Path(sim("get_app_container", device, APP, "data"))
    bundle = Path(sim("get_app_container", device, APP, "app"))
    assert device in str(container) and device in str(bundle)
    root = container / "Library/Application Support/HalfCam"
    store = root / "store.json"
    prefs = container / f"Library/Preferences/{APP}.plist"
    assert not store.exists()
    originals = {}
    folders = []
    now = int(time.time())
    rolls = []

    def add_roll(count, data, state):
        roll = dict(id=ident(), filmId="kodak_vision3_50d", iso=50, capacity=count, shotCount=count,
                    state=state, grain="medium", leak="off", dateStamp=False, rollSeed=123 + len(rolls),
                    loadedAt=now - 6000, rewindAt=now - 4000, developReadyAt=now - 2000,
                    leaderConsumed=True, armed=False, frames=[])
        folder = root / "rolls" / roll["id"]
        folder.mkdir(parents=True)
        for index in range(1, count + 1):
            file = folder / f"{index:03}.neg"
            file.write_bytes(data)
            originals[file] = digest(file)
            roll["frames"].append(dict(id=ident(), index=index, shotAt=now - 5000 + index,
                                       fileName=file.name, leakStrength=0, leakAngle=0, leakHue=0,
                                       developed=False))
        folders.append(folder)
        rolls.append(roll)

    def snapshot():
        return json.loads(store.read_text())

    def progress():
        return [sum(frame["developed"] for frame in roll["frames"]) for roll in snapshot()["rolls"]]

    def diagnostics():
        if not prefs.exists():
            return ""
        return "\n".join(plistlib.loads(prefs.read_bytes()).get("halfcam.develop.recent", []))

    def launch():
        return sim("launch", device, APP).split()[-1]

    def background():
        sim("launch", device, "com.apple.Preferences")
        time.sleep(1)

    with tempfile.TemporaryDirectory() as tmp:
        full = fixture(Path(tmp), (3024, 4032))
        small = fixture(Path(tmp), (384, 512))
    for _ in range(2):
        add_roll(12, full, "developing")
    if long_rolls:
        for count in [24, 36, 54, 72]:
            add_roll(count, small, "waiting")
    store.write_text(json.dumps(dict(rolls=rolls, flashOn=False, soundOn=False, hapticOn=False,
                                     hasSeenHint=True, autoExportPrints=False, hasCompletedOnboarding=True,
                                     hasSeenKeepHint=True, hasSeenDarkboxHint=True, skipPurchased=2)))
    lib = bundle / "engine/spektrafilm.metallib"
    hidden = lib.with_suffix(".hidden")
    lib.rename(hidden)
    pid = launch()
    until(lambda: "D306" in diagnostics() or "D301" in diagnostics(), "injected init failure")
    assert not any(progress())
    background()
    hidden.rename(lib)
    assert launch() == pid
    until(lambda: progress()[0] >= 2, "same-process init recovery")
    background()
    paused = progress()
    time.sleep(1)
    assert paused == progress() and 0 < paused[0] < 12
    assert launch() == pid
    until(lambda: progress()[1] >= 1, "automatic resume and second roll")
    sim("terminate", device, APP)
    existing = {f: digest(f) for f in root.rglob("*_pos.jpg")}
    print("Initialization recovered; paused at", paused, "terminated at", progress(), flush=True)
    first = folders[0]
    (first / "001_thm.jpg").unlink()
    (first / "002_thm.jpg").write_bytes(b"broken")
    damaged = first / "003_pos.jpg"
    damaged.write_bytes(damaged.read_bytes()[:-64])
    del existing[damaged]
    missing = first / "004.neg"
    missing.rename(first / "hidden")
    for index in (4, 5, 7):
        path = first / f"{index:03}_pos.jpg"
        path.unlink()
        del existing[path]
    blocked = first / "005_thm.jpg"
    blocked.unlink()
    blocked.mkdir()
    # A directory at the atomic rename destination makes only frame 7 fail.
    # Restore write access during the retry backoff, not after relaunch.
    write_fault = first / "007_pos.jpg"
    write_fault.mkdir()
    old = snapshot()
    orphan = old["rolls"][0]["frames"][5]
    orphan["developed"] = False
    del orphan["posFileName"]
    store.write_text(json.dumps(old))
    launch()
    until(lambda: "D403" in diagnostics(), "atomic write failure")
    write_fault.rmdir()
    counts = [len(r["frames"]) for r in rolls]
    try:
        until(lambda: progress() == [11] + counts[1:] and "D101" in diagnostics(), "isolated failure", 300)
    except AssertionError:
        print("Unfinished synthetic frames:", [
            [f["index"] for f in roll["frames"] if not f["developed"]] for roll in snapshot()["rolls"]
        ], diagnostics(), flush=True)
        raise
    records = snapshot()["rolls"][0]["frames"]
    assert not records[3]["developed"] and not records[3].get("posFileName")
    assert records[4]["developed"] and not records[4].get("thumbFileName")
    assert records[5]["developed"]
    sim("terminate", device, APP)
    blocked.rmdir()
    (first / "hidden").rename(missing)
    launch()
    until(lambda: progress() == counts and blocked.is_file(), "restored negative")
    assert all(digest(f) == before for f, before in {**originals, **existing}.items())
    for folder, count in zip(folders, counts):
        for i in range(1, count + 1):
            with Image.open(folder / f"{i:03}_pos.jpg") as im:
                assert im.size == ((3024, 4032) if count == 12 else (384, 512))
                assert im.getpixel((32, 32))[0] > im.getpixel((32, im.height - 32))[0] + 40
            with Image.open(folder / f"{i:03}_thm.jpg") as im:
                im.verify()
    final = snapshot()
    assert final["skipPurchased"] == 2
    assert [(r["id"], r["developReadyAt"]) for r in final["rolls"]] == [(r["id"], r["developReadyAt"]) for r in rolls]
    assert not list(root.rglob("*.pending"))
    assert all(r["id"] not in diagnostics() for r in rolls)
    print("Passed:", counts, "HEIC recovery, dimensions, orientation, thumbnails, checksums, wait dates and tickets")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--runtime", default="com.apple.CoreSimulator.SimRuntime.iOS-17-5")
    parser.add_argument("--long-rolls", action="store_true")
    args = parser.parse_args()
    device = sim("create", "HALF CAM Develop QA", "com.apple.CoreSimulator.SimDeviceType.iPhone-13", args.runtime)
    try:
        check(device, args.app.resolve(), args.long_rolls)
    finally:
        sim("delete", device)
