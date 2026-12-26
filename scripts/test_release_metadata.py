"""Local release checks; these are not device or App Store validation tests."""

import plistlib
import struct
import json
from pathlib import Path
import tempfile
import unittest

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
        project = "CURRENT_PROJECT_VERSION = 13;\n" * 3 + "CURRENT_PROJECT_VERSION = 12;\n"
        project += "MARKETING_VERSION = 1.0;\n" * 4
        self.assertEqual(len(check_release.versions(project)[1]), 1)

    def test_mark_ii_artwork_covers_the_native_film_catalog(self):
        root = check_release.ROOT
        textures = root / "HalfCam/Resources/MarkII"
        prints = root / "docs/film-guide/prints"
        facts, errors = check_release.check_mark_ii(textures, prints)
        self.assertEqual(errors, [])
        self.assertEqual(facts, {"cassettes": 25, "proofs": 66})
        with tempfile.TemporaryDirectory() as folder:
            missing = Path(folder)
            (missing / "unused.webp").write_bytes(b"unexpected")
            _, errors = check_release.check_mark_ii(missing, missing)
            for resource in ["brush.png", "grain.png", "kodak_portra_400.webp",
                             "kodak_portra_400--kodak_portra_endura.webp", "fujifilm_velvia_100--scan.webp",
                             "unused.webp"]:
                self.assertTrue(any(error.endswith(resource) for error in errors), resource)

    def test_missing_build_configuration_is_rejected(self):
        self.assertEqual(len(check_release.versions("")[1]), 2)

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
