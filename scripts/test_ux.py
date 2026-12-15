"""Behavioral regression checks for the camera UX changes."""
import unittest
import test_release_quality
from test_release_quality import block, method, source


class InteractionChecks(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_membership_recommendations_cover_selected_roll_and_monthly_quota(self):
        code = """
        import Foundation
        enum MembershipTier { case free, yearly, lifetime }
        enum AppConst {
            static let capacities = [12, 24, 36, 54, 72]
            static func monthlyLimit(_ tier: MembershipTier) -> Int? { LIMIT }
            static func allowedCapacities(_ tier: MembershipTier) -> [Int] { LENGTHS }
        }
        struct MembershipOffer { OFFER }
        for frames in [24, 36] {
            let offer = MembershipOffer(current: .free, requested: frames, used: 3)
            assert(offer.plans == [.yearly, .lifetime])
            assert(offer.remaining(.yearly) == 6)
            assert(offer.remaining(.lifetime) == nil)
        }
        for frames in [54, 72] {
            for tier in [MembershipTier.free, .yearly] {
                assert(MembershipOffer(current: tier, requested: frames, used: 0).plans == [.lifetime])
            }
        }
        let expired = MembershipOffer(current: .free, requested: nil, used: 10)
        assert(expired.plans == [.lifetime] && expired.remaining(.yearly) == 0)
        assert(MembershipOffer(current: .yearly, requested: nil, used: 6).plans == [.lifetime])
        assert(MembershipOffer(current: .lifetime, requested: nil, used: 40).plans.isEmpty)
        print("membership choices passed")
        """.replace("LIMIT", method(source("Models.swift"), "monthlyLimit")).replace(
            "LENGTHS", method(source("Models.swift"), "allowedCapacities")).replace(
            "OFFER", block(source("Store/PaywallView.swift"), "struct MembershipOffer "))
        self.assertIn("membership choices passed", self.swift(code))

    def test_upgrade_tops_up_only_the_difference_after_spending_tickets(self):
        code = """
        enum MembershipTier { case free, yearly, lifetime }
        enum AppConst {
            static func monthlySkipGrant(_ tier: MembershipTier) -> Int { GRANTS }
        }
        struct Balance {
            var tier: MembershipTier = .free
            var waitingForFirstUnlock = true
            var skipGranted = 0, skipGrantQuota = 0
            func persistSoon() {}
            func pushSkipCloud() {}
            mutating func syncSkipGrant() { SYNC }
        }
        var user = Balance()
        user.syncSkipGrant()
        assert(user.skipGranted == 0 && user.skipGrantQuota == 0)
        user.waitingForFirstUnlock = false
        user.syncSkipGrant()
        assert(user.skipGranted == 1)
        user.skipGranted -= 1
        user.tier = .yearly
        user.syncSkipGrant()
        user.syncSkipGrant()
        assert(user.skipGranted == 2)
        user.tier = .lifetime
        user.syncSkipGrant()
        assert(user.skipGranted == 5)
        user.tier = .free
        user.syncSkipGrant()
        user.tier = .lifetime
        user.syncSkipGrant()
        assert(user.skipGranted == 5)
        print("grant accounting passed")
        """.replace("GRANTS", method(source("Models.swift"), "monthlySkipGrant")).replace(
            "SYNC", method(source("AppModel.swift"), "syncSkipGrant"))
        self.assertIn("grant accounting passed", self.swift(code))

    def test_only_new_ticket_transactions_report_a_grant(self):
        entitlements = source("Store/Entitlements.swift")
        code = """
        final class Ledger {
            var skipRevokedIds: [String] = []
            var skipTxCounts: [String: Int] = [:]
            var delivered = 0
            func persistSkipTx() {}
            func emitSkip(_ count: Int) { delivered += count }
            func grantSkip(_ id: String, count: Int, emit: Bool) -> Int { GRANT }
            func revokeSkip(_ id: String) { REVOKE }
        }
        let ledger = Ledger()
        assert(ledger.grantSkip("history", count: 3, emit: false) == 0)
        assert(ledger.grantSkip("history", count: 3, emit: true) == 0)
        assert(ledger.grantSkip("new", count: 3, emit: true) == 3)
        assert(ledger.grantSkip("new", count: 3, emit: true) == 0)
        assert(ledger.delivered == 3)
        ledger.revokeSkip("new")
        ledger.revokeSkip("new")
        assert(ledger.grantSkip("new", count: 3, emit: true) == 0)
        assert(ledger.delivered == 0)
        print("ticket accounting passed")
        """.replace("GRANT", method(entitlements, "grantSkip")).replace(
            "REVOKE", method(entitlements, "revokeSkip"))
        self.assertIn("ticket accounting passed", self.swift(code))

    def test_shutter_ignores_jitter_and_diagonal_drags(self):
        policy = block(source("Camera/WinderView.swift"), "enum ShutterGesture ")
        code = """
        import Foundation
        enum ShutterGesture { POLICY }
        for dx: CGFloat in [-12, 0, 12] {
            for dy: CGFloat in [-15, -8, 0, 8, 15] {
                assert(!ShutterGesture.adjustsExposure(dx: dx, dy: dy))
            }
        }
        assert(ShutterGesture.adjustsExposure(dx: 0, dy: 16))
        assert(ShutterGesture.adjustsExposure(dx: 5, dy: -24))
        assert(!ShutterGesture.adjustsExposure(dx: 24, dy: 24))
        assert(!ShutterGesture.adjustsExposure(dx: -32, dy: -20))
        assert(!ShutterGesture.adjustsExposure(dx: 40, dy: 0))
        print("gesture classification passed")
        """.replace("POLICY", policy)
        self.assertIn("gesture classification passed", self.swift(code))

    def test_reexport_can_save_a_copy_without_losing_tracking(self):
        body = method(source("AppModel.swift"), "exportJPEGPayload")
        code = """
        import Foundation
        enum PhotoExport {
            enum Outcome { case failed, noPrints, saved(Int, [String]) }
            static func saveJPEGs(_ data: [Data]) async -> Outcome { .saved(1, ["new-copy"]) }
        }
        struct Frame { let id: UUID; let exported: Bool }
        final class Model {
            var frames: [Frame] = []
            var exportBusy = false
            var exportedIDs: [UUID] = []
            var tracking = [String]()
            func beginExport() async -> Bool { exportBusy = true; return true }
            func liveFrame(rollId: UUID, frameId: UUID) -> Frame? { frames.first { $0.id == frameId } }
            func isPairDumped(_ frames: [Frame]) -> Bool { frames.allSatisfy(\\.exported) }
            func markExported(rollId: UUID, frameIds: [UUID], assetId: String?, asPair: Bool) {
                exportedIDs = frameIds
                if let assetId { tracking.append(assetId) }
            }
            func exportJPEGPayload(_ data: Data, rollId: UUID, frameIds: [UUID],
                                   asPair: Bool = false, copy: Bool = false) async -> PhotoExport.Outcome { BODY }
        }
        let model = Model()
        let roll = UUID(), first = UUID(), second = UUID()
        model.frames = [Frame(id: first, exported: true), Frame(id: second, exported: true)]
        let old = await model.exportJPEGPayload(Data([1]), rollId: roll, frameIds: [first])
        if case .noPrints = old {} else { fatalError() }
        assert(model.tracking.isEmpty && !model.exportBusy)
        let copy = await model.exportJPEGPayload(Data([1]), rollId: roll, frameIds: [first, second],
                                               asPair: true, copy: true)
        if case .saved = copy {} else { fatalError() }
        assert(model.exportedIDs == [first, second] && model.tracking == ["new-copy"])
        assert(!model.exportBusy)
        let missing = await model.exportJPEGPayload(Data([1]), rollId: roll, frameIds: [UUID()], copy: true)
        if case .failed = missing {} else { fatalError() }
        assert(model.tracking.count == 1 && !model.exportBusy)
        print("repeat export passed")
        """.replace("BODY", body)
        self.assertIn("repeat export passed", self.swift(code))

    def test_disabling_audio_stops_running_loops(self):
        text = source("Feel/Soundboard.swift")
        declarations = "\n".join(line for line in text.splitlines()
                                 if line.strip().startswith(("var enabled =", "var active =", "var ambientEnabled =")))
        code = """
        import Foundation
        final class Player {
            var stops = 0
            var currentTime = 4.0
            func stop() { stops += 1 }
        }
        final class Sound {
            DECLARATIONS
            var players = ["water": Player(), "rewind": Player(), "shutter": Player()]
            var ticks = [Player(), Player()]
            var decay: Task<Void, Never>?
            var fades: [String: Task<Void, Never>] = [:]
            func stop(_ name: String) { STOP }
            func silence() { SILENCE }
        }
        let sound = Sound()
        sound.ambientEnabled = false
        assert(sound.players["water"]!.stops == 1 && sound.players["rewind"]!.stops == 0)
        sound.enabled = false
        assert(sound.players["rewind"]!.stops == 1 && sound.players["water"]!.currentTime == 0)
        assert(sound.ticks.allSatisfy { $0.stops == 1 })
        sound.active = false
        assert(sound.players.values.allSatisfy { $0.stops >= 2 })
        print("audio lifecycle passed")
        """.replace("DECLARATIONS", declarations).replace(
            "STOP", method(text, "stop")).replace("SILENCE", method(text, "silence"))
        self.assertIn("audio lifecycle passed", self.swift(code))


if __name__ == "__main__":
    unittest.main()
