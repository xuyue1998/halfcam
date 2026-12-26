"""Exercise the production queue without an iOS simulator or user data."""

import unittest
import test_release_quality
from test_release_quality import block, source


class FeedbackTests(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def run_queue(self, scenario):
        queue = block(source("RootView.swift"), "final class FeedbackCenter")
        self.swift("""
        import Foundation
        import Observation
        @Observable final class FeedbackCenter {
        """ + queue + """
        }
        let center = FeedbackCenter()
        """ + scenario)

    def test_deleted_roll_uses_neighbors_in_display_order(self):
        neighbor = block(source("Album/AlbumView.swift"), "static func neighbor(afterRemoving")
        self.swift("""
        import Foundation
        struct Roll { let id = UUID() }
        func neighbor(afterRemoving id: UUID, from rows: [Roll]) -> UUID? {
        """ + neighbor + """
        }
        let a = Roll(), b = Roll(), c = Roll()
        let rows = [c, a, b]
        precondition(neighbor(afterRemoving: c.id, from: rows) == a.id)
        precondition(neighbor(afterRemoving: a.id, from: rows) == b.id)
        precondition(neighbor(afterRemoving: b.id, from: rows) == a.id)
        precondition(neighbor(afterRemoving: a.id, from: [a]) == nil)
        precondition(neighbor(afterRemoving: b.id, from: [a]) == nil)
        """)

    def test_deletion_receipt_yields_to_cleanup_failure(self):
        self.run_queue("""
        let slip = FeedbackCenter.RollReceipt(title: "Kyoto", count: "7 frames")
        center.post("deleted", .album, receipt: slip)
        precondition(center.current?.announcement == "Kyoto\\n7 frames\\ndeleted")
        let other = FeedbackCenter.RollReceipt(title: "Tokyo", count: "4 frames")
        center.post("deleted", .album, receipt: other)
        precondition(center.pending.count == 1 && center.current?.receipt == other)
        center.post("cleanup", .failure)
        center.post("deleted", .album, receipt: slip)
        precondition(center.pending.count == 1 && center.current?.text == "cleanup")
        precondition(center.current?.receipt == nil)
        """)

    def test_using_tickets_clears_only_ticket_receipts_even_behind_an_error(self):
        self.run_queue("""
        center.post("received", .purchase, productID: "tickets")
        let timer = center.current!.id
        center.post("paper", .purchase, productID: "paper")
        center.post("approval", .pendingPurchase, productID: "tickets")
        center.post("storage", .storage)
        center.dismissReceipts(for: "tickets")
        center.finish(timer)
        precondition(center.pending.map { $0.text } == ["storage", "paper", "approval"])
        """)

    def test_repeated_text_restarts_lifetime_and_old_timer_cannot_clear_it(self):
        self.run_queue("""
        for kind in [FeedbackCenter.Kind.failure, .album, .darkbox, .purchase] {
            center.post("same", kind)
            let old = center.current!.id
            center.post("same", kind)
            let fresh = center.current!.id
            precondition(old != fresh && center.pending.count == 1)
            center.finish(old)
            precondition(center.current?.id == fresh)
            center.finish(fresh)
            precondition(center.current == nil)
        }
        """)

    def test_errors_survive_modal_navigation_and_successes(self):
        self.run_queue("""
        center.post("sent", .darkbox)
        center.post("deleted", .album)
        precondition(center.pending.count == 1 && center.current?.text == "deleted")
        center.discardSuccess()
        precondition(center.current == nil)
        center.post("auto export", .failure)
        let timer = center.current!.id
        center.post("index", .storage)
        center.post("library", .library)
        center.post("tickets", .purchase)
        center.discardSuccess()
        center.finish(timer)
        precondition(center.pending.map { $0.text } == ["library", "index", "auto export"])
        for expected in [true, true, false] {
            precondition(center.current!.kind.requiresAcknowledgement == expected)
            center.finish(center.current!.id)
        }
        precondition(center.current == nil)
        """)

    def test_voiceover_only_announces_visible_events_once(self):
        self.run_queue("""
        center.post("", .failure)
        precondition(center.current == nil)
        center.post("automatic export", .failure)
        let first = center.current!.id
        precondition(center.shouldAnnounce(first))
        center.post("disk", .storage)
        precondition(!center.shouldAnnounce(first))
        let second = center.current!.id
        precondition(center.shouldAnnounce(second))
        center.finish(second)
        precondition(!center.shouldAnnounce(first))
        precondition(!center.shouldAnnounce(second))
        """)

    def test_repeating_an_active_error_refreshes_timer_without_reannouncing(self):
        self.run_queue("""
        center.post("saving failed", .failure)
        let old = center.current!.id
        precondition(center.shouldAnnounce(old))
        center.post("saving failed", .failure)
        let refreshed = center.current!.id
        precondition(refreshed != old && !center.shouldAnnounce(refreshed))
        center.finish(old)
        precondition(center.current?.id == refreshed)
        center.finish(refreshed)
        center.post("saving failed", .failure)
        precondition(center.shouldAnnounce(center.current!.id))
        """)

    def test_only_new_persisted_paper_grants_issue_a_receipt(self):
        store = source("Store/Entitlements.swift")
        self.swift("""
        import Foundation
        func L(_ text: String) -> String { text }
        struct PaperLedger: Codable, Equatable { LEDGER }
        struct PaperWallet {
            var active = PaperLedger()
            static var canSave = false
            func save() throws {
                if !Self.canSave { throw CocoaError(.fileWriteUnknown) }
            }
        }
        final class Transaction {
            let id = 1, purchasedQuantity = 1, productID = "paper"
            var revocationDate: Date?
            var finished = false
            func finish() async { finished = true }
        }
        final class Store {
            static let paperID = "paper"
            enum Result { case paper }
            var papers: PaperWallet? = PaperWallet()
            func refreshPaperCloud() {}
            var receipts = 0, failures = 0
            func confirm(_ result: Result) { receipts += 1 }
            func publish(_ text: String) { failures += 1 }
            func resolvePending(_ product: String) {}
            func deliverPaper(_ tx: Transaction) async { DELIVER }
        }
        let store = Store(), tx = Transaction()
        await store.deliverPaper(tx)
        precondition(!tx.finished && store.failures == 1 && store.receipts == 0)
        PaperWallet.canSave = true
        await store.deliverPaper(tx)
        precondition(tx.finished && store.receipts == 1)
        await store.deliverPaper(tx)
        tx.revocationDate = Date()
        await store.deliverPaper(tx)
        precondition(store.receipts == 1 && store.papers?.active.balance == 0)
        """.replace("LEDGER", block(store, "struct PaperLedger:"))
           .replace("DELIVER", block(store, "func deliverPaper(")))

    def test_purchase_completion_replaces_only_the_matching_pending_notice(self):
        self.run_queue("""
        center.post("pending", .pendingPurchase, productID: "tickets")
        let old = center.current!.id
        center.post("pending", .pendingPurchase, productID: "paper")
        center.post("received", .purchase, productID: "tickets")
        center.finish(old)
        precondition(center.current?.text == "received")
        precondition(center.pending.count == 2 && center.pending.last?.productID == "paper")
        center.resolvePurchase("paper")
        precondition(center.pending.count == 1)
        center.finish(center.current!.id)
        center.post("pending", .pendingPurchase, productID: "tickets")
        center.post("disk", .storage)
        center.post("received", .purchase, productID: "tickets")
        center.discardSuccess()
        precondition(center.pending.map { $0.text } == ["disk", "received"])
        """)

    def test_coach_waits_for_explicit_selection_or_dismissal_and_download_uses_shared_surface(self):
        viewer = block(source("Album/AlbumView.swift"), "private struct PairViewer:")
        hint = block(viewer, "private func finishSelectionTip()")
        self.assertIn("model.markExportHint()", hint)
        self.assertIn("old.selected != nil && next.selected == nil", viewer)
        self.assertIn("dismiss: finishSelectionTip", viewer)
        self.assertNotIn("Task.sleep", block(viewer, "private var albumLesson:"))
        self.assertIn("model.feedback.current == nil", block(viewer, "private var coachVisible:"))
        self.assertIn(".drawerSurface()", block(source("Album/StereoPrinter.swift"), "private var preparation:"))

    def test_no_independent_bottom_toasts_or_nested_body_sheets(self):
        for file in ["Album/AlbumView.swift", "Album/DarkboxView.swift",
                     "Camera/CameraView.swift", "Store/PaywallView.swift"]:
            self.assertNotIn("ChromeToast(", source(file))
        album = source("Album/AlbumView.swift")
        for name in ["BodyService", "BodyInspector", "BodyRecords", "RefinishBody"]:
            self.assertNotIn(".sheet(", block(album, "private struct " + name + ":"))
        refinish = block(album, "private struct RefinishBody:")
        self.assertIn("MarkDrawer(", refinish)
        self.assertIn("guard canRefinish", refinish)
        self.assertIn("acknowledged && model.tier == tier", refinish)

    def test_mx_tip_waits_and_duplicate_save_errors_are_removed(self):
        camera = source("Camera/CameraView.swift")
        self.assertIn("finderHint.isEmpty", block(camera, "private var canExplainReference:"))
        self.assertIn("seenReferenceTip = true", block(camera, "private func toggleMX("))
        for file in ["Camera/CameraView.swift", "Camera/LoadRollView.swift"]:
            self.assertNotIn("记录保存失败，请检查存储空间", source(file))
