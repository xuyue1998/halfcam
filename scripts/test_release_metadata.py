"""Local release checks; these are not device or App Store validation tests."""

import plistlib
import struct
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check_release


class ReleaseMetadataChecks(unittest.TestCase):
    def test_public_privacy_rejects_missing_or_stale_disclosures(self):
        policy = (check_release.ROOT / "docs/privacy.html").read_text()
        self.assertFalse(check_release.check_public_privacy(policy))
        for term in ("第三方服务器", "third-party servers", "https://amplitude.com/privacy"):
            self.assertIn("bilingual analytics", check_release.check_public_privacy(policy.replace(term, ""))[0])
        self.assertTrue(check_release.check_public_privacy(policy + "stale"))

    def test_source_metadata_and_privacy_pass(self):
        root = check_release.ROOT
        (_, build), errors = check_release.versions((root / "HalfCam.xcodeproj/project.pbxproj").read_text())
        self.assertEqual(errors, [])
        self.assertTrue(build.isdigit())
        manifest = plistlib.loads((root / "HalfCam/PrivacyInfo.xcprivacy").read_bytes())
        self.assertEqual(check_release.check_privacy(manifest), [])
        self.assertEqual(check_release.check_icon((root / "HalfCam/Assets.xcassets/AppIcon.appiconset/AppIcon.png").read_bytes()), [])

    def test_mismatched_extension_build_is_rejected(self):
        project = (check_release.ROOT / "HalfCam.xcodeproj/project.pbxproj").read_text()
        tag = "PRODUCT_BUNDLE_IDENTIFIER = com.xuyue.HalfCam.live;"
        start = project.rindex("CURRENT_PROJECT_VERSION = ", 0, project.index(tag))
        broken = project[:start] + "CURRENT_PROJECT_VERSION = 0" + project[project.index(";", start):]
        errors = check_release.versions(broken)[1]
        self.assertEqual(len(errors), 1)
        self.assertIn("build numbers", errors[0])

    def test_kumi_configurations_require_debug_release_and_matching_versions(self):
        project = (check_release.ROOT / "HalfCam.xcodeproj/project.pbxproj").read_text()
        tag = "PRODUCT_BUNDLE_IDENTIFIER = com.xuyue.HalfCam.KumiLab;"
        first = project.index(tag)
        self.assertEqual(project.count(tag), 2)
        for key in ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION"):
            start = project.index(key + " = ", first)
            broken = project[:start] + key + " = 0" + project[project.index(";", start):]
            self.assertTrue(check_release.versions(broken)[1])
        duplicate = project[:first] + project[first:].replace("name = Debug;", "name = Release;", 1)
        self.assertIn("KumiLab", check_release.versions(duplicate)[1][0])

    def test_kumi_symbols_require_the_embedded_binary_uuid(self):
        bundle = Path("HalfCam.app/Frameworks/KumiLab.framework")
        line = "UUID: 0011-2233 (arm64)"
        with patch.object(check_release, "tool", side_effect=[line, line]) as tool:
            self.assertFalse(check_release.check_symbols(Path("archive"), bundle, bundle / "KumiLab")[1])
            self.assertEqual(tool.call_args.args[-1], "archive/dSYMs/KumiLab.framework.dSYM/Contents/Resources/DWARF/KumiLab")
        with patch.object(check_release, "tool", side_effect=[line, line.replace("0011", "ABCD")]):
            self.assertIn("KumiLab.framework: dSYM UUID mismatch",
                          check_release.check_symbols(Path("archive"), bundle, bundle / "KumiLab")[1])

    def test_kumi_sources_require_materials_and_independent_device_metal(self):
        engine = check_release.ROOT / "HalfCam/Resources/engine"
        metal = check_release.ROOT / check_release.KUMI_METAL
        facts, errors = check_release.check_kumi(engine, metal)
        self.assertEqual(errors, [])
        self.assertEqual(facts["materials"], 5)
        self.assertEqual(facts["metalSHA256"], check_release.digest(metal))
        self.assertTrue(check_release.check_kumi(engine, engine / "spektrafilm.metallib")[1])
        with tempfile.TemporaryDirectory() as tmp:
            empty = Path(tmp)
            _, errors = check_release.check_kumi(empty, empty / "spektrafilm.metallib")
            for suffix in (".hcm", ".hcp", ".hcr", ".hclut", ".hcfilm", "Metal library"):
                self.assertTrue(any(e.endswith(suffix) for e in errors), suffix)

    def test_kumi_sample_roll_is_not_packaged(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / check_release.KUMI).mkdir()
            (root / check_release.KUMI / "01.jpg").write_bytes(self.sample())
            manifest = dict(edge=960, rolls={check_release.KUMI: dict(files=["01.jpg"], count=1)})
            (root / "manifest.json").write_text(json.dumps(manifest))
            self.assertEqual(check_release.check_samples(root)[1], ["Kumi 400 must not ship a sample roll"])

    def test_mark_ii_artwork_covers_the_native_film_catalog(self):
        root = check_release.ROOT
        textures = root / "HalfCam/Resources/MarkII"
        prints = root / "docs/film-guide/prints"
        facts, errors = check_release.check_mark_ii(textures, prints)
        self.assertEqual(errors, [])
        self.assertEqual(facts, {"cassettes": 26, "proofs": 71})
        with tempfile.TemporaryDirectory() as folder:
            missing = Path(folder)
            (missing / "unused.webp").write_bytes(b"unexpected")
            _, errors = check_release.check_mark_ii(missing, missing)
            for resource in ["brush.png", "grain.png", "kodak_portra_400.webp",
                             "hc3_kumi400.webp", "hc3_kumi400--kodak_portra_endura.webp",
                             "kodak_portra_400--kodak_portra_endura.webp", "fujifilm_velvia_100--scan.webp",
                             "unused.webp"]:
                self.assertTrue(any(error.endswith(resource) for error in errors), resource)

    def test_missing_build_configuration_is_rejected(self):
        errors = check_release.versions("")[1]
        self.assertEqual(len(errors), 5)
        for identifier in check_release.BUNDLES.values():
            self.assertTrue(any(identifier in error for error in errors))

    def test_alpha_and_transparency_are_rejected(self):
        header = b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR"
        opaque = header + struct.pack(">IIBBBBB", 1024, 1024, 8, 2, 0, 0, 0) + b"\0" * 4
        alpha = header + struct.pack(">IIBBBBB", 1024, 1024, 8, 6, 0, 0, 0) + b"\0" * 4
        self.assertEqual(check_release.check_icon(opaque), [])
        self.assertTrue(check_release.check_icon(alpha))
        self.assertTrue(check_release.check_icon(opaque + struct.pack(">I", 0) + b"tRNS" + b"\0" * 4))
        self.assertTrue(check_release.check_icon(b"not a PNG"))

    def test_on_device_content_is_not_misdeclared_as_collected(self):
        manifest = plistlib.loads((check_release.ROOT / "HalfCam/PrivacyInfo.xcprivacy").read_bytes())
        manifest["NSPrivacyCollectedDataTypes"] = [{"NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypeOtherUserContent"}]
        self.assertTrue(check_release.check_privacy(manifest))

    def test_dsym_uuid_comparison_includes_architecture(self):
        first = "UUID: 68B0A3A5-97FC-3777-8B0F-8DA1E7011F45 (arm64) /path/app"
        self.assertEqual(check_release.uuid_set(first), check_release.uuid_set(first.replace("/path/app", "/path/symbols")))
        self.assertNotEqual(check_release.uuid_set(first), check_release.uuid_set(first.replace("(arm64)", "(x86_64)")))

    def sample(self, width=720, height=960, app1=False):
        payload = b"\x08" + struct.pack(">HH", height, width) + b"\x03\x01\x11\x00\x02\x11\x00\x03\x11\x00"
        segment = b"\xff\xc0" + struct.pack(">H", len(payload) + 2) + payload
        private = b"\xff\xe1\x00\x08Exif\0\0" if app1 else b""
        return b"\xff\xd8" + private + segment + b"\xff\xda\x00\x02\xff\xd9"

    def test_missing_ignored_sample_or_mismatched_manifest_blocks_release(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = {"edge": 960, "rolls": {"film": {"count": 1, "files": ["01.jpg"],
                                                       "contributors": {"01.jpg": "user"}}}}
            (root / "manifest.json").write_text(json.dumps(manifest))
            (root / "film").mkdir()
            self.assertTrue(check_release.check_samples(root)[1])
            photo = root / "film/01.jpg"
            photo.write_bytes(self.sample())
            facts, errors = check_release.check_samples(root)
            self.assertEqual(errors, [])
            self.assertEqual((facts["rolls"], facts["files"]), (1, 1))
            manifest["rolls"]["film"]["count"] = 2
            (root / "manifest.json").write_text(json.dumps(manifest))
            self.assertTrue(check_release.check_samples(root)[1])

    def test_bad_geometry_truncated_private_or_unlisted_sample_blocks_release(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "manifest.json").write_text(json.dumps({
                "edge": 960, "rolls": {"film": {"count": 1, "files": ["01.jpg"]}}
            }))
            (root / "film").mkdir()
            photo = root / "film/01.jpg"
            for data in (b"corrupt", self.sample()[:-2], self.sample(width=961), self.sample(app1=True)):
                photo.write_bytes(data)
                self.assertTrue(check_release.check_samples(root)[1])
            photo.write_bytes(self.sample())
            (root / "film/extra.jpg").write_bytes(self.sample())
            self.assertTrue(any("unlisted" in error for error in check_release.check_samples(root)[1]))

    def test_sample_paths_and_attribution_are_validated(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for film, files, credits in [
                ("../outside", ["01.jpg"], {}),
                ("film", ["../../outside.jpg"], {}),
                ("film", ["01.jpg", "01.jpg"], {}),
                ("film", ["01.jpg"], {"02.jpg": "user"}),
                ("film", ["01.jpg"], {"01.jpg": ""}),
            ]:
                (root / "manifest.json").write_text(json.dumps({
                    "edge": 960, "rolls": {film: {"count": len(files), "files": files, "contributors": credits}}
                }))
                self.assertTrue(check_release.check_samples(root)[1])


if __name__ == "__main__":
    unittest.main()
