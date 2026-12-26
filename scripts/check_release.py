#!/usr/bin/env python3
"""Check release metadata and an optional local, unsigned Xcode archive.

These checks do not sign, upload, install or validate with App Store Connect.
Run with DEVELOPER_DIR set when xcode-select points to Command Line Tools.
"""

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import re
import struct
import subprocess

import check_copy


ROOT = Path(__file__).resolve().parents[1]
PRIVATE_SELECTORS = (
    b"supportedApertures", b"availableApertureValues",
    b"supportedApertureValues", b"setAperture:",
)


def versions(project):
    builds = re.findall(r"CURRENT_PROJECT_VERSION = ([^;]+);", project)
    marketing = re.findall(r"MARKETING_VERSION = ([^;]+);", project)
    errors = []
    if len(builds) != 4 or len(set(builds)) != 1:
        errors.append("App/extension Debug/Release build numbers must match")
    if len(marketing) != 4 or len(set(marketing)) != 1:
        errors.append("App/extension Debug/Release marketing versions must match")
    return (marketing[0] if marketing else None, builds[0] if builds else None), errors


def check_icon(data):
    if len(data) < 33 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        return ["App icon must be a valid PNG"]
    width, height, depth, color, _, _, _ = struct.unpack(">IIBBBBB", data[16:29])
    if (width, height, depth, color) != (1024, 1024, 8, 2):
        return ["Expected the reviewed 1024px, 8-bit RGB app icon without alpha"]
    offset = 8
    while offset + 12 <= len(data):
        length = struct.unpack(">I", data[offset:offset + 4])[0]
        if data[offset + 4:offset + 8] == b"tRNS":
            return ["App icon must not contain transparency"]
        offset += 12 + length
    return []


def check_privacy(manifest):
    """Guard opt-in analytics and local-only photo processing."""
    errors = []
    if manifest.get("NSPrivacyTracking") is not False or manifest.get("NSPrivacyTrackingDomains") != []:
        errors.append("Privacy manifest differs from the reviewed no-tracking behavior")
    expected = [
        dict(NSPrivacyCollectedDataType="NSPrivacyCollectedDataType" + category,
             NSPrivacyCollectedDataTypeLinked=True, NSPrivacyCollectedDataTypeTracking=False,
             NSPrivacyCollectedDataTypePurposes=["NSPrivacyCollectedDataTypePurposeAnalytics"])
        for category in ("DeviceID", "ProductInteraction", "PurchaseHistory")
    ]
    if manifest.get("NSPrivacyCollectedDataTypes") != expected:
        errors.append("Review opt-in analytics declarations. Photos must remain local.")
    reasons = {
        item["NSPrivacyAccessedAPIType"]: set(item["NSPrivacyAccessedAPITypeReasons"])
        for item in manifest["NSPrivacyAccessedAPITypes"]
    }
    for category, reason in (("UserDefaults", "CA92.1"), ("FileTimestamp", "C617.1"),
                             ("DiskSpace", "E174.1"), ("DiskSpace", "7D9E.1")):
        if reason not in reasons.get("NSPrivacyAccessedAPICategory" + category, set()):
            errors.append(f"Missing reviewed required-reason declaration: {category} / {reason}")
    return errors


def uuid_set(text):
    return set(re.findall(r"UUID: ([A-Fa-f0-9-]+) \(([^)]+)\)", text))


def tool(*arguments):
    result = subprocess.run(["xcrun", *arguments], text=True, capture_output=True, timeout=30)
    if result.returncode:
        raise ValueError(result.stderr.strip() or result.stdout.strip())
    return result.stdout


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def sample_jpeg_size(data):
    """Check our generated sample JPEG containers/headers, not arbitrary pixels."""
    if not data.startswith(b"\xff\xd8") or not data.endswith(b"\xff\xd9"):
        raise ValueError("sample JPEG is missing SOI/EOI")
    offset = 2
    dimensions = None
    while offset < len(data) - 2:
        if data[offset] != 0xff:
            raise ValueError("invalid sample JPEG marker")
        while offset < len(data) and data[offset] == 0xff:
            offset += 1
        if offset >= len(data):
            break
        marker = data[offset]
        offset += 1
        if marker in (0xda, 0xd9):  # SOS / EOI; do not scan entropy bytes as metadata.
            break
        if marker in (0x01, 0xd8, *range(0xd0, 0xd8)):
            continue
        if offset + 2 > len(data):
            raise ValueError("truncated sample JPEG segment")
        length = int.from_bytes(data[offset:offset + 2], "big")
        if length < 2 or offset + length > len(data):
            raise ValueError("invalid sample JPEG segment length")
        payload = data[offset + 2:offset + length]
        if marker == 0xe1:
            raise ValueError("sample JPEG must not include EXIF/XMP (APP1)")
        if 0xc0 <= marker <= 0xcf and marker not in (0xc4, 0xc8, 0xcc):
            if len(payload) < 6 or payload[0] != 8:
                raise ValueError("sample JPEG must have an 8-bit image header")
            height, width = struct.unpack(">HH", payload[1:5])
            dimensions = width, height
        offset += length
    if dimensions is None or min(dimensions) <= 0:
        raise ValueError("sample JPEG has no valid dimensions")
    return dimensions


