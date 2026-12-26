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
    timeout = 300 if args[0] == "bootstatus" else 120
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=timeout).strip()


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
        roll["frames"][0]["position"] = dict(latitude=-35.25, longitude=117.75)
        folders.append(folder)
        rolls.append(roll)

    def snapshot():
        return json.loads(store.read_text())

    def progress():
        return [sum(frame["developed"] for frame in roll["frames"]) for roll in snapshot()["rolls"]]

    def diagnostics():
        try:
            data = plistlib.loads(prefs.read_bytes())
        except (FileNotFoundError, plistlib.InvalidFileException, EOFError):
            # The first preferences write may still be in progress. Let until() retry.
            return ""
        return "\n".join(data.get("halfcam.develop.recent", []))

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
    # MX frame 4: landscape second exposure, center-cropped into a portrait gate.
    # Hide only its second negative during recovery to catch silent single renders.
    mx = folders[0] / "004_mx.neg"
    overlay = Image.new("RGB", (1024, 768), "black")
    ImageDraw.Draw(overlay).rectangle((512, 0, 1023, 767), fill="white")
    overlay.save(mx, format="JPEG", quality=99)
    originals[mx] = digest(mx)
    rolls[0]["frames"][3]["secondExposure"] = dict(id=ident(), fileName=mx.name, shotAt=now - 4800)
    if long_rolls:
        for count in [24, 36, 54, 72, 73, 74]:
            add_roll(count, small, "waiting")
            if count > 72:
                rolls[-1].update(capacity=72, tailFrames=count - 72, albumName="尾卷", labelInk=["AAH//w=="])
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
    missing = mx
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
    # UserDefaults can flush the diagnostic plist after every retry has run.
    # DevelopFiles.commit replaces and unlinks this staging file on a failed
    # rename. Start with an existing file so the test cannot miss the event.
    staged = first / ".007_pos.jpg.pending"
    staged.write_bytes(b"interrupted")
    old = snapshot()
    orphan = old["rolls"][0]["frames"][5]
    orphan["developed"] = False
    del orphan["posFileName"]
    store.write_text(json.dumps(old))
    launch()
    until(lambda: not staged.exists(), "failed rename cleaned up its staging file")
    write_fault.rmdir()
    until(lambda: "D403" in diagnostics(), "atomic write failure")
    until(lambda: write_fault.is_file() and snapshot()["rolls"][0]["frames"][6]["developed"],
          "same-process automatic write retry")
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
                gps = im.getexif().get_ifd(0x8825)
                if i == 1:
                    assert gps[1] == "S" and gps[3] == "E"
                    assert tuple(gps[2]) == (35, 15, 0) and tuple(gps[4]) == (117, 45, 0)
                else:
                    assert not gps
                if folder == first and i == 4:
                    assert im.getpixel((2500, 3100))[0] > im.getpixel((500, 3100))[0] + 40
                assert im.getpixel((32, 32))[0] > im.getpixel((32, im.height - 32))[0] + 40
            with Image.open(folder / f"{i:03}_thm.jpg") as im:
                im.verify()
    final = snapshot()
    assert final["skipPurchased"] == 2
    if long_rolls:
        for roll, tail in zip(final["rolls"][-2:], (1, 2)):
            assert roll["capacity"] == 72 and roll["tailFrames"] == tail
            assert roll["albumName"] == "尾卷" and roll["labelInk"] == ["AAH//w=="]
    assert [(r["id"], r["developReadyAt"]) for r in final["rolls"]] == [(r["id"], r["developReadyAt"]) for r in rolls]
    assert not list(root.rglob("*.pending"))
    assert all(r["id"] not in diagnostics() for r in rolls)
    print("Passed:", counts, "HEIC recovery, GPS, dimensions, orientation, thumbnails, checksums, wait dates and tickets")


