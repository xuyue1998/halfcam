"""Compare local bookkeeping on synthetic libraries, without PhotoKit, SwiftUI or disk I/O."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def between(text, start, end):
    a = text.index(start)
    return text[a:text.index(end, a)]


def main():
    app = (ROOT / "HalfCam/AppModel.swift").read_text()
    album = (ROOT / "HalfCam/Album/AlbumView.swift").read_text()
    photo = (ROOT / "HalfCam/Album/PhotoExport.swift").read_text()
    index = (ROOT / "scripts/benchmark_camera_index.swift").read_text()
    swift = """
import Foundation
import Observation
func L(_ value: String) -> String { value }
struct FilmRecipe { let name: String }
AUDIT
PAIRS
@inline(never) func previousPairs(_ frames: [Frame]) -> [[Frame]] {
    stride(from: 0, to: frames.count, by: 2).map { i in
        Array(frames[i..<min(i + 2, frames.count)])
    }
}
@Observable final class Library {
    LIBRARY
    var guideRollID: UUID?
    var isOnboarding = false
    ALBUM
    PRINTS
    COUNTS
    @inline(never) func previousCount() -> Int {
        albumRolls.reduce(0) { $0 + printCounts(in: $1).pending }
    }
}
@main struct Benchmark {
    STATS
    static func compare(_ name: String, _ before: () -> Int, _ after: () -> Int) {
        var a = [Double](), b = [Double]()
        func measure(_ read: () -> Int, _ times: inout [Double], _ i: Int) -> Int {
            let start = now()
            let result = read()
            let ms = Double(now() - start) / 1e6
            if i >= 0 { times.append(ms) }
            return result
        }
        for i in -3..<iterations {
            if i.isMultiple(of: 2) {
                precondition(measure(before, &a, i) == measure(after, &b, i))
            } else {
                precondition(measure(after, &b, i) == measure(before, &a, i))
            }
        }
        print(name, "ms p50/p95", stats(a), "->", stats(b))
    }

    static func main() {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        for count in [100, 240] {
            FIXTURE
            let model = Library()
            model.rolls = rolls
            print(count, "rolls; 72 frames each")
            compare("settings repeat", { model.previousCount() }, { model.unexportedFrameCount })
            compare("first three spreads of each roll", {
                rolls.reduce(0) { n, roll in
                    n + previousPairs(roll.frames).prefix(3).reduce(0) { $0 + $1[0].index }
                }
            }, {
                rolls.reduce(0) { n, roll in
                    n + filmPairs(roll.frames).prefix(3).reduce(0) { $0 + $1[0].index }
                }
            })
            let live = Set(rolls.flatMap { $0.frames.flatMap { $0.exportedAssetIds } })
            compare("asset IDs, all live", {
                let ids = Set(rolls.flatMap { $0.frames.flatMap { $0.exportedAssetIds + $0.exportedPairAssetIds } })
                let request = Array(Set(Array(ids).filter { !$0.isEmpty }))
                precondition(request.count == live.count)
                return ids.subtracting(live).count
            }, {
                ExportAudit.scan(rolls) { ids in
                    let request = Array(ids)
                    precondition(request.count == live.count)
                    return live
                }.missing.count
            })
        }
    }
}
"""
    fragments = {
        "PAIRS": between(album, "func filmPairs(", "extension Roll"),
        "AUDIT": between(photo, "struct ExportAudit:", "enum PhotoExport"),
        "LIBRARY": between(app, "    var rolls: [Roll] = []", "    @ObservationIgnored private var exportAudit"),
        "ALBUM": between(app, "    var albumRolls:", "    var bodyHistory"),
        "PRINTS": between(app, "    private func printSaved", "    func reconcileExportedPrints"),
        "COUNTS": between(app, "    private var printTotals:", "    func libraryStorage("),
        "STATS": between(index, "    static let iterations", "    static func main()").replace("%.2f", "%.5f"),
        "FIXTURE": between(index, "            var rolls: [Roll]", "            let active = Roll").replace("var rolls:", "let rolls:"),
    }
    for marker, body in fragments.items():
        swift = swift.replace(marker, body)
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "AlbumBenchmark.swift"
        path.write_text(swift)
        binary = path.with_suffix("")
        subprocess.run(["swiftc", "-O", ROOT / "HalfCam/Models.swift", path, "-o", binary], check=True)
        subprocess.run([binary], check=True)


if __name__ == "__main__":
    main()
