"""Exercise the live guide gates without a simulator, camera or photo library."""
import unittest

import test_release_quality
from test_release_quality import block, source


class FieldGuideChecks(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_returning_guide_once_and_preserves_preferences(self):
        app = source("AppModel.swift")
        setup = block(app, "// New installations and active lessons")
        script = """
        import Foundation
        let suite = "test.returning." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        enum UsageAnalytics {
            static let shared = Sink()
            enum Event { case guide_start }
            struct Sink { func record(_ event: Event) {} }
        }
        final class Model {
            static let returningGuideKey = "test.guide"
            var returningGuidePending = false, isOnboarding = false, fail = false
            var guideRoll: Int?
            var hasSeenHint = true, hasSeenBlackHint = true, hasSeenDarkboxHint = true
            var hasSeenAlbumHint = true, hasSeenEVHint = true, hasSeenFlashHint = true
            var hasSeenManualHint = true, hasSeenRewindHint = true, hasSeenExportHint = true, hasSeenKeepHint = true
            func persistSoon() {}
            func startOrResumeGuide(skipIntroduction: Bool) {
                precondition(skipIntroduction)
                isOnboarding = !fail
            }
            func launch() { SETUP }
            func answer(start: Bool) -> Bool { ANSWER }
            func replayFeatureHints() { REPLAY }
        }
        for fresh in [true, false] {
            for begin in [true, false] {
                prefs.removePersistentDomain(forName: suite)
                prefs.set(false, forKey: "halfcam.guide.featureHints")
                prefs.set(true, forKey: "halfcam.guide.flash")
                prefs.set(7, forKey: "halfcam.guide.read")
                let m = Model()
                m.isOnboarding = fresh
                m.launch()
                precondition(m.returningGuidePending == !fresh)
                if !fresh {
                    m.fail = true
                    precondition(!m.answer(start: true) && m.returningGuidePending && m.hasSeenExportHint)
                    m.fail = false
                    precondition(m.answer(start: begin) && m.isOnboarding == begin)
                    precondition(m.hasSeenExportHint == !begin && prefs.bool(forKey: "halfcam.guide.flash") == !begin)
                }
                let next = Model()
                next.launch()
                precondition(!next.returningGuidePending)
                precondition(prefs.object(forKey: "halfcam.guide.featureHints") as? Bool == false)
                precondition(prefs.integer(forKey: "halfcam.guide.read") == 7)
            }
        }
        print("returning guide passed")
        """.replace("SETUP", setup).replace("ANSWER", block(app, "func answerReturningGuide("))
        script = script.replace("REPLAY", block(app, "func replayFeatureHints(")).replace("UserDefaults.standard", "prefs")
        self.assertIn("returning guide passed", self.swift(script))

    def test_camera_tips_wait_for_an_idle_formal_roll(self):
        camera = source("Camera/CameraView.swift")
        script = """
        enum Opening { case checking, camera, updates }
        enum Phase { case active, background }
        struct Roll { var isTutorial = false }
        struct Feedback { var current: Int? }
        struct Model {
            var currentRoll: Roll? = Roll()
            var feedback = Feedback()
            var isOnboarding = false, isCapturing = false
            var showSettings = false, showAlbum = false, showDarkroom = false
            var showPaywall = false, showDarkbox = false
        }
        struct Camera {
            var model = Model()
            var featureHints = true, showsMetalHighlights = true
            var opening = Opening.camera, scenePhase = Phase.active
            var showingRelease = false, needsCameraAccess = false, extraLocked = false
            var shutterDown = false, mxActive = false, showLoader = false, showUnload = false
            var showStatus = false, captureFailed = false
            var previewTrim: Int?, keepExposureID: Int?
            var finderHint = ""
            var canExplainReference: Bool { REFERENCE }
            var canTeachControl: Bool { ELIGIBLE }
        }
        assert(Camera().canTeachControl)
        func blocked(_ change: (inout Camera) -> Void) {
            var camera = Camera()
            change(&camera)
            assert(!camera.canTeachControl)
        }
        blocked { $0.featureHints = false }
        blocked { $0.model.currentRoll = nil }
        blocked { $0.model.currentRoll?.isTutorial = true }
        blocked { $0.model.isOnboarding = true }
        blocked { $0.scenePhase = .background }
        blocked { $0.opening = .updates }
        blocked { $0.model.isCapturing = true }
        blocked { $0.model.showSettings = true }
        blocked { $0.needsCameraAccess = true }
        blocked { $0.showLoader = true }
        blocked { $0.mxActive = true }
        blocked { $0.shutterDown = true }
        blocked { $0.model.feedback.current = 1 }
        blocked { $0.finderHint = "busy" }
        print("gates passed")
        """.replace("REFERENCE", block(camera, "private var canExplainReference:")).replace(
            "ELIGIBLE", block(camera, "private var canTeachControl:"))
        self.assertIn("gates passed", self.swift(script))

    def test_progress_and_demo_are_independent_of_capture(self):
        camera = source("Camera/CameraView.swift")
        shot = block(camera, "private func finishShutter(")
        for feature in ("Flash", "Manual"):
            self.assertNotIn(f"mark{feature}Hint()", shot)
        guide = source("Album/FieldGuide.swift")
        script = """
        func L(_ s: String) -> String { s }
        enum Lesson: Int, CaseIterable { LESSONS }
        assert(Lesson.allCases.map(\\.rawValue) == Array(1...7))
        assert(Lesson.allCases.allSatisfy { !$0.title.isEmpty && $0.steps.count >= 2 })
        print("lessons passed")
        """.replace("LESSONS", block(guide, "private enum Lesson:"))
        self.assertIn("lessons passed", self.swift(script))
        demo = block(guide, "private func illustration(")
        for operation in ("model.set", "model.toggle", "commitShot", "StereoModel", "PhotoExport"):
            self.assertNotIn(operation, demo)