def check_samples(root):
    """Fail closed for missing/private ignored assets; never repack or delete."""
    errors, listed = [], set()
    facts = {"rolls": 0, "files": 0, "bytes": 0}
    try:
        manifest_path = root / "manifest.json"
        manifest = check_copy.load_json(manifest_path)
        if not isinstance(manifest, dict):
            raise ValueError("sample manifest root must be an object")
        edge, rolls = manifest.get("edge"), manifest.get("rolls")
        if type(edge) is not int or not 1 <= edge <= 2048 or not isinstance(rolls, dict) or not rolls:
            raise ValueError("sample manifest requires a bounded edge and nonempty rolls")
        facts["manifestSHA256"] = digest(manifest_path)
        facts["rolls"] = len(rolls)
        for film, roll in rolls.items():
            if not isinstance(film, str) or re.fullmatch(r"[a-z0-9_]+", film) is None or not isinstance(roll, dict):
                raise ValueError("invalid sample film entry")
            names = roll.get("files")
            if not isinstance(names, list) or not names or any(
                not isinstance(name, str) or re.fullmatch(r"[0-9]{2,}\.jpg", name) is None for name in names
            ) or len(set(names)) != len(names) or type(roll.get("count")) is not int or roll["count"] != len(names):
                raise ValueError(f"{film}: invalid file list/count")
            credits = roll.get("contributors", {})
            if not isinstance(credits, dict) or any(
                name not in names or not isinstance(value, str) or not value.strip() or len(value) > 256
                for name, value in credits.items()
            ):
                raise ValueError(f"{film}: invalid contributor mapping")
            for name in names:
                relative = f"{film}/{name}"
                listed.add(relative)
                path = root / film / name
                try:
                    if path.is_symlink() or path.parent.is_symlink() or not 4 <= path.stat().st_size <= 8 * 1024 * 1024:
                        raise ValueError("missing, linked or oversized sample")
                    data = path.read_bytes()
                    if max(sample_jpeg_size(data)) > edge:
                        raise ValueError("sample exceeds manifest edge")
                    facts["files"] += 1
                    facts["bytes"] += len(data)
                except (OSError, ValueError) as error:
                    errors.append(f"{relative}: {error}")
        actual = {
            p.relative_to(root).as_posix() for p in root.rglob("*")
            if p.is_file() and p.suffix.lower() in {".jpg", ".jpeg", ".png", ".heic"}
        }
        for relative in sorted(actual - listed):
            errors.append(f"unlisted sample bundled: {relative}")
    except (OSError, ValueError, TypeError) as error:
        errors.append(str(error))
    return facts, errors


def check_mark_ii(textures, prints):
    """Make sure every selectable film and paper has its on-device art."""
    source = (ROOT / "HalfCam/Film/FilmCatalog.swift").read_text()
    papers = {name: re.findall(r'"([a-z0-9_]+)"', values)
              for name, values in re.findall(r"static let (\w+)\s*=\s*\[([^]]*)\]", source)}
    films = re.findall(r'stock\(look\.\w+,\s*id:\s*"(\w+)".*?\bpapers:\s*(?:PaperCatalog\.(\w+)|\[\])',
                       source, flags=re.DOTALL)
    cassettes = {f"{name}.webp" for name, _ in films}
    proofs = {f"{name}--{paper}.webp" for name, group in films
              for paper in (papers[group] if group else ["scan"])}
    errors = []
    if not films or len(films) != len(cassettes) or len(films) != source.count("stock(look."):
        errors.append("Missing or duplicate film identifiers")
    for folder, expected in [(textures / "cassettes", cassettes), (prints, proofs)]:
        present = {f.name for f in folder.glob("*.webp") if f.is_file() and f.stat().st_size}
        for name in sorted(expected - present):
            errors.append(f"Missing or empty image: {name}")
        for name in sorted(present - expected):
            errors.append(f"Unreferenced image: {name}")
    for name in ("brush.png", "grain.png"):
        if not (textures / name).is_file() or not (textures / name).stat().st_size:
            errors.append(f"Missing or empty texture: {name}")
    return {"cassettes": len(cassettes), "proofs": len(proofs)}, errors