def check_mx(device, app, output, duo=False):
    import shutil
    from check_mark_ii_simulator import library

    sim("bootstatus", device, "-b")
    sim("install", device, app)
    container = Path(sim("get_app_container", device, APP, "data"))
    root = container / "Library/Application Support/HalfCam"
    assert device in container.parts and not (root / "store.json").exists()
    roll_id, _ = library(root)
    store = root / "store.json"
    data = json.loads(store.read_text())
    data["rolls"][0]["capacity"] = 2
    store.write_text(json.dumps(data))
    sim("privacy", device, "grant", "camera", APP)
    docs = container / "Documents"
    output.mkdir(parents=True, exist_ok=True)
    sim("launch", device, APP)
    until((docs / "pending.png").exists, "MX first exposure")
    sim("terminate", device, APP)
    roll = json.loads(store.read_text())["rolls"][0]
    assert roll["shotCount"] == 0 and roll["armed"] and not roll["frames"]
    first = roll["pendingExposure"]
    folder = root / "rolls" / roll_id
    before = digest(folder / first["fileName"])
    sim("launch", device, APP, *(["--mx-duo"] if duo else []))
    until((docs / "finished.png").exists, "MX resume, second exposure and keep single")
    roll = json.loads(store.read_text())["rolls"][0]
    assert roll["shotCount"] == 2 and roll["state"] == "needsRewind" and not roll["armed"]
    pair, single = roll["frames"]
    assert pair["id"] == first["id"] and not roll.get("pendingExposure") and not single.get("secondExposure")
    names = {pair["fileName"], pair["secondExposure"]["fileName"], single["fileName"]}
    assert len(names) == 3 and all((folder / name).stat().st_size > 0 for name in names)
    assert digest(folder / pair["fileName"]) == before
    if duo:
        for name in ("desk-size", "spread-size", "desk-size-auto", "spread-size-auto", "returned"):
            shutil.copyfile(docs / (name + ".png"), output / (name + ".png"))
        with Image.open(output / "returned.png") as image:
            print("Duo native window in pixels:", image.size)
    for name in ("automatic", "pending", "manual", "mx-failure", "confirm", "finished"):
        shutil.copyfile(docs / (name + ".png"), output / (name + ".png"))
    print("Passed MX two shutters, relaunch, three negatives, single fallback and final rewind")


def check_stereo(device, app, archive, preview):
    from check_mark_ii_simulator import library
    import shutil
    sim("bootstatus", device, "-b")
    sim("install", device, app)
    container = Path(sim("get_app_container", device, APP, "data"))
    root = container / "Library/Application Support/HalfCam"
    assert device in container.parts and not root.exists()
    _, ready = library(root)
    docs = container / "Documents"
    docs.mkdir(exist_ok=True)
    shutil.copyfile(archive, docs / "model.zip")
    sample = Path(__file__).resolve().parents[1] / "docs/mark-ii/stocks/cine2.jpg"
    for index in range(1, 4):
        shutil.copyfile(sample, root / "rolls" / ready / f"{index:03}_pos.jpg")
    sim("privacy", device, "grant", "photos-add", APP)
    sim("launch", device, APP, "-halfcam.language", "zh-Hans", "-AppleLanguages", "(zh-Hans)")
    result = docs / "result.txt"
    until(result.is_file, "stereo smoke test", 120)
    print(result.read_text())
    if preview and (docs / "preview.jpg").exists():
        shutil.copyfile(docs / "preview.jpg", preview)
        for example in docs.glob("stereo-*.jpg"):
            shutil.copyfile(example, preview.with_name(preview.stem + "-" + example.stem + ".jpg"))
    assert result.read_text().endswith("passed")
    sim("terminate", device, APP)
    sim("launch", device, APP, "--verify-stereo")
    verify = docs / "verify.txt"
    until(verify.is_file, "read back the stereo ledger after relaunch")
    print(verify.read_text())
    assert verify.read_text().endswith("passed")
    saved = json.loads((root / "store.json").read_text())
    assert saved["stereoUsed"] == 0 and len(saved["stereoPrinted"]) == 3
    album = next(r for r in saved["rolls"] if r["id"] == ready)
    assert not any(f.get("exported") or f.get("exportedPairAssetIds") for f in album["frames"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--runtime", help="Full runtime ID. Defaults to Duo iOS 27.2 or standard iOS 17.5.")
    parser.add_argument("--long-rolls", action="store_true")
    parser.add_argument("--stereo-archive", type=Path, help="Apple model ZIP, requires the dedicated Debug fixture")
    parser.add_argument("--preview", type=Path)
    parser.add_argument("--mx-preview", type=Path, help="Output folder, requires check_mx_build.sh fixture")
    parser.add_argument("--mx-device", choices=["iPhone-Duo", "iPhone-13", "iPhone-SE-3rd-generation", "iPad-Pro-11-inch-M4-8GB"],
                        default="iPhone-13")
    args = parser.parse_args()
    model = args.mx_device if args.mx_preview else "iPhone-13"
    runtime = args.runtime or ("com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4"
                               if model == "iPhone-Duo" else "com.apple.CoreSimulator.SimRuntime.iOS-17-5")
    device = sim("create", "HALF CAM Develop QA", "com.apple.CoreSimulator.SimDeviceType." + model, runtime)
    try:
        if args.mx_preview:
            check_mx(device, args.app.resolve(), args.mx_preview, model == "iPhone-Duo")
        elif args.stereo_archive:
            check_stereo(device, args.app.resolve(), args.stereo_archive, args.preview)
        else:
            check(device, args.app.resolve(), args.long_rolls)
    finally:
        sim("delete", device)
