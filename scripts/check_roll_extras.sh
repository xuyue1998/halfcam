#!/bin/bash
# macOS regression for the app models, encrypted archives and print layout.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/HalfCamExtras.XXXXXX")
trap 'rm -rf "$work"' EXIT
{
    echo 'import Foundation
import CoreGraphics
func L(_ key: String) -> String { key }
enum PhotoExport {'
    sed -n '/^    static func hasJPEGEndMarker(/,/^    }$/p' HalfCam/Album/PhotoExport.swift
    echo '}'
    sed -n '/^struct ContactPage:/,/^}$/p' HalfCam/Album/ContactSheet.swift
    sed -n '/^struct ContactNotes:/,/^}$/p' HalfCam/Album/ContactPrint.swift
    sed -n '/^func filmPairs(/,/^}$/p' HalfCam/Album/AlbumView.swift
    sed -n '/^extension Roll {$/,/^}$/p' HalfCam/Album/AlbumView.swift
    cat <<'SWIFT'
precondition(AppConst.allowedCapacities(.free) == [12] && AppConst.monthlyLimit(.free) == 3)
precondition(AppConst.allowedCapacities(.yearly) == [12,24,36] && AppConst.monthlyLimit(.yearly) == 9)
precondition(AppConst.allowedCapacities(.lifetime) == AppConst.capacities && AppConst.monthlyLimit(.lifetime) == nil)
precondition(ContactPage.pages(count: 75).isEmpty)
for count in 1...74 {
    for page in ContactPage.pages(count: count) {
        var tape = ContactNotes(shift: -64, lift: 12, angle: 5)
        precondition(tape.tapeRect(page) == CGRect(x: 762, y: page.height - 184, width: 576, height: 137))
        for angle: CGFloat in [-90, -65, -15, 0, 15, 65, 90] {
            tape.angle = angle
            for x in [CGFloat.zero, ContactPage.width] {
                for y in [CGFloat.zero, page.height] {
                    tape.placeTape(at: CGPoint(x: x, y: y), on: page)
                    let box = tape.tapeRect(page)
                    let bounds = box.offsetBy(dx: -box.midX, dy: -box.midY)
                        .applying(CGAffineTransform(rotationAngle: angle * .pi / 180))
                        .offsetBy(dx: box.midX, dy: box.midY)
                    precondition(bounds.minX >= 11 && bounds.maxX <= ContactPage.width - 11)
                    precondition(bounds.minY >= 11 && bounds.maxY <= page.height - 11)
                }
            }
        }
    }
}
let draws = (0..<100).map(Roll.tail(for:))
precondition([0,1,2].map { n in draws.filter { $0 == n }.count } == [70,20,10])
let decoder = JSONDecoder(), encoder = JSONEncoder()
var preferences = PersistStore(rolls: [], currentRollId: nil, flashOn: false, soundOn: true,
                              hapticOn: true, hasSeenHint: true)
precondition(preferences.prefersProRAW)
preferences.proRAW = false
let oldSettings = try decoder.decode(PersistStore.self, from: encoder.encode(preferences))
precondition(oldSettings.prefersProRAW)
preferences.proRAWDefaultOn = true
let savedSettings = try decoder.decode(PersistStore.self, from: encoder.encode(preferences))
precondition(!savedSettings.prefersProRAW)
precondition(Frame.CaptureFormat.delivered(Data([255,216]), isRaw: false) == .jpeg)
precondition(Frame.CaptureFormat.delivered(Data("0000ftypheic".utf8), isRaw: false) == .heic)
precondition(Frame.CaptureFormat.delivered(Data([73,73,42,0]), isRaw: true) == .proRAW)
for cap in AppConst.capacities {
    var roll = Roll(id: UUID(), filmId: "test", iso: 200, capacity: cap, shotCount: 0,
                    state: .shooting, grain: .medium, leak: .off, diffusion: .off, dateStamp: false,
                    rollSeed: 1, loadedAt: Date(), rewindAt: nil, developedAt: nil,
                    leaderConsumed: true, armed: false, frames: [])
    var tapeRoll = roll
    var tape = ContactNotes(name: "Tape", shift: 64, lift: -12, angle: -5)
    tapeRoll.contactNotes = try encoder.encode(tape)
    precondition(ContactNotes.load(tapeRoll) == tape)
    let spread = ContactPage.pages(count: 37)
    tape.angle = 77
    tape.placeTape(at: CGPoint(x: 320, y: spread[0].height/2), on: spread[0])
    tapeRoll.contactNotes = try encoder.encode(tape)
    let restored = ContactNotes.load(tapeRoll)
    precondition(restored == tape && restored.tapeRect(spread[1]).midY == spread[1].height/2)
    var old = try JSONSerialization.jsonObject(with: encoder.encode(roll)) as! [String: Any]
    old["tailFrames"] = nil
    old["labelInk"] = nil
    let legacy = try decoder.decode(Roll.self, from: JSONSerialization.data(withJSONObject: old))
    precondition(legacy.frameLimit == cap && legacy.labelInk.isEmpty)
    old["tailFrames"] = 3
    precondition((try? decoder.decode(Roll.self, from: JSONSerialization.data(withJSONObject: old))) == nil)
    old["tailFrames"] = 1
    old["isTutorial"] = true
    precondition((try? decoder.decode(Roll.self, from: JSONSerialization.data(withJSONObject: old))) == nil)
    old["isTutorial"] = false
    old["labelInk"] = ["AA=="]
    precondition((try? decoder.decode(Roll.self, from: JSONSerialization.data(withJSONObject: old))) == nil)
    roll.tailFrames = 2
    roll.labelInk = [Data([0,0,255,255])]
    roll.albumName = Roll.normalizedName("  A\nB ")
    for i in 1...(cap + 2) {
        precondition(roll.canWind && roll.canRewind == (i > cap))
        precondition(roll.canTryAnotherFrame == (i > cap))
        precondition(roll.extraShots == max(0, i - 1 - cap))
        roll.armed = true
        precondition(!roll.canTryAnotherFrame)
        precondition(roll.canShoot && !roll.allowsEarlyUnload(strict: true))
        var frame = Frame(id: UUID(), index: i, shotAt: Date(), fileName: "x.neg",
                          posFileName: nil, leakStrength: 0, leakAngle: 0, leakHue: 0, developed: false)
        if i == 1 {
            let legacyFrame = try decoder.decode(Frame.self, from: encoder.encode(frame))
            precondition(legacyFrame.captureFormat == nil)
            frame.captureFormat = .proRAW
            frame.secondExposure = Frame.Exposure(id: UUID(), fileName: "x.neg", shotAt: frame.shotAt,
                iso: nil, shutter: nil, lens: nil, captureFormat: .heic)
        }
        if i > cap {
            precondition(roll.counter == "+\(i-cap)" && roll.canRewind)
            roll.pendingExposure = frame
            precondition(!roll.canRewind && roll.canShoot)
            let pending = try RollArchive.portable(roll, library: true)
            precondition(pending.pendingExposure?.id == frame.id)
        }
        roll.frames.append(frame)
        roll.finishFrame()
        if i >= cap {
            precondition(roll.canRewind && roll.progress == 1)
            var exact = roll
            exact.tailFrames = i - cap
            exact.finishFrame()
            precondition(exact.isFull && exact.canRewind && !exact.canWind)
            precondition(!exact.canTryAnotherFrame && exact.extraShots == i - cap)
            var ready = roll
            ready.state = .ready
            for j in ready.frames.indices {
                ready.frames[j].developed = true
                ready.frames[j].posFileName = "p.jpg"
            }
            let restored = try decoder.decode(Roll.self, from: encoder.encode(RollArchive.portable(ready)))
            precondition(restored.frames[0].captureFormat == .proRAW)
            precondition(restored.frames[0].secondExposure?.captureFormat == .heic)
            precondition(restored.id == roll.id && restored.tailFrames == 2 && restored.albumName == "A B")
            precondition(restored.labelInk == roll.labelInk && restored.frames.count == i)
            if i == 74 {
                var timed = ready
                timed.frames[0].shotAt = Date(timeIntervalSince1970: 0)
                timed.frames[i-1].shotAt = Date(timeIntervalSince1970: 60)
                timed.frames[i-1].secondExposure = Frame.Exposure(id: UUID(), fileName: "mx.neg",
                    shotAt: Date(timeIntervalSince1970: 86400), iso: nil, shutter: nil, lens: nil)
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = TimeZone(secondsFromGMT: 0)!
                precondition(timed.shootingRange(locale: .current, calendar: utc) == "1970.01.01 – 1970.01.02")
                let root = URL(fileURLWithPath: CommandLine.arguments[1])
                let folder = root.appendingPathComponent(ready.id.uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let sample = try Data(contentsOf: URL(fileURLWithPath: "docs/mark-ii/stocks/cine2.jpg"))
                for file in ["x.neg", "p.jpg"] { try sample.write(to: folder.appendingPathComponent(file)) }
                let archive = root.appendingPathComponent("roll")
                try RollArchive.write(ready, folder: folder, password: "sample", to: archive)
                let copy = try RollArchive.unpack(archive, password: "sample", into: root.appendingPathComponent("copy"))
                precondition(copy == restored)
                let prefs = LibraryBackup.Preferences(sound: true, haptic: true, soft: false, ambient: false,
                    strict: true, grid: false, macro: false, border: false, autoExport: false)
                let snapshot = LibraryBackup.Snapshot(rolls: [ready], root: root, preferences: prefs)
                let file = root.appendingPathComponent("library")
                _ = try LibraryBackup.write(snapshot, password: "sample", destination: file, folderMode: false)
                let staged = try LibraryBackup.stage(file, version: nil, password: "sample")
                defer { staged.discard() }
                precondition(staged.rolls == [restored])
            }
            precondition(filmPairs(restored.frames).last?.count == (i % 2 == 1 ? 1 : 2))
            precondition(ContactPage.pages(count: i).flatMap(\.slots) == Array(0..<i))
        }
    }
    precondition(!roll.canShoot && !roll.canWind && roll.state == .needsRewind)
}
let suite = "HC.tests." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
var history = BodyHistory(defaults: defaults)
let serials = MembershipTier.allCases.map(history.serial)
precondition(Set(serials).count == 3)
history.record(.free)
history.record(.yearly)
history.record(.yearly)
history.polish(.yearly)
let saved = BodyHistory(defaults: defaults)
precondition(MembershipTier.allCases.map(saved.serial) == serials)
precondition(saved.total == 3 && saved.wear(.free) == 1 && saved.wear(.yearly) == 0)
// Legacy counts retain the same serial, service baseline and shutter total.
defaults.set(["free": 2436, "service.free": 2400, "yearly": 4500], forKey: "halfcam.shutters")
var usage = BodyHistory(defaults: defaults)
precondition(usage.finish(.free).level == 0 && usage.finish(.yearly).level > 0)
precondition(CameraUse.allCases.allSatisfy { usage.finish(.yearly, $0).level == 0 })
for i in 37...200 {
    usage.record(.free)
    usage.touch(.advance, on: .free)
    if i == 37 { precondition(usage.finish(.free).level > 0) }
}
for action in CameraUse.allCases {
    for _ in 0..<40 { usage.touch(action, on: .free) }
    precondition(usage.finish(.free, action).level > 0)
    precondition(usage.finish(.yearly, action).level == 0)
}
var loaded = BodyHistory(defaults: defaults)
precondition(usage.finish(.free, .advance) == loaded.finish(.free, .advance))
precondition(loaded.finish(.free, .mode).level != loaded.finish(.free, .mx).level)
let oldTotal = loaded.total
loaded.polish(.free)
let polished = BodyHistory(defaults: defaults)
precondition(polished.total == oldTotal && polished.serial(.free) == serials[0])
precondition(polished.finish(.free).level == 0 && polished.finish(.yearly) == usage.finish(.yearly))
precondition(CameraUse.allCases.allSatisfy { polished.finish(.free, $0).level == 0 })
for step in 37...10000 {
    precondition(FinishWear.depth(step) > FinishWear.depth(step - 1) && FinishWear.depth(step) <= 1)
}
let epoch = Date(timeIntervalSince1970: 1761700000)
var details = BodyHistory(defaults: defaults)
precondition(details.firstShot(.yearly) == nil)
details.record(.yearly, at: epoch)
precondition(details.firstShot(.yearly) == nil)
details.record(.lifetime, at: epoch)
details.record(.lifetime, completedMX: true)
precondition(details.firstShot(.lifetime) == epoch && details.doubles(.lifetime) == 1)
precondition(FinishWear.sector(-.pi/4) == 7 && FinishWear.sector(2 * .pi) == 0)
precondition(FinishWear.sector(.pi/4) == 1 && FinishWear.sector(.pi) == 4)
for _ in 0..<200 {
    details.record(.lifetime)
    details.advance(.lifetime, sector: 1)
}
details.advance(.lifetime, sector: nil)
details.dragEV(.lifetime, upward: true)
let contact = BodyHistory(defaults: defaults)
let pristine = contact.factoryPreview
precondition(pristine.serial(.lifetime) == contact.serial(.lifetime))
precondition(pristine.finish(.lifetime, .advance).contacts.isEmpty)
precondition(pristine.shutterFinish(.lifetime).level == 0 && pristine.shutterFinish(.lifetime).drag == 0)
precondition(BodyHistory(defaults: defaults).shots(.lifetime) == contact.shots(.lifetime))
let disc = contact.finish(.lifetime, .advance)
precondition(disc.contacts.count == 8 && disc.contacts[1] == 200 && contact.advances(.lifetime) == 201)
precondition(disc.pressure(at: .pi/4, fallback: 0.5) > disc.pressure(at: -.pi/4, fallback: 0.5))
precondition(contact.shutterFinish(.lifetime).drag > 0 && contact.shutterFinish(.yearly).drag == 0)
details.polish(.lifetime)
details.record(.lifetime)
details.advance(.lifetime, sector: 3)
let finalHistory = BodyHistory(defaults: defaults)
precondition(finalHistory.advances(.lifetime) == 202 && finalHistory.wear(.lifetime) == 1)
precondition(finalHistory.doubles(.lifetime) == 1 && finalHistory.firstShot(.lifetime) == epoch)
precondition(finalHistory.serviced(.lifetime) && finalHistory.shutterFinish(.lifetime).drag == 0)
precondition(finalHistory.finish(.lifetime, .advance).contacts.isEmpty)
let totalsBefore = defaults.dictionary(forKey: "halfcam.shutters") as! [String: Int]
for _ in 0..<20 {
    for body in MembershipTier.allCases {
        let preview = finalHistory.factoryPreview
        precondition(preview.serial(body) == finalHistory.serial(body))
        precondition(preview.finish(body).level == 0)
        precondition(CameraUse.allCases.allSatisfy { preview.finish(body, $0).level == 0 })
    }
}
precondition((defaults.dictionary(forKey: "halfcam.shutters") as! [String: Int]) == totalsBefore)
for _ in 0..<36 { details.record(.lifetime) }
details.dragEV(.lifetime, upward: false)
precondition(details.shutterFinish(.lifetime).drag < 0 && details.wear(.lifetime) == 37)
let previous = details
details.polish(.lifetime)
let twice = BodyHistory(defaults: defaults)
precondition(twice.wear(.lifetime) == 0 && twice.shutterFinish(.lifetime).drag == 0)
precondition(twice.firstShot(.lifetime) == epoch && twice.doubles(.lifetime) == 1)
precondition(twice.advances(.lifetime) == 202 && twice.total == previous.total)
precondition(twice.serial(.lifetime) == previous.serial(.lifetime))
precondition(twice.finish(.yearly) == previous.finish(.yearly) && twice.finish(.free) == previous.finish(.free))
// Separate defaults domains model independent installations. Replay, reorder,
// disconnect and rejoin without relying on a signed-in simulator.
func checkBodySync() throws {
    let names = (0..<3).map { _ in "HC.wear." + UUID().uuidString }
    let domains = names.map { UserDefaults(suiteName: $0)! }
    defer { for (name, domain) in zip(names, domains) { domain.removePersistentDomain(forName: name) } }
    var a = BodyHistory(defaults: domains[0])
    var b = BodyHistory(defaults: domains[1])
    var c = BodyHistory(defaults: domains[2])
    let originalB = b.serial(.free)
    let early = Date(timeIntervalSince1970: 1_600_000_000)
    let late = early.addingTimeInterval(3600)
    a.record(.free, at: late)
    b.record(.free, at: early, completedMX: true)
    a.record(.yearly, at: late)
    for _ in 0..<60 {
        a.advance(.free, sector: 7)
        a.record(.free)
        b.advance(.free, sector: 2)
        b.record(.free)
    }
    a.dragEV(.free, upward: true)
    b.dragEV(.free, upward: false)
    a.join(at: early)
    b.join(at: late)
    let ra = a.contribution, rb = b.contribution
    let bytes = try JSONEncoder().encode(ra)
    precondition(BodyContribution.decode(bytes, key: ra.key) == ra)
    precondition(BodyContribution.decode(bytes, key: rb.key) == nil)
    precondition(BodyContribution.decode(Data(repeating: 1, count: 9000), key: ra.key) == nil)
    var invalid = rb.values
    invalid["service.free"] = 10000
    precondition(!BodyContribution(series: rb.series, values: invalid).valid)
    a.merge([rb, rb]); b.merge([ra, ra])
    precondition(a.serial(.free) == b.serial(.free) && b.serial(.free) != originalB)
    precondition(a.shots(.free) == 122 && a.firstShot(.free) == early && a.doubles(.free) == 1)
    precondition(a.shutterFinish(.free).drag == 0 && a.advances(.free) == 120)
    precondition(a.finish(.free, .advance) == b.finish(.free, .advance))
    precondition(a.finish(.free, .advance).contacts == [0,0,60,0,0,0,0,60])
    precondition(a.factoryPreview.total == 0 && a.contribution == ra && b.contribution == rb)
    let beforeClean = a.contribution
    let beforeWear = a.wear(.free)
    let beforeOxide = a.finish(.free, now: early.addingTimeInterval(86400 * 365)).oxidation
    precondition(beforeOxide > a.finish(.free, now: early).oxidation)
    precondition(a.finish(.free).dust > 0)
    a.clean(.free)
    precondition(a.wear(.free) == beforeWear && a.finish(.free).dust == 0)
    precondition(a.finish(.free, now: early.addingTimeInterval(86400 * 365)).oxidation == beforeOxide)
    b.merge([a.contribution, beforeClean])
    precondition(b.finish(.free).dust == 0 && b.advances(.free) == 120)
    a.polish(.free)
    b.record(.free)
    b.advance(.free, sector: 2)
    b.touch(.mx, on: .free)
    let stale = b.contribution
    a.merge([stale, rb])
    precondition(a.wear(.free) == 0 && a.shots(.free) == 123 && a.advances(.free) == 121)
    for _ in 0..<100 { a.record(.free); a.advance(.free, sector: 3) }
    b.merge([a.contribution, ra])
    precondition(b.wear(.free) == 100 && b.advances(.free) == 221 && b.shots(.yearly) == 1)
    precondition(b.finish(.free, .advance).contacts == [0,0,0,100,0,0,0,0])
    b.record(.free)
    a.merge([b.contribution, stale])
    precondition(a.wear(.free) == 101 && a.total == b.total && a.shots(.free) == 224)
    c.join(at: late.addingTimeInterval(1))
    c.merge([a.contribution, b.contribution])
    precondition(c.total == a.total && c.wear(.free) == 101 && c.advances(.free) == 221)
    c.polish(.free)
    a.merge([c.contribution]); b.merge([c.contribution])
    precondition(a.wear(.free) == 0 && b.wear(.free) == 0)
    b.detach()
    precondition(b.serial(.free) == originalB && b.shots(.free) == 63)
    var again = BodyHistory(defaults: domains[1])
    again.merge([a.contribution, c.contribution])
    precondition(again.total == a.total && again.wear(.free) == 0 && again.firstShot(.free) == early)
    precondition(again.serial(.yearly) == a.serial(.yearly))
    for _ in 0..<36 { again.record(.free, at: late, zone: 0) }
    precondition(again.finish(.free).dust == 0 && again.finish(.free).oxidation == 0)
    for _ in 0..<180 { again.record(.free, at: late, zone: 0); again.advance(.free, sector: 0) }
    let grip = again.gripFinish(.free)
    precondition(grip.thumb == -1 && grip.windingSide == 1)
    precondition(again.finish(.free, now: late).oxidation == 0)
    precondition(again.finish(.free, now: late.addingTimeInterval(86400 * 270)).oxidation > 0)
    let count = again.total
    again.clean(.free)
    precondition(again.total == count && again.gripFinish(.free).thumb == -1)
    again.record(.free, at: late)
    precondition(again.finish(.free).dust > 0)
    again.polish(.free)
    precondition(again.gripFinish(.free).thumb == 0 && again.gripFinish(.free).windingSide == 0)
    print("Passed cleaning, oxidation, contact zones and first-roll protection")
    print("Passed multi-device wear, replay, offline refinish, relaunch, and independent body totals")
}
func verifyLocalWear() throws {
    // Compare the same physical blank and grip at four service ages.
    for tier in MembershipTier.allCases {
        var previous = 0.0
        for frames in [36, 600, 1600, 7200] {
            var material = FinishWear(tier: tier, seed: 71, level: FinishWear.depth(frames))
            material.toothTravel = Array(repeating: 0, count: 18)
            material.toothTravel[0] = 70 * frames
            material.pressureGrid = Array(repeating: 0, count: 9)
            material.pressureGrid[3] = frames
            let worn = material.abrasion(at: -.pi / 2)
            let protected = material.abrasion(at: .pi / 2)
            precondition(worn <= 1 && protected <= worn)
            precondition(frames == 36 ? worn == 0 : worn > previous && worn > protected)
            precondition(material.lacquerWear(cell: 3) == material.level)
            precondition(material.lacquerWear(cell: 5) == 0)
            previous = worn
        }
    }
    print("Passed four wear stages on silver, brass and black finishes")
    let names = (0..<2).map { _ in "HC.surface." + UUID().uuidString }
    let stores = names.map { UserDefaults(suiteName: $0)! }
    defer { for (name, store) in zip(names, stores) { store.removePersistentDomain(forName: name) } }
    var a = BodyHistory(defaults: stores[0])
    var b = BodyHistory(defaults: stores[1])
    let date = Date(timeIntervalSince1970: 1_680_000_000)
    a.join(at: date)
    b.join(at: date.addingTimeInterval(10))
    for n in 0..<18 {
        let angle = Double(n) * .pi / 9 - .pi / 2
        for offset in [-2.0, 0, 2] {
            precondition(FinishWear.tooth(angle + offset * .pi) == n)
        }
    }
    var pressure = Array(repeating: 0, count: 18)
    pressure[0] = 78
    pressure[17] = 16
    for _ in 0..<201 {
        a.record(.yearly, at: date, zone: 8)
        a.advance(.yearly, sector: 6, travel: pressure)
    }
    b.record(.yearly, at: date, zone: 2)
    a.merge([b.contribution])
    let original = a.contribution
    let data = try JSONEncoder().encode(original)
    precondition(BodyContribution.decode(data, key: original.key) == original)
    b.merge([original, original])
    let wear = b.finish(.yearly, .advance)
    precondition(wear.toothTravel[0] == 78 * 201 && wear.toothTravel[17] == 16 * 201)
    precondition(wear.pressure(at: -.pi / 2, fallback: 0) > wear.pressure(at: .pi / 2, fallback: 0))
    // A new favourite side must never shrink an old scar.
    precondition(wear.measuredStarts[6] == 201)
    var hub = wear
    hub.toothTravel = hub.toothTravel.map { $0 / 10 }
    precondition(hub.abrasion(at: -.pi / 2) < wear.abrasion(at: -.pi / 2))
    var shifted = wear
    shifted.toothTravel[9] = 800_000
    shifted.contacts[2] += 8_000
    for tooth in 0..<18 {
        let angle = Double(tooth) * .pi / 9 - .pi / 2
        precondition(shifted.abrasion(at: angle) >= wear.abrasion(at: angle))
    }
    precondition(shifted.abrasion(at: .pi / 2) > wear.abrasion(at: .pi / 2))
    let button = b.shutterFinish(.yearly)
    var otherHand = button
    otherHand.pressureGrid[0] = 8000
    precondition(otherHand.lacquerWear(cell: 8) == button.lacquerWear(cell: 8))
    precondition(otherHand.lacquerWear(cell: 0) > button.lacquerWear(cell: 0))
    precondition(button.vertical > 0.95 && button.thumb == 1 && button.pressureGrid[8] == 201)
    precondition(button.oil > 0 && button.dust > 0 && wear.dust > 0)
    a.dragEV(.yearly, upward: true)
    a.dragEV(.yearly, upward: false)
    precondition(a.shutterFinish(.yearly).drag == 0 && a.shutterFinish(.yearly).slideWear > 0)
    a.wipe(.shutter, on: .yearly)
    b.wipe(.wheel, on: .yearly)
    a.merge([b.contribution])
    b.merge([a.contribution, original])
    for history in [a, b] {
        precondition(history.shutterFinish(.yearly).oil == 0)
        precondition(history.finish(.yearly, .advance).dust == 0)
        precondition(history.finish(.yearly, surface: .plate).dust > 0)
        precondition(history.shutterFinish(.yearly).oxidation == button.oxidation)
        precondition(history.shutterFinish(.yearly).pressureGrid == button.pressureGrid)
        precondition(history.finish(.yearly, .advance).toothTravel == wear.toothTravel)
    }
    a.clean(.yearly)
    b.merge([a.contribution])
    precondition(b.finish(.yearly).dust == 0)
    b.record(.yearly, zone: 0)
    a.merge([b.contribution])
    precondition(a.shutterFinish(.yearly).oil > 0)
    a.polish(.yearly)
    b.merge([a.contribution, original])
    precondition(b.shutterFinish(.yearly).pressureGrid.reduce(0,+) == 0)
    precondition(b.wear(.yearly) == 0 && b.advances(.yearly) == 201 && b.total == 203)
    precondition(!a.contribution.values.keys.contains { $0.hasPrefix("tooth.") || $0.hasPrefix("pad.") || $0.hasPrefix("measured.") })
    print("Passed 18-tooth registration, 3x3 pressure, concurrent partial wipes, replay and refinish")
}
try verifyLocalWear()
try checkBodySync()
print("Passed regional wear, service continuity, first exposure and completed MX counts")
print("Passed independent body finishes, legacy migration, service and growth")
print("Passed ProRAW migration and exposure formats, roll tails, MX, encrypted roll and library round trips, shooting dates, legacy rolls, print pairs, contact pages and body history")
SWIFT
} > "$work/main.swift"
# Foundation may ignore TMPDIR on macOS. Keep staged parts on the same test volume.
sed 's/manager.temporaryDirectory/URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)/g' HalfCam/Album/LibraryBackup.swift > "$work/LibraryBackup.swift"
swiftc HalfCam/Models.swift HalfCam/Film/FrameCrypto.swift HalfCam/Album/RollArchive.swift "$work/LibraryBackup.swift" "$work/main.swift" -o "$work/check"
"$work/check" "$work"