def check_archive(archive, version, build):
    errors = []
    facts = {}
    app = archive / "Products/Applications/HalfCam.app"
    bundles = (app, app / "PlugIns/DevelopLive.appex")
    facts["bundles"] = []
    for bundle in bundles:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (version, build):
            errors.append(f"{bundle.name}: version differs from source")
        if info.get("MinimumOSVersion") != "17.0" or info.get("UIDeviceFamily") != [1, 2]:
            errors.append(f"{bundle.name}: unexpected supported OS/device family")
        binary = bundle / info["CFBundleExecutable"]
        architectures = tool("lipo", "-archs", str(binary)).strip()
        if architectures != "arm64":
            errors.append(f"{bundle.name}: unexpected release architectures: {architectures}")
        symbols = binary.read_bytes()
        for selector in PRIVATE_SELECTORS:
            if selector in symbols:
                errors.append(f"{bundle.name}: experimental selector present: {selector.decode()}")
        dsym = archive / "dSYMs" / (bundle.name + ".dSYM") / "Contents/Resources/DWARF" / info["CFBundleExecutable"]
        binary_uuids = uuid_set(tool("dwarfdump", "--uuid", str(binary)))
        if not binary_uuids or binary_uuids != uuid_set(tool("dwarfdump", "--uuid", str(dsym))):
            errors.append(f"{bundle.name}: dSYM UUID mismatch")
        catalog_path = "HalfCam/Localizable.xcstrings" if bundle == app else "DevelopLive/Localizable.xcstrings"
        catalog = check_copy.load_json(ROOT / catalog_path)
        for locale in check_copy.LANGUAGES:
            compiled = plistlib.loads((bundle / (locale + ".lproj") / "Localizable.strings").read_bytes())
            for key, entry in catalog["strings"].items():
                if check_copy.is_copy(key, entry):
                    expected = entry["localizations"][locale]["stringUnit"]["value"]
                    if compiled.get(key) != expected:
                        errors.append(f"{bundle.name} / {locale}: compiled copy differs: {key}")
        facts["bundles"].append({
            "name": bundle.name, "identifier": info["CFBundleIdentifier"],
            "version": version, "build": build, "architectures": architectures,
            "dSYM_UUIDs": sorted(value for value, _ in binary_uuids),
            "signaturePresent": (bundle / "_CodeSignature").is_dir(),
        })
    permissions = check_copy.load_json(ROOT / "HalfCam/InfoPlist.xcstrings")
    for locale in check_copy.LANGUAGES:
        compiled = plistlib.loads((app / (locale + ".lproj") / "InfoPlist.strings").read_bytes())
        for key, entry in permissions["strings"].items():
            if check_copy.is_copy(key, entry) and compiled.get(key) != entry["localizations"][locale]["stringUnit"]["value"]:
                errors.append(f"{locale}: compiled permission differs: {key}")
    resources = [(ROOT / "LICENSE", app / "LICENSE.txt"),
                 (ROOT / "LICENSE-SPEKTRAFILM.txt", app / "LICENSE-SPEKTRAFILM.txt"),
                 (ROOT / "HalfCam/PrivacyInfo.xcprivacy", app / "PrivacyInfo.xcprivacy")]
    engine = ROOT / "HalfCam/Resources/engine"
    resources.extend((p, app / "engine" / p.relative_to(engine))
                      for p in engine.rglob("*") if p.is_file() and not p.name.startswith("."))
    samples = ROOT / "HalfCam/Resources/samples"
    resources.extend((p, app / "samples" / p.relative_to(samples))
                      for p in samples.rglob("*") if p.is_file() and not p.name.startswith("."))
    facts["samples"], problems = check_samples(app / "samples")
    errors.extend("packaged samples: " + problem for problem in problems)
    for folder in (ROOT / "HalfCam/Resources/MarkII", ROOT / "docs/film-guide/prints"):
        resources.extend((p, app / folder.name / p.relative_to(folder))
                         for p in folder.rglob("*") if p.is_file() and not p.name.startswith("."))
    facts["packagedMarkII"], problems = check_mark_ii(app / "MarkII", app / "prints")
    errors.extend("packaged Mark II: " + problem for problem in problems)
    for original, packaged in resources:
        if not packaged.is_file() or not packaged.stat().st_size or digest(original) != digest(packaged):
            errors.append(f"Missing, empty or stale packaged resource: {packaged.relative_to(app)}")
    if list(app.rglob("*.storekit")):
        errors.append("Local StoreKit testing configuration included in release app")
    app_info = plistlib.loads((app / "Info.plist").read_bytes())
    fonts = app_info.get("UIAppFonts", [])
    source_fonts = plistlib.loads((ROOT / "HalfCam/AppInfo.plist").read_bytes()).get("UIAppFonts", [])
    if not fonts or set(fonts) != set(source_fonts):
        errors.append("Compiled UIAppFonts differs from the project")
    for font in fonts:
        if not (app / font).is_file():
            errors.append(f"Registered app font not found: {font}")
    facts["registeredFonts"] = fonts
    orientations = set(app_info.get("UISupportedInterfaceOrientations~ipad", []))
    required = {"UIInterfaceOrientation" + orientation for orientation in
                ("Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight")}
    if app_info.get("UIRequiresFullScreen") or not required.issubset(orientations):
        errors.append("Missing iPad windowing or rotation support")
    if app_info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName") != "AppIcon":
        errors.append("App icon missing from compiled Info.plist")
    facts["comparedResources"] = len(resources)
    facts["exportComplianceAnswer"] = app_info.get("ITSAppUsesNonExemptEncryption")
    facts["sdk"] = app_info.get("DTSDKName")
    facts["distributionValidated"] = False
    return facts, errors


