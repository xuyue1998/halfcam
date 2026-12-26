import Foundation

// Host-only dependencies of Models.swift. See docs/CAMERA-PERFORMANCE-REVIEW.md.
func L(_ value: String) -> String { value }
struct FilmRecipe { let name: String }

@main
struct IndexReview {
    static let iterations = 30

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func stats(_ samples: [Double]) -> String {
        let s = samples.sorted()
        let p50 = (s[(s.count - 1) / 2] + s[s.count / 2]) / 2
        let p95 = s[Int(ceil(Double(s.count) * 0.95)) - 1]
        return String(format: "%.2f/%.2f", p50, p95)
    }

    static func main() throws {
        let fm = FileManager.default
        // Simulate the first changed snapshot after restore() or trim().
        // Only the encoder is cold. OS file caches and the process stay warm.
        let prewarm = CommandLine.arguments.contains("--prewarm")
        let coldEncoder = prewarm || CommandLine.arguments.contains("--cold-encoder")
        let cached = coldEncoder || CommandLine.arguments.contains("--cached")
        var index = LibraryIndexEncoder()
        let folder = fm.temporaryDirectory.appendingPathComponent("halfcam-index-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let primary = folder.appendingPathComponent("store.json")
        let backup = folder.appendingPathComponent("store.backup.json")
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        print("macOS synthetic libraries, warm cache, \(iterations) iterations, cached: \(cached), reset encoder: \(coldEncoder); excludes photos and camera hardware")
        let loadRoll = CommandLine.arguments.contains("--load-roll")
        // Time available before submitting the new roll. Zero models immediate
        // insertion, 465 ms the normal animation, 150 ms the historical control.
        let windowMS: Int
        if let option = CommandLine.arguments.firstIndex(of: "--window-ms") {
            guard option + 1 < CommandLine.arguments.count,
                  let value = Int(CommandLine.arguments[option + 1]), value >= 0 else {
                fatalError("--window-ms requires a nonnegative integer")
            }
            windowMS = value
        } else {
            windowMS = 150
        }
        if loadRoll { print("prewarm window: \(windowMS) ms") }
        for count in (loadRoll ? [100, 240] : [1, 24, 100, 240]) {
            var rolls: [Roll] = (0..<count).map { r in
                let frames: [Frame] = (1...72).map { i in
                    Frame(id: UUID(), index: i, shotAt: date,
                          fileName: String(format: "%03d.neg", i),
                          posFileName: String(format: "%03d_pos.jpg", i),
                          thumbFileName: String(format: "%03d_thm.jpg", i),
                          leakStrength: 0, leakAngle: 0, leakHue: 0, developed: true,
                          exported: true, exportedAssetIds: ["fixture-\(r)-\(i)"],
                          iso: 400, shutter: 0.008, lens: 0.7)
                }
                return Roll(id: UUID(), filmId: "portra_400", iso: 400, capacity: 72,
                            shotCount: 72, state: .ready, grain: .fine, leak: .off,
                            diffusion: .off, dateStamp: false, rollSeed: Int64(r + 1),
                            loadedAt: date, rewindAt: date, developedAt: date,
                            leaderConsumed: true, armed: false, frames: frames)
            }
            let active = Roll(id: UUID(), filmId: "portra_400", iso: 400, capacity: 36,
                              shotCount: 0, state: .shooting, grain: .fine, leak: .off,
                              diffusion: .off, dateStamp: false, rollSeed: 777,
                              loadedAt: date, rewindAt: nil, developedAt: nil,
                              leaderConsumed: true, armed: false, frames: [])
            rolls.append(active)
            var store = PersistStore(rolls: rolls, currentRollId: active.id, flashOn: false,
                                     soundOn: true, hapticOn: true, hasSeenHint: true)
            func encode() throws -> Data {
                let enc = JSONEncoder()
                enc.dateEncodingStrategy = .secondsSince1970
                enc.outputFormatting = [.sortedKeys]
                return try enc.encode(store)
            }
            if loadRoll {
                let expected = try encode()
                let loaded = store
                store.rolls.removeLast()
                store.currentRollId = nil
                let original = try encode()
                var cold = [Double](), prepared = [Double]()
                for i in -3..<iterations {
                    for warm in (i.isMultiple(of: 2) ? [false, true] : [true, false]) {
                        try original.write(to: primary, options: .atomic)
                        let writer = LibraryIndexWriter()
                        writer.restore(store, primary: original)
                        if warm { writer.prewarmForLoad() }
                        if windowMS > 0 { Thread.sleep(forTimeInterval: Double(windowMS) / 1000) }
                        let start = now()
                        let receipt = writer.submit(loaded, url: primary, backup: backup)
                        if let error = receipt.wait() { throw error }
                        let elapsed = Double(now() - start) / 1e6
                        let saved = try Data(contentsOf: primary)
                        let prior = try Data(contentsOf: backup)
                        precondition(saved == expected && prior == original)
                        if i >= 0 {
                            if warm { prepared.append(elapsed) } else { cold.append(elapsed) }
                        }
                    }
                }
                print("load roll after \(count) rolls, submit to receipt ms p50/p95 cold \(stats(cold)), prepared \(stats(prepared))")
                continue
            }
            var previous = try encode()
            try previous.write(to: primary, options: .atomic)
            var load = [Double](), encodeMs = [Double](), write = [Double](), persist = [Double]()
            var preparation = [Double]()
            for i in -3..<iterations {
                try autoreleasepool {
                    let t0 = now()
                    let dec = JSONDecoder()
                    dec.dateDecodingStrategy = .secondsSince1970
                    let restored = StoreReader.firstValid(PersistStore.self, urls: [primary, backup], decoder: dec)
                    precondition(restored?.url == primary && restored?.value.rolls.count == count + 1)
                    let t1 = now()
                    // Simulate a wind: one boolean changes, the entire index is persisted.
                    store.rolls[count].armed.toggle()
                    if coldEncoder { index = LibraryIndexEncoder() }
                    let start = now()
                    if prewarm {
                        // Only history is present before the new roll is loaded.
                        for offset in stride(from: 0, to: count, by: 4) {
                            try index.prewarm(store.rolls[offset..<min(offset + 4, count)])
                        }
                    }
                    let t2 = now()
                    if prewarm && i >= 0 { preparation.append(Double(t2 - start) / 1e6) }
                    let data = try cached ? index.encode(store) : encode()
                    precondition(data != previous)
                    let t3 = now()
                    try previous.write(to: backup, options: .atomic)
                    try data.write(to: primary, options: .atomic)
                    previous = data
                    let t4 = now()
                    if cached && (i == -3 || i == iterations - 1) {
                        let expected = try encode()
                        precondition(data == expected)
                    }
                    if i >= 0 {
                        load.append(Double(t1 - t0) / 1e6)
                        encodeMs.append(Double(t3 - t2) / 1e6)
                        write.append(Double(t4 - t3) / 1e6)
                        persist.append(Double(t4 - t2) / 1e6)
                    }
                }
            }
            if prewarm { print("prewarm ms p50/p95 \(stats(preparation))") }
            print("rolls \(count)+1, bytes \(previous.count), ms p50/p95 load \(stats(load)), encode \(stats(encodeMs)), write \(stats(write)), persist \(stats(persist))")
        }
    }
}
