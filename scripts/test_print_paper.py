"""Exercise the actual Swift layout, note scoping and independent roll print queues."""
import unittest

import test_release_quality
from test_release_quality import block, source


class PrintPaperTests(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_sheet_geometry_and_note_scope(self):
        paper = source("Album/PrintPaper.swift")
        film = source("Album/FilmStrip.swift")
        code = """
        import Foundation
        import CoreGraphics
        func L(_ s: String) -> String { s }
        struct Frame: Sendable { let id = UUID() }
        struct FilmEdgeMarks: Sendable { let indices: [Int] }
        struct FilmGeometry {
            let count: Int
            let bordered: Bool
            static let pictureHeight: CGFloat = 240
            static let stripHeight: CGFloat = 300
            static let pitch: CGFloat = 190
            GEOMETRY
        }
        PAPER
        }
        let a = Frame(), b = Frame()
        precondition(PrintNote.lines("Autumn in Shanghai") == ["Autumn in", "Shanghai"])
        precondition(PrintNote.lines("Congratulations") == ["Congratulations"])
        precondition(PrintNote.lines("一二三四五六七八九十十一") == ["一二三四五六", "七八九十十一"])
        var settings = PrintOptions()
        settings.notes[[a.id, b.id]] = .text("message")
        settings.notes[[a.id]] = .text("first")
        for paper in PrintPaper.allCases {
            precondition(paper.transparent == (paper == .deckle))
            settings.paper = paper
            precondition(settings.message([a,b]) == .text(paper.hasBack ? "message" : ""))
            precondition(settings.message([a]) == .text(paper.hasBack ? "first" : ""))
            precondition(settings.message([b]).isEmpty && settings.message([b,a]).isEmpty)
            if !paper.hasBack { continue }
            settings.notes[[b.id]] = .ink(strokes: Data([1]), png: Data([2]))
            precondition(!settings.message([b]).isEmpty && settings.message([a]) == .text("first"))
            settings.notes[[b.id]] = nil
            for indices in [[1], [1,2]] {
                let marks = FilmEdgeMarks(indices: indices)
                let empty = PrintArtwork(paper: paper, marks: marks, note: .text(""))
                let art = PrintArtwork(paper: paper, marks: marks, note: .text("x"))
                if paper == .deckle {
                    let count = art.single ? 19 : 24
                    let cut = scallopedEdge(art.sheet, across: count)
                    precondition(cut == scallopedEdge(art.sheet, across: count))
                    let pitch = art.sheet.width / CGFloat(count)
                    for i in 0..<count {
                        let x = (CGFloat(i) + 0.5) * pitch
                        precondition(!cut.contains(CGPoint(x: x, y: pitch * 0.2)))
                        precondition(cut.contains(CGPoint(x: x, y: pitch * 0.3)))
                    }
                    for x in [art.picture.minX, art.picture.maxX] {
                        for y in [art.picture.minY, art.picture.maxY] {
                            precondition(cut.contains(CGPoint(x: x, y: y)))
                        }
                    }
                }
                precondition(empty.sheet == empty.bounds(.output))
                precondition(art.sheet.contains(art.picture))
                precondition(art.bounds(.front) == art.bounds(.back))
                let both = art.bounds(.output)
                if indices.count == 1 {
                    precondition(both.width > art.sheet.width * 2 && both.height < art.sheet.height * 2)
                } else {
                    precondition(both.height > art.sheet.height * 2 && both.width < art.sheet.width * 2)
                }
            }
        }
        print("geometry passed")
        """
        code = code.replace("GEOMETRY", film[film.index("    var step:"):film.index("    func photo(")])
        code = code.replace("PAPER", paper[paper.index("enum PrintPaper"):paper.index("    private func color")])
        code += paper[paper.index("func scallopedEdge("):]
        self.assertIn("geometry passed", self.swift(code))

    def test_saving_spreads_never_hides_pending_singles(self):
        review = source("Album/ExportReview.swift")
        app = source("AppModel.swift")
        code = """
        import Foundation
        import CoreGraphics
        func L(_ s: String) -> String { s }
        enum MarkII { static func number(_ i: Int) -> String { String(i) } }
        struct Frame {
            var id = UUID(), index: Int
            var developed = true, posFileName: String? = "test.jpg"
            var exported = false, exportedPairAssetIds = [String](), favorite: Bool?
        }
        struct Roll { let id = UUID(); var frames: [Frame] }
        struct AppModel {
            var albumRolls: [Roll] { [] }
            COUNTS
        }
        BATCH
        let model = AppModel()
        var roll = Roll(frames: [Frame(index: 1),Frame(index: 2),Frame(index: 3)])
        let before = ExportBatch(reviewing: roll, model: model)!
        precondition(before.items.count == 2 && before.individualPrints.count == 3)
        roll.frames[0].exportedPairAssetIds = ["asset"]
        roll.frames[1].exportedPairAssetIds = ["asset"]
        roll.frames[2].exported = true
        precondition(ExportBatch(model: model, roll: roll) == nil)
        let remaining = ExportBatch(reviewing: roll, model: model)!
        precondition(remaining.individualsOnly && remaining.items.count == 2)
        roll.frames[0].exported = true
        roll.frames[1].exported = true
        precondition(ExportBatch(reviewing: roll, model: model) == nil)
        print("queues passed")
        """
        methods = app[app.index("    private func printSaved("):app.index("    func printCounts(")]
        methods += "func printCounts(in roll: Roll) -> (pending: Int, total: Int) {" + block(app, "func printCounts(") + "}"
        batch = review[review.index("struct PrintSelection"):review.index("struct ExportReview:")]
        self.assertIn("queues passed", self.swift(code.replace("BATCH", batch.replace("@MainActor", ""))
                                                .replace("COUNTS", methods)))