def check_public_privacy(page):
    # Compare what the app links to against the reviewed bilingual policy.
    expected = (ROOT / "docs/privacy.html").read_text()
    if any(term not in page for term in ("第三方服务器", "third-party servers",
                                         "https://amplitude.com/privacy")):
        return ["Live privacy policy is missing the bilingual analytics disclosure or provider link"]
    if page.strip() != expected.strip():
        return ["Live privacy policy differs from docs/privacy.html"]
    return []


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--public-privacy", action="store_true",
                        help="Also verify the published policy linked by the app")
    args = parser.parse_args()
    report = {"checkedAt": datetime.now(timezone.utc).isoformat(), "errors": []}
    errors = report["errors"]
    try:
        (version, build), problems = versions((ROOT / "HalfCam.xcodeproj/project.pbxproj").read_text())
        errors.extend(problems)
        report.update(version=version, build=build)
        manifest = plistlib.loads((ROOT / "HalfCam/PrivacyInfo.xcprivacy").read_bytes())
        errors.extend(check_privacy(manifest))
        errors.extend(check_icon((ROOT / "HalfCam/Assets.xcassets/AppIcon.appiconset/AppIcon.png").read_bytes()))
        report["sourceSamples"], problems = check_samples(ROOT / "HalfCam/Resources/samples")
        errors.extend("source samples: " + problem for problem in problems)
        report["sourceMarkII"], problems = check_mark_ii(
            ROOT / "HalfCam/Resources/MarkII", ROOT / "docs/film-guide/prints")
        errors.extend("source Mark II: " + problem for problem in problems)
        if args.archive:
            report["archive"] = str(args.archive.resolve())
            facts, problems = check_archive(args.archive, version, build)
            report.update(facts)
            errors.extend(problems)
        report["publicPrivacyVerified"] = None
        if args.public_privacy:
            import urllib.request
            report["publicPrivacyVerified"] = False
            legal = (ROOT / "HalfCam/Legal.swift").read_text()
            match = re.search(r'static let privacy = URL\(string: "(https://[^"]+)"', legal)
            if not match:
                raise ValueError("Missing HTTPS privacy URL")
            with urllib.request.urlopen(match.group(1), timeout=15) as response:
                problems = check_public_privacy(response.read().decode("utf-8"))
            report["publicPrivacyVerified"] = not problems
            errors.extend(problems)
    except (OSError, KeyError, ValueError, plistlib.InvalidFileException, subprocess.TimeoutExpired) as error:
        errors.append(str(error))
    report["passed"] = not errors
    if args.report:
        args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
