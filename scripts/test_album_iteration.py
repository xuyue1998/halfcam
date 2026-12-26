"""Real model and album code, with synthetic rolls. No PhotoKit, disk library or simulator."""
from pathlib import Path
import subprocess
import tempfile
import unittest

from benchmark_album_maintenance import ROOT, between


class AlbumIteration(unittest.TestCase):
    def test_clip_retries_only_the_record_and_shares_without_gps_by_default(self):
        from test_camera_session import method
        view = (ROOT / "HalfCam/Album/SelectionClip.swift").read_text().split("private struct ClipSingles: View")[1]
        retry = method(view, "retryRecord")
        self.assertIn("clip.singles.checkpoint", view)
        self.assertIn("model.liveFrame(", view)
        self.assertIn("guard !busy, issue == .checkpoint", retry)
        self.assertIn("if await model.retryPrintCheckpoint()", retry)
        self.assertNotIn("exportJPEGPayload", retry)
        self.assertNotIn("start(", retry)
        self.assertIn("shareLocation = false", view)
        start = method(view, "start")
        self.assertIn("hasLocation && shareLocation", start)
        self.assertIn("includeLocation ? data : FilmRenderer.removingGPS(data)", start)
        self.assertIn("try payload.write", start)
        self.assertIn("model.exportJPEGPayload(data,", start)

    def test_timeline_favorites_index_and_legacy_decode(self):
        app = (ROOT / "HalfCam/AppModel.swift").read_text()
        album = (ROOT / "HalfCam/Album/AlbumView.swift").read_text()
        review = (ROOT / "HalfCam/Album/ExportReview.swift").read_text()
        index = (ROOT / "scripts/benchmark_camera_index.swift").read_text()
        code = r"""
import Foundation
import Observation
func L(_ value: String) -> String { value }
struct FilmRecipe { let name: String }
TIMELINE
CLIP_CODE
FAVORITES
@Observable final class Library {
    LIBRARY
    var guideRollID: UUID?
    var isOnboarding = false
    var writes = 0
    func persistSoon() { writes += 1 }
    ALBUM
    TOGGLE
    STRIP
    func strip(_ roll: Roll, _ page: Int) -> [Int] { albumStripFrames(roll, page: page).map(\.index) }
}
@main struct Check {
    STATS
    static func main() throws {
        let date = Date(timeIntervalSince1970: 1_704_067_200) // Jan 1, 2024 UTC
        precondition(SelectionClip.carrierRanges(count: 0).isEmpty)
        for n in 1...36 { precondition(SelectionClip.carrierRanges(count: n) == [0..<n]) }
        precondition(SelectionClip.carrierRanges(count: 40) == [0..<36, 36..<40])
        for count in [5, 30, 100, 240, 500] {
            FIXTURE
            let suite = UUID().uuidString
            let prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            let clip = SelectionClip(defaults: prefs)
            precondition(clip.resolve(rolls).isEmpty)
            if count >= 36 {
                let across = (0..<36).reversed().map { ClipPhoto(roll: rolls[$0], slot: $0).id }
                precondition(clip.add(across))
                var updated = rolls
                updated[35].albumName = "Renamed"
                updated[35].frames[35].exported = false
                updated[34].frames.remove(at: 34)
                let live = clip.resolve(updated)
                precondition(live.map(\.id) == across.filter { $0 != across[1] })
                precondition(live[0].roll.albumName == "Renamed" && !live[0].frame.exported)
                clip.replace([])
            }
            let a = ClipPhoto(roll: rolls[0], slot: 2)
            let b = ClipPhoto(roll: rolls[1], slot: 4)
            let c = ClipPhoto(roll: rolls[0], slot: 5)
            clip.add([a.id, b.id, a.id, c.id])
            precondition(clip.keys == [a.id, b.id, c.id])
            clip.move(c.id, to: a.id)
            let reopened = SelectionClip(defaults: prefs)
            precondition(reopened.resolve(rolls).map(\.id) == [c.id, a.id, b.id])
            precondition(reopened.resolve([rolls[1]]).map(\.id) == [b.id])
            reopened.toggle(a.id)
            precondition(reopened.keys == [c.id, b.id])
            let clipKeys = (0..<40).map { ClipPhoto(roll: rolls[0], slot: $0).id }
            reopened.replace([])
            precondition(reopened.add(Array(clipKeys.prefix(35))))
            precondition(reopened.remaining == 1)
            precondition(!reopened.add([clipKeys[35], clipKeys[36]]))
            precondition(reopened.keys == Array(clipKeys.prefix(35)))
            precondition(reopened.add([clipKeys[0], clipKeys[35], clipKeys[35]]))
            precondition(reopened.keys.count == 36 && reopened.remaining == 0)
            precondition(!reopened.toggle(clipKeys[36]))
            precondition(reopened.toggle(clipKeys[0]) && reopened.toggle(clipKeys[36]))
            precondition(SelectionClip(defaults: prefs).keys == Array(clipKeys[1...36]))
            reopened.replace(clipKeys)
            let legacyClip = SelectionClip(defaults: prefs)
            precondition(legacyClip.keys == clipKeys && legacyClip.remaining == 0)
            precondition(legacyClip.resolve(rolls).map(\.id) == clipKeys)
            precondition(!legacyClip.add([b.id]))
            for key in clipKeys.prefix(5) { precondition(legacyClip.toggle(key)) }
            precondition(legacyClip.toggle(b.id) && legacyClip.keys.count == 36)
            let hits = AlbumMonth.build(rolls, favorites: false, ascending: false, developed: false, included: [b.frame.id])
            precondition(hits.flatMap(\.items).map(\.slot) == [4])
            for i in rolls.indices {
                rolls[i].developedAt = date.addingTimeInterval(Double(i))
                rolls[i].frames[0].shotUTCOffset = -3600
                rolls[i].frames[1].shotUTCOffset = 3600
            }
            let model = Library()
            model.rolls = rolls
            precondition(model.albumRolls.first?.id == rolls.last?.id)
            let first = rolls[0]
            precondition(model.strip(first, 0) == [1,2,3,4,5,6])
            precondition(model.strip(first, 5) == [9,10,11,12,13,14])
            precondition(model.strip(first, 35) == [67,68,69,70,71,72])
            var short = first
            short.frames = Array(first.frames.prefix(3))
            precondition(model.strip(short, 1) == [1,2,3])
            precondition(model.albumRoll(id: first.id) == first)
            precondition(model.albumRoll(id: UUID()) == nil)
            model.guideRollID = first.id
            precondition(model.albumRoll(id: first.id) == nil)
            precondition(model.albumRolls.count == count - 1)
            model.isOnboarding = true
            precondition(model.albumRolls.count == count)
            precondition(model.albumRoll(id: first.id) == first)
            model.rolls[0].state = .waiting
            precondition(model.albumRoll(id: first.id) == nil)
            precondition(model.albumRolls.count == count - 1)
            model.rolls[0].state = .ready
            let pair = Array(first.frames.prefix(2))
            let old = try JSONEncoder().encode(first)
            precondition(!String(decoding: old, as: UTF8.self).contains("favorite"))
            let legacy = try JSONDecoder().decode(Roll.self, from: old)
            precondition(legacy.frames[0].favorite == nil)
            model.toggleFavorites(rollID: first.id, frames: [pair[0]])
            model.toggleFavorites(rollID: first.id, frames: pair)
            let updated = try JSONDecoder().decode(Roll.self, from: JSONEncoder().encode(model.rolls[0]))
            precondition(updated.frames.prefix(2).allSatisfy { $0.favorite == true })
            precondition(!updated.frames[0].pendingFavorite)
            model.rolls[0].frames[0].exported = false
            precondition(model.rolls[0].frames[0].pendingFavorite)
            let picks = AlbumMonth.build(model.rolls, favorites: true, ascending: false, developed: false)
            precondition(picks.map(\.id) == [202401, 202312])
            precondition(picks.flatMap(\.items).map(\.slot) == [1, 0])
            var path = AlbumSequence(months: picks, id: updated.frames[1].id, favorites: true)!
            precondition(!path.move(-1, keepingCurrent: false) && path.items.count == 2)
            precondition(path.move(1, keepingCurrent: true) && path.current.slot == 0)
            var reverse = path
            precondition(reverse.move(-1, keepingCurrent: false) && reverse.current.slot == 1 && reverse.items.count == 1)
            precondition(path.move(-1, keepingCurrent: true) && path.move(1, keepingCurrent: false))
            precondition(path.current.slot == 0 && path.index == 0 && path.items.count == 1)
            let ordered = AlbumMonth.build(Array(model.rolls.prefix(2)), favorites: false, ascending: true, developed: true)
            var photos = AlbumSequence(months: ordered, id: first.frames.last!.id, favorites: false)!
            precondition(photos.move(1, keepingCurrent: false) && photos.current.rollID == model.rolls[1].id)
            precondition(photos.move(-1, keepingCurrent: true) && photos.current.id == first.frames.last!.id)
            model.toggleFavorites(rollID: first.id, frames: pair)
            precondition(model.rolls[0].frames.allSatisfy { $0.favorite == nil } && model.writes == 3)
            var before = [Double](), after = [Double](), timeline = [Double]()
            for _ in 0..<30 {
                var t = now()
                let sorted = model.rolls.filter { $0.state == .ready && ($0.id != model.guideRollID || model.isOnboarding) }
                    .sorted { ($0.developedAt ?? $0.loadedAt) > ($1.developedAt ?? $1.loadedAt) }
                before.append(Double(now()-t)/1e6)
                t = now()
                let cached = model.albumRolls
                after.append(Double(now()-t)/1e6)
                precondition(sorted.map(\.id) == cached.map(\.id))
                t = now()
                let months = AlbumMonth.build(cached, favorites: false, ascending: false, developed: false)
                timeline.append(Double(now()-t)/1e6)
                precondition(months.reduce(0) { $0 + $1.items.count } == count * 72)
            }
            print(count, "rolls • ms p50/p95 • sort", stats(before), "cached", stats(after), "timeline", stats(timeline))
        }
    }
}
"""
        for marker, fragment in {
            "CLIP_CODE": between((ROOT / "HalfCam/Album/SelectionClip.swift").read_text(), "struct ClipKey:", "struct ClipMenu:"),
            "TIMELINE": between(album, "struct AlbumMonth:", "private struct PhotoTimeline:"),
            "FAVORITES": between(review, "extension Frame {", "struct ExportBatch"),
            "LIBRARY": between(app, "    var rolls: [Roll] = []", "    @ObservationIgnored private var exportAudit"),
            "ALBUM": between(app, "    func albumRoll(id:", "    var bodyHistory"),
            "STRIP": between(app, "    private func albumStripFrames(", "    func prepareAlbumStrip("),
            "TOGGLE": between(app, "    func toggleFavorites(", "    func markExported("),
            "FIXTURE": between(index, "            var rolls: [Roll]", "            let active = Roll"),
            "STATS": between(index, "    static let iterations", "    static func main()").replace("%.2f", "%.5f"),
        }.items():
            code = code.replace(marker, fragment)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "AlbumCheck.swift"
            path.write_text(code)
            binary = path.with_suffix("")
            subprocess.run(["swiftc", "-O", ROOT / "HalfCam/Models.swift", path, "-o", binary], check=True)
            subprocess.run([binary], check=True)


if __name__ == "__main__":
    unittest.main()
