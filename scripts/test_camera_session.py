"""Source-level guards for the Build 12 capture-session ownership regression.

These checks do not replace camera lifecycle testing on a physical iPhone.
"""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
CAMERA = ROOT / "HalfCam" / "Camera" / "CameraSession.swift"
VIEWFINDER = ROOT / "HalfCam" / "Camera" / "ViewfinderView.swift"


def method(source, name):
    """Return a Swift function, including its nested closure bodies."""
    match = re.search(r"\bfunc " + re.escape(name) + r"\(", source)
    if not match:
        raise AssertionError(f"Missing method: {name}")
    start = source.index("{", match.end())
    depth = 1
    for end in range(start + 1, len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start + 1:end]
    raise AssertionError(f"Unclosed method: {name}")


class CameraSessionOwnershipChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.camera = CAMERA.read_text()
        cls.viewfinder = VIEWFINDER.read_text()

    def test_capture_session_is_not_exposed_to_ui(self):
        self.assertIn("private let session = AVCaptureSession()", self.camera)
        self.assertNotIn("AVCaptureSession", self.viewfinder)
        self.assertNotRegex(self.viewfinder, r"\.preview\.session\b")
        self.assertNotRegex(self.viewfinder, r"\.preview\.connection\b")

    def test_finder_and_double_exposure_reference_keep_scene_color(self):
        for source in ("PreviewLayerView(session:", "SampleFinder(zoom: 1)",
                       "SampleFinder(zoom: session.currentZoom)", "Image(uiImage: mxReference)"):
            self.assertIn(source, self.viewfinder)
        self.assertNotRegex(self.viewfinder, r"\bmonochrome\b|\.(?:saturation|grayscale)\b")
        self.assertNotIn("monochrome:", VIEWFINDER.with_name("CameraView.swift").read_text())

    def test_monochrome_filter_selection_still_reaches_development(self):
        loader = VIEWFINDER.with_name("LoadRollView.swift").read_text()
        self.assertIn("cameraFilter = CameraFilter.allCases[$0].rawValue", loader)
        engine = (ROOT / "HalfCam/Film/SpektraEngine.swift").read_text()
        params = method(engine, "paramsJSON")
        self.assertIn("if recipe.process == .bw {", params)
        self.assertIn('obj["camera_filter"] = roll.cameraFilter', params)

    def test_preview_attachment_and_detachment_are_queued(self):
        for name, assignment in (
            ("attachPreviewLayer", "layer.session = self.session"),
            ("detachPreviewLayer", "layer.session = nil"),
        ):
            with self.subTest(method=name):
                body = method(self.camera, name)
                queued = body.index("queue.async {")
                mutation = body.index(assignment)
                self.assertLess(queued, mutation)
                self.assertGreater(body.rfind("}"), mutation)

    def test_internal_session_operations_assert_queue_ownership(self):
        for name in ("requestAndRun", "configureIfNeeded", "switchTo", "orientPreviewLayers"):
            with self.subTest(method=name):
                self.assertIn(
                    "dispatchPrecondition(condition: .onQueue(queue))",
                    method(self.camera, name),
                )

    def test_capture_is_serialized_with_configuration(self):
        body = method(self.camera, "capture")
        submit = method(body, "submit")
        self.assertRegex(body, r"queue\.async \{\s*if self\.controlsFailed .*?\n\s*submit\(\)")
        self.assertIn("dispatchPrecondition(condition: .onQueue(queue))", method(self.camera, "submitIfReady"))
        self.assertIn("self.queue.asyncAfter", submit)
        capture = submit.index("self.photoOutput.capturePhoto(")
        for condition in ("self.session.isRunning", "self.exposurePending", "self.lensLockInFlight",
                          "self.photoOutput.captureReadiness", "DispatchTime.now() <= submitBy"):
            self.assertLess(submit.index(condition), capture)

    def test_preview_lifecycle_uses_camera_owner(self):
        self.assertIn("session.attachPreviewLayer(v.preview)", self.viewfinder)
        self.assertIn(
            "coordinator.session.detachPreviewLayer(uiView.preview)",
            method(self.viewfinder, "dismantleUIView"),
        )
        self.assertIn(".id(ObjectIdentifier(session))", self.viewfinder)
        self.assertIn("let session: CameraSession", self.viewfinder)

    def test_orientation_is_restored_after_configuration(self):
        # Connections can be created/replaced during initial setup or lens switches.
        for name in ("configureIfNeeded", "switchTo"):
            with self.subTest(method=name):
                body = method(self.camera, name)
                commits = re.findall(
                    r"session\.commitConfiguration\(\)\s+orientPreviewLayers\(\)",
                    body,
                )
                self.assertEqual(len(commits), body.count("session.commitConfiguration()"))

    def test_configuration_lock_failures_are_not_ignored(self):
        self.assertNotRegex(self.camera, r"try\?\s+\w+\.lockForConfiguration\(\)")
        for name, device in (("configureIfNeeded", "cam"), ("applyControls", "device"),
                             ("focus", "device"), ("applyLensSwitching", "device")):
            body = method(self.camera, name)
            self.assertIn(f"try {device}.lockForConfiguration()", body)
            self.assertIn(f"defer {{ {device}.unlockForConfiguration() }}", body)

    def test_control_mutations_belong_to_session_queue(self):
        mutations = {
            "setControls": ("requested",),
            "setZoom": ("zoomFactor",),
            "focus": ("lastFocusPoint",),
            "setFlash": ("flashOn",),
        }
        for name, fields in mutations.items():
            body = method(self.camera, name)
            queued = body.index("queue.async {")
            for field in fields:
                with self.subTest(method=name, field=field):
                    match = re.search(r"\b(?:self\.)?" + field + r"\s*=", body)
                    self.assertIsNotNone(match)
                    self.assertGreater(match.start(), queued)

    def test_hardware_controls_are_private_and_meter_is_locked(self):
        for field in ("requested", "applied", "flashOn", "exposurePending", "lensLockInFlight"):
            self.assertRegex(self.camera, r"@ObservationIgnored private var " + field + r"\b")
        for field in ("exposureLocked", "focusLocked"):
            self.assertRegex(self.camera, r"private var " + field + r": Bool \{ requested\.")
        self.assertIn("var lastMeter: Meter { lock.withLock { meterSnapshot } }", self.camera)
        self.assertIn("self.lock.withLock { self.meterSnapshot = meter }", self.camera)

    def test_aperture_uses_public_format_capabilities_and_checked_bridge(self):
        stops = method(self.camera, "supportedApertures")
        for check in ("#available(iOS 27", ".builtInWideAngleCamera", "recommendedLensApertureStops",
                      "supportsExposureModeCustom", "stops.count > 1"):
            self.assertIn(check, stops)
        apply = method(self.camera, "applyExposure")
        self.assertLess(apply.index("supportsExposureModeCustom"), apply.index("device.hc_setExposure(lensAperture:"))
        self.assertIn("AVCaptureDevice.autoLensAperture", apply)
        bridge = (CAMERA.parent / "AVCaptureDevice+SafeFocus.m").read_text().split("hc_setLensAperture:")[1]
        self.assertLess(bridge.index("@try"), bridge.index("setExposureModeCustomWithLensAperture:"))
        self.assertIn("@catch (NSException", bridge)
        for dynamic in ("HCSetApertureSafely", "HCValueForKeySafely", "device.perform("):
            self.assertNotIn(dynamic, self.camera)
        self.assertNotIn("HCSafeInvocation.m in Sources", (ROOT / "HalfCam.xcodeproj/project.pbxproj").read_text())


if __name__ == "__main__":
    unittest.main()
