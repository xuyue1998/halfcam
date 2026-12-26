"""Portable album and archive checks. No user keychain or photo library is accessed."""
from pathlib import Path
import shutil
import unittest

import test_release_quality
from test_release_quality import method, source

ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which("swift"), "Swift required")
class RollArchiveTests(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_archive_round_trip_and_damage(self):
        models = source("Models.swift")
        code = """
        import Foundation
        func L(_ key: String) -> String { key }
        enum AppConst { CAPACITIES }
        MODELS
        CRYPTO
        enum PhotoExport { static func hasJPEGEndMarker(_ url: URL) -> Bool { JPEG } }
        ARCHIVE
        CLOUD
        enum TestCloud {
            static var token: (any NSCoding)? = "first" as NSString
            static var container: URL?
        }
        // Foundation can ignore the test runner's TMPDIR on macOS.
        let fm = FileManager.default
        func testTemporaryDirectory() -> URL {
            guard let path = ProcessInfo.processInfo.environment["TMPDIR"], !path.isEmpty else {
                return FileManager.default.temporaryDirectory
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let root = testTemporaryDirectory().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        TestCloud.container = root
        let account = try CloudBackupFolder.identity()
        let documents = try CloudBackupFolder.documents(expectedAccount: account)
        assert(documents.lastPathComponent == "Documents")
        for other in ["second" as NSString, nil] {
            TestCloud.token = other
            do {
                _ = try CloudBackupFolder.documents(expectedAccount: account)
                fatalError("Account mismatch accepted")
            } catch {}
        }
        let photo = try Data(contentsOf: URL(fileURLWithPath: "SAMPLE"))
        try photo.write(to: root.appendingPathComponent("1.neg"))
        try photo.write(to: root.appendingPathComponent("1.jpg"))
        var frame = Frame(id: UUID(), index: 1, shotAt: Date(), fileName: "1.neg",
                          posFileName: "1.jpg", thumbFileName: "tiny", leakStrength: 0, leakAngle: 0, leakHue: 0,
                          developed: true, exported: true, exportedAssetIds: ["local"], exportedPairAssetIds: ["pair"])
        frame.shotUTCOffset = 3600
        frame.position = .init(latitude: -12.3, longitude: 45.6)
        var roll = Roll(id: UUID(), filmId: "kodak_portra_400", iso: 400, capacity: 12, shotCount: 1,
                        state: .ready, grain: .fine, leak: .off, diffusion: .off, dateStamp: true, rollSeed: 23,
                        loadedAt: Date(), rewindAt: nil, developedAt: Date(), leaderConsumed: true, armed: false, frames: [frame])
        let old = try JSONDecoder().decode(Roll.self, from: JSONEncoder().encode(roll))
        assert(old.albumName == nil && old.expressSeconds == nil)
        roll.expressSeconds = 1112
        roll.albumName = Roll.normalizedName("  京都 · 春 🌸   ")
        let output = root.appendingPathComponent("roll.halfcam")
        let stage = root.appendingPathComponent("restored")
        let password = "旅行-🌸-2026"
        try RollArchive.write(roll, folder: root, password: password, to: output)
        let encrypted = try Data(contentsOf: output)
        assert(encrypted.range(of: photo) == nil && encrypted.range(of: Data("京都".utf8)) == nil)
        let imported = try RollArchive.unpack(output, password: password, into: stage)
        assert(imported.id == roll.id && imported.albumName == "京都 · 春 🌸")
        assert(imported.expressSeconds == 1112)
        let f = imported.frames[0]
        assert(!f.exported && f.exportedPairAssetIds.isEmpty && f.exportedAssetIds.isEmpty)
        assert(f.position == frame.position)
        assert(f.shotUTCOffset == 3600 && f.thumbFileName == nil && f.id == frame.id)
        for name in [f.fileName, f.posFileName!] {
            let copy = try Data(contentsOf: stage.appendingPathComponent(name))
            assert(copy == photo)
        }
        try fm.removeItem(at: stage)
        func reject(_ data: Data, _ pass: String) throws {
            try data.write(to: output)
            do {
                _ = try RollArchive.unpack(output, password: pass, into: stage)
                fatalError("Invalid archive accepted")
            } catch { assert(!fm.fileExists(atPath: stage.path)) }
        }
        try reject(encrypted, "incorrect")
        try reject(encrypted.dropLast(1), password)
        try reject(encrypted + Data([0]), password)
        var changed = encrypted
        changed[encrypted.count - 100] ^= 1
        try reject(changed, password)
        let prefs = LibraryBackup.Preferences(sound: true, haptic: true, soft: false, ambient: true,
            strict: false, grid: true, macro: false, border: true, autoExport: false)
        var active = roll
        active.id = UUID(); active.state = .shooting; active.armed = true
        active.frames[0].id = UUID(); active.frames[0].developed = false; active.frames[0].posFileName = nil
        var processing = active
        processing.id = UUID(); processing.state = .developing; processing.armed = false
        processing.frames[0].id = UUID()
        let records = [roll, active, processing]
        for record in records {
            let dir = root.appendingPathComponent(record.id.uuidString)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            try photo.write(to: dir.appendingPathComponent("1.neg"))
            try photo.write(to: dir.appendingPathComponent("1.jpg"))
        }
        let snap = LibraryBackup.Snapshot(rolls: records, root: root, preferences: prefs)
        let file = root.appendingPathComponent("test.hcbackup")
        _ = try LibraryBackup.write(snap, password: password, destination: file, folderMode: false)
        let full = try LibraryBackup.stage(file, version: nil, password: password)
        assert(full.index.preferences == prefs && full.rolls.count == 3)
        assert(full.rolls[1].armed && full.rolls[2].state == .waiting)
        let plan = LibraryBackup.Plan(incoming: full.rolls, local: [roll], pending: [processing.id])
        assert(plan.duplicates == 2 && plan.accepted.first?.id == active.id)
        var occupied = active; occupied.id = UUID()
        assert(LibraryBackup.Plan(incoming: records, local: [occupied], pending: []).conflicts == 1)
        occupied.isTutorial = true
        assert(LibraryBackup.Plan(incoming: records, local: [occupied], pending: []).conflicts == 0)
        full.discard()
        func rejectLibrary(_ pass: String) {
            do { _ = try LibraryBackup.stage(file, version: nil, password: pass); fatalError("Accepted corrupt file") }
            catch {}
        }
        rejectLibrary("wrong password")
        var bytes = try Data(contentsOf: file)
        bytes[0] ^= 1; try bytes.write(to: file)
        rejectLibrary(password)
        let first = try LibraryBackup.write(snap, password: password, destination: root, folderMode: true)
        let same = try LibraryBackup.write(snap, password: password, destination: root, folderMode: true, previous: first)
        assert(same.name == first.name)
        var renamed = roll; renamed.albumName = "New"
        let updated = LibraryBackup.Snapshot(rolls: [renamed, active, processing], root: root, preferences: prefs)
        let unchangedCount = try LibraryBackup.pendingRolls(records, since: first)
        let changedCount = try LibraryBackup.pendingRolls(updated.rolls, since: first)
        assert(unchangedCount == 0 && changedCount == 1)
        let second = try LibraryBackup.write(updated, password: password, destination: root, folderMode: true, previous: first)
        assert(second.items[0] != first.items[0] && second.items.dropFirst() == first.items.dropFirst())
        let dir = root.appendingPathComponent(LibraryBackup.subdirectory)
        let history = try LibraryBackup.history(in: dir)
        assert(history.count == 2)
        let placeholder = dir.appendingPathComponent(".HC-100-abcdef01.hcindex.icloud")
        try Data().write(to: placeholder)
        let remote = try LibraryBackup.history(in: root)
        assert(remote.contains("HC-100-abcdef01.hcindex"))
        try fm.removeItem(at: placeholder)
        let prior = try LibraryBackup.stage(root, version: first.name, password: password)
        assert(prior.rolls[0].albumName == roll.albumName)
        prior.discard()
        try fm.removeItem(at: dir.appendingPathComponent(second.items[1].object.uuidString + ".hcpart"))
        do { _ = try LibraryBackup.stage(dir, version: second.name, password: password); fatalError("Missing part accepted") }
        catch {}
        var empty = active
        empty.frames = []; empty.shotCount = 0
        var rewind = active
        rewind.capacity = 1; rewind.state = .needsRewind
        var waiting = processing
        waiting.state = .waiting; waiting.developReadyAt = Date(timeIntervalSince1970: 2000000000)
        for current in [empty, rewind] {
            let edge = LibraryBackup.Snapshot(rolls: [current, waiting], root: root, preferences: prefs)
            let url = root.appendingPathComponent(UUID().uuidString)
            _ = try LibraryBackup.write(edge, password: password, destination: url, folderMode: false)
            let result = try LibraryBackup.stage(url, version: nil, password: password)
            assert(result.rolls[0].state == current.state && result.rolls[0].shotCount == current.shotCount)
            assert(result.rolls[1].developReadyAt == waiting.developReadyAt)
            result.discard()
        }
        let before = try fm.contentsOfDirectory(atPath: dir.path).sorted()
        try fm.removeItem(at: root.appendingPathComponent(active.id.uuidString).appendingPathComponent("1.neg"))
        do {
            _ = try LibraryBackup.write(snap, password: password, destination: root, folderMode: true)
            fatalError("Partial backup published")
        } catch {}
        let after = try fm.contentsOfDirectory(atPath: dir.path).sorted()
        assert(before == after)
        // A valid-size object with one damaged byte must never be reused.
        let repairRoot = root.appendingPathComponent("repair")
        let single = LibraryBackup.Snapshot(rolls: [roll], root: root, preferences: prefs)
        let originalIndex = try LibraryBackup.write(single, password: password, destination: repairRoot, folderMode: true)
        let folder = repairRoot.appendingPathComponent(LibraryBackup.subdirectory)
        let part = folder.appendingPathComponent(originalIndex.items[0].object.uuidString + ".hcpart")
        var corrupted = try Data(contentsOf: part)
        corrupted[100] ^= 1
        try corrupted.write(to: part)
        let fixed = try LibraryBackup.write(single, password: password, destination: repairRoot, folderMode: true, previous: originalIndex)
        assert(fixed.name != originalIndex.name && fixed.items[0].object != originalIndex.items[0].object)
        let verified = try LibraryBackup.stage(repairRoot, version: fixed.name, password: password)
        verified.discard()
        let manifest = folder.appendingPathComponent(fixed.name)
        var badManifest = try Data(contentsOf: manifest)
        badManifest[0] ^= 1
        try badManifest.write(to: manifest)
        let rebuilt = try LibraryBackup.write(single, password: password, destination: repairRoot, folderMode: true, previous: fixed)
        assert(rebuilt.name != fixed.name)
        let repaired = try LibraryBackup.stage(repairRoot, version: rebuilt.name, password: password)
        repaired.discard()

        var five = active
        five.frames = (1...5).map { i in
            var f = active.frames[0]; f.id = UUID(); f.index = i; f.fileName = "local-\\(i).neg"; return f
        }
        five.shotCount = 5
        var ten = five
        for i in 6...10 {
            var f = active.frames[0]; f.id = UUID(); f.index = i; f.fileName = "source-\\(i).neg"
            ten.frames.append(f)
        }
        ten.shotCount = 10
        func compare(_ src: Roll, _ dst: Roll) -> LibraryBackup.Plan {
            LibraryBackup.Plan(incoming: [src], local: [dst], pending: [])
        }
        var pending = active
        var firstMX = active.frames[0]
        firstMX.id = UUID(); firstMX.index = 2; firstMX.fileName = "first.neg"
        pending.pendingExposure = firstMX
        try photo.write(to: root.appendingPathComponent("first.neg"))
        let unfinished = root.appendingPathComponent("pending.halfcam")
        try RollArchive.write(pending, folder: root, password: password, to: unfinished, library: true)
        let resumed = try RollArchive.unpack(unfinished, password: password, into: stage, library: true)
        assert(resumed.pendingExposure?.id == firstMX.id && resumed.canShoot && !resumed.canWind)
        assert(resumed.shotCount == 1 && !resumed.allowsEarlyUnload(strict: false))
        let originalMX = try Data(contentsOf: stage.appendingPathComponent(resumed.pendingExposure!.fileName))
        assert(originalMX == photo && compare(resumed, active).accepted.count == 1)
        try fm.removeItem(at: stage)
        var mx = pending
        firstMX.secondExposure = Frame.Exposure(id: UUID(), fileName: "second.neg", shotAt: Date(),
                                                 iso: 200, shutter: 0.01, lens: 24)
        mx.frames.append(firstMX); mx.finishFrame()
        assert(compare(mx, resumed).extraFrames == 1 && compare(resumed, mx).accepted.isEmpty)
        var mergeMX = LibraryBackup.Journal()
        let joined = mergeMX.merge(mx, into: resumed)
        assert(joined.frames[1].fileName == resumed.pendingExposure!.fileName && mergeMX.links.count == 1)
        assert(mergeMX.links[0].source == "second.neg")
        var singleMX = mx; singleMX.frames[1].secondExposure = nil
        assert(compare(mx, singleMX).diverged == 1)
        try photo.write(to: root.appendingPathComponent("second.neg"))
        mx.state = .ready
        for i in mx.frames.indices { mx.frames[i].developed = true; mx.frames[i].posFileName = "1.jpg" }
        let doubleArchive = root.appendingPathComponent("double.halfcam")
        try RollArchive.write(mx, folder: root, password: password, to: doubleArchive)
        let restoredMX = try RollArchive.unpack(doubleArchive, password: password, into: stage)
        let secondFile = restoredMX.frames[1].secondExposure!
        assert(secondFile.id == firstMX.secondExposure!.id && secondFile.iso == 200)
        let secondBytes = try Data(contentsOf: stage.appendingPathComponent(secondFile.fileName))
        assert(secondBytes == photo)
        try fm.removeItem(at: stage)
        let delta = compare(ten, five)
        assert(delta.extraFrames == 5 && delta.accepted.count == 1 && delta.updates.contains(five.id))
        assert(compare(five, ten).duplicates == 1 && compare(ten, ten).duplicates == 1)
        var fork = ten; fork.frames[2].id = UUID()
        assert(compare(fork, five).diverged == 1 && compare(fork, five).accepted.isEmpty)
        let incomingDir = root.appendingPathComponent("incoming")
        let library = root.appendingPathComponent("library")
        let localDir = library.appendingPathComponent(five.id.uuidString)
        let inputDir = incomingDir.appendingPathComponent(five.id.uuidString)
        try fm.createDirectory(at: localDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: inputDir, withIntermediateDirectories: true)
        for f in five.frames { try photo.write(to: localDir.appendingPathComponent(f.fileName)) }
        for f in ten.frames { try photo.write(to: inputDir.appendingPathComponent(f.fileName)) }
        var journal = LibraryBackup.Journal()
        let combined = journal.merge(ten, into: five)
        assert(combined.frames.count == 10 && journal.links.count == 5)
        try journal.install(from: incomingDir, to: library)
        try journal.cleanup(in: library, keeping: [combined])
        for f in combined.frames {
            let data = try Data(contentsOf: localDir.appendingPathComponent(f.fileName))
            assert(data == photo)
        }
        try journal.cleanup(in: library, keeping: [five])
        let remaining = try fm.contentsOfDirectory(atPath: localDir.path)
        assert(remaining.count == 5)
        // Simulate an older sealed negative on a different device. Only the key
        // provider is replaced, never the production sealing/opening methods.
        let legacy = root.appendingPathComponent("legacy.halfcam")
        let sealed = FrameCrypto.seal(photo)!
        try sealed.write(to: root.appendingPathComponent("1.neg"))
        try RollArchive.write(roll, folder: root, password: password, to: legacy)
        FrameCrypto.deviceKey = SymmetricKey(size: .bits256)
        assert(FrameCrypto.open(sealed) == nil)
        let restored = try RollArchive.unpack(legacy, password: password, into: stage)
        let negative = try Data(contentsOf: stage.appendingPathComponent(restored.frames[0].fileName))
        assert(FrameCrypto.open(negative) == photo)
        print("archive passed")
        """
        # Stub the account and container providers only. No personal iCloud access.
        service = source("Album/BackupService.swift")
        cloud = service[service.index("enum CloudBackupFolder"):service.index("@Observable @MainActor")]
        cloud = cloud.replace("FileManager.default.ubiquityIdentityToken", "TestCloud.token")
        cloud = cloud.replace("manager.ubiquityIdentityToken", "TestCloud.token")
        cloud = cloud.replace("manager.url(forUbiquityContainerIdentifier: identifier)", "TestCloud.container")
        code = code.replace("CLOUD", cloud)
        code = code.replace("CAPACITIES", next(line for line in models.splitlines() if "static let capacities =" in line))
        code = code.replace("MODELS", models[models.index("enum RollState:"):models.index("enum FocusStop:")])
        crypto = source("Film/FrameCrypto.swift").split("    private static func key(")[0] + """
            static var deviceKey = SymmetricKey(size: .bits256)
            private static func key(createIfMissing: Bool) -> SymmetricKey? { deviceKey }
        }
        """
        code = code.replace("CRYPTO", crypto).replace("JPEG }", method(source("Album/PhotoExport.swift"), "hasJPEGEndMarker") + " }")
        # Put intermediate backup parts on the same test volume as the fixture.
        backup = source("Album/LibraryBackup.swift").replace("manager.temporaryDirectory", "testTemporaryDirectory()")
        code = code.replace("ARCHIVE", source("Album/RollArchive.swift") + "\n" + backup).replace(
            "SAMPLE", str(ROOT / "docs/releases/1.1.0-membership.jpg"))
        self.assertIn("archive passed", self.swift(code))

    def test_filter_combination_month_boundary_and_sort(self):
        tools = source("Album/AlbumTools.swift")
        code = """
        import Foundation
        func L(_ key: String) -> String { key }
        enum FilmGroup: String { case color, bw; var title: String { rawValue } }
        struct FilmRecipe {
            let id: String, name: String, group: FilmGroup, papers: [String]
        }
        enum PaperCatalog { static func name(_ id: String) -> String { id.capitalized } }
        struct FilmCatalog {
            static func recipe(id: String) -> FilmRecipe {
                FilmRecipe(id: id, name: id, group: id == "mono" ? .bw : .color,
                           papers: id == "slide" ? [] : ["premier","endura"])
            }
        }
        struct Frame { let id = UUID(); let shotAt: Date; let imprintZone: TimeZone }
        struct ContactNotes {
            let marked: Set<Int> = [1]
            static func load(_ roll: Roll) -> Self { Self() }
        }
        struct Roll {
            var albumName: String? = nil
            let filmId: String
            let frames: [Frame]
            var developedAt: Date?
            let loadedAt = Date()
            var paperId = ""
            let iso = 400
            PROOF_INFO
        }
        FILTERS
        let midnight = Date(timeIntervalSince1970: 0)
        let early = Frame(shotAt: midnight, imprintZone: TimeZone(secondsFromGMT: -28800)!)
        let late = Frame(shotAt: midnight.addingTimeInterval(4000), imprintZone: TimeZone(secondsFromGMT: 28800)!)
        let films = [Roll(filmId:"mono", frames:[early], developedAt:late.shotAt),
                     Roll(filmId:"color", frames:[late], developedAt:midnight)]
        var q = AlbumQuery()
        func ids(_ order: AlbumQuery.Order) -> [String] {
            q.apply(films, order: order) { $0.filmId == "mono" }.map { $0.filmId }
        }
        assert(ids(.developed) == ["mono","color"] && ids(.shot) == ["color","mono"])
        assert(ids(.shotAscending) == ids(.developed) && ids(.developedAscending) == ids(.shot))
        q.search = " MoNO "
        assert(ids(.shot) == ["mono"])
        var named = films[1]
        named.albumName = "East Lake"
        q.search = "lake"
        assert(q.count([named, films[0]]) { _ in false } == 1)
        q.search = ""
        q.group = .bw; q.stock = "mono"; q.month = 196912; q.status = .remaining
        assert(ids(.shot) == ["mono"])
        assert(q.summary == "1969.12 · bw · mono · 未全部导出")
        assert(q.count(films) { $0.filmId == "mono" } == 1)
        assert(q.apply(films, order: .developed, alreadyNewestFirst: true) {
            $0.filmId == "mono"
        }.map { $0.filmId } == ids(.developed))
        q.status = .saved
        assert(ids(.shot).isEmpty)
        q = AlbumQuery(month: 197001, status: .saved)
        assert(ids(.shot) == ["color"])
        let crossing = Roll(filmId:"color", frames:[early, late], developedAt:late.shotAt)
        assert(q.hits(crossing) == [late.id])
        assert(q.count([crossing]) { _ in false } == 1)
        assert(q.totals([crossing]) { _ in false } == (1, 1))
        assert(AlbumQuery().totals([crossing]) { _ in false } == (1, 2))
        q.markedOnly = true
        q.clippedOnly = true
        q.clipIDs = [early.id]
        assert(q.count([crossing]) { _ in false } == 0)
        assert(q.totals([crossing]) { _ in false } == (0, 0))
        q.clipIDs.insert(late.id)
        assert(q.hits(crossing) == [late.id])
        q.month = 0
        let day = Calendar.current.date(from: DateComponents(year: 1970, month: 1, day: 1))!
        q.dates = day...day
        assert(q.hits(crossing) == [late.id])
        var premier = films[1]
        premier.paperId = "premier"
        var endura = films[1]
        endura.paperId = "endura"
        assert(premier.albumSubtitle == "Premier · ISO 400")
        premier.albumName = "Custom"
        assert(premier.albumSubtitle == "color · Premier")
        assert(films[1].printStock == "未记录")
        var invalid = endura
        invalid.paperId = "obsolete"
        assert(invalid.printStock == "未记录")
        assert(Roll(filmId:"slide", frames:[]).printStock == "反转片直扫")
        q = AlbumQuery(stock: "color", paper: "premier")
        let sameStock = [premier, endura, films[1]]
        assert(q.apply(sameStock, order: .shot) { _ in false }.map { $0.recordedPaper } == ["premier"])
        q.paper = ""
        assert(q.apply(sameStock, order: .shot) { _ in false }.map { $0.recordedPaper } == [""])
        q.paper = nil
        assert(q.apply(sameStock, order: .shot) { _ in false }.count == 3)
        print("filters passed")
        """.replace("FILTERS", tools[tools.index("extension Roll"):tools.index("struct AlbumFilterPanel")])
        code = code.replace("PROOF_INFO", tools[tools.index("var stockRecipe:"):tools.index("var titleFont:")])
        self.assertIn("filters passed", self.swift(code))
