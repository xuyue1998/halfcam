"""Only a current, checked roll may enable the destructive action."""
import unittest
import test_release_quality
from test_release_quality import source, method, block


class DeleteAuditTests(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_both_export_types_and_stale_results(self):
        app = source("AppModel.swift")
        album = source("Album/AlbumView.swift")
        dialog = block(album, "if let roll = pendingDelete")
        self.assertNotIn("deleteAlbumRoll", block(dialog, "if checking"))
        self.assertIn("pendingDelete = nil", block(dialog, "if checking"))
        self.assertIn("check.fullAccess && verifiedForDeletion != live", dialog)
        self.assertIn("ExportAudit.scan([live]", dialog)
        self.assertIn("!Task.isCancelled", dialog)
        self.assertIn("verifiedForDeletion == live", block(dialog, "confirm: {"))
        self.swift("""
        import Foundation
        struct Frame: Equatable {
            var exported = false
            var exportedAssetIds = [String]()
            var exportedPairAssetIds = [String]()
            var developed = true, posFileName: String? = "pos"
        }
        struct Roll: Equatable {
            let id = UUID()
            var frames: [Frame]
        }
        struct ExportAudit { AUDIT }
        final class Model {
            var rolls = [Roll]()
            var writes = 0
            func persistSoon() { writes += 1 }
            func applyDeletionAudit(_ audit: ExportAudit, to snapshot: Roll) -> Roll? { APPLY }
            PRINTS
        }
        for pair in [true, false] {
            let original = Roll(frames:pair ? Array(repeating: Frame(exportedPairAssetIds:["id"]), count:2)
                                : [Frame(exported:true,exportedAssetIds:["id"])])
            let m = Model()
            m.rolls = [original]
            let live = ExportAudit.scan([original]) { $0 }
            let gone = ExportAudit.scan([original]) { _ in [] }
            precondition(m.applyDeletionAudit(live,to:original) == original && m.writes == 0)
            m.rolls[0].frames[0].exportedAssetIds.append("later")
            precondition(m.applyDeletionAudit(gone,to:original) == nil && m.writes == 0)
            m.rolls = [original]
            precondition(m.unexportedDumpGroups(in:original).isEmpty)
            let revised = m.applyDeletionAudit(gone,to:original)!
            precondition(m.unexportedDumpGroups(in:revised).count == 1 && m.writes == 1)
        }
        """.replace("AUDIT",block(source("Album/PhotoExport.swift"), "struct ExportAudit:"))
            .replace("APPLY", method(app,"applyDeletionAudit"))
            .replace("PRINTS",app[app.index("    private func printSaved("):app.index("    func printCounts(")]))
