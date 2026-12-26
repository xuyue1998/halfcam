import Foundation
import CryptoKit

/// A portable file embeds its rolls. A folder snapshot references immutable
/// encrypted objects and is published only after all its objects are in place.
enum LibraryBackup {
    enum Failure: Error { case invalid, empty, inaccessible, changed }
    struct Preferences: Codable, Equatable, Sendable {
        // Keep border in the archive for older readers. New exports choose it per batch.
        let sound, haptic, soft, ambient, strict, grid, macro, border, autoExport: Bool
    }
    struct Snapshot: Sendable {
        let rolls: [Roll]
        let root: URL
        let preferences: Preferences
    }
    struct Item: Codable, Equatable, Sendable {
        let rollID: UUID
        let object: UUID
        let revision: Data
        let digest: Data
        let size: UInt64
    }
    struct Index: Codable, Sendable {
        let created: Date
        let preferences: Preferences
        let items: [Item]
        let name: String
    }
    struct Staged: Sendable {
        let root: URL
        let rolls: [Roll]
        let index: Index
        func discard() { try? FileManager.default.removeItem(at: root) }
    }
    struct Plan {
        let accepted: [Roll]
        private(set) var duplicates = 0
        private(set) var conflicts = 0
        private(set) var diverged = 0
        private(set) var updates = Set<UUID>()
        private(set) var extraFrames = 0

        init(incoming: [Roll], local: [Roll], pending: Set<UUID>) {
            let existing = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var camera = local.first { !$0.isTutorial && Self.inCamera($0) }?.id
            var result: [Roll] = []
            // A matching roll can leave the camera and free it for a newer roll.
            let candidates = incoming.filter { !Self.inCamera($0) } + incoming.filter(Self.inCamera)
            for roll in candidates {
                if pending.contains(roll.id) { duplicates += 1; continue }
                if let old = existing[roll.id] {
                    guard !old.isTutorial, old.filmId == roll.filmId, old.rollSeed == roll.rollSeed,
                          old.capacity == roll.capacity, old.tailFrames == roll.tailFrames, old.labelInk == roll.labelInk,
                          zip(old.capturedFrames, roll.capturedFrames).allSatisfy({ $0.id == $1.id }),
                          zip(old.frames, roll.frames).allSatisfy({ $0.secondExposure?.id == $1.secondExposure?.id }),
                          old.pendingExposure == nil || roll.capturedFrames.count >= old.capturedFrames.count else {
                        diverged += 1
                        continue
                    }
                    let delta = roll.frames.count - old.frames.count
                    let progressed = Self.rank(roll.state) > Self.rank(old.state)
                        || (old.pendingExposure == nil && roll.pendingExposure != nil)
                        || roll.frames.filter(\.developed).count > old.frames.filter(\.developed).count
                    guard delta > 0 || (delta == 0 && progressed) else { duplicates += 1; continue }
                    guard old.state != .developing, Self.rank(roll.state) >= Self.rank(old.state) else {
                        diverged += 1
                        continue
                    }
                    if camera == roll.id && !Self.inCamera(roll) { camera = nil }
                    updates.insert(roll.id)
                    extraFrames += delta
                }
                if Self.inCamera(roll) {
                    guard camera == nil || camera == roll.id else { conflicts += 1; continue }
                    camera = roll.id
                }
                result.append(roll)
            }
            let acceptedIDs = Set(result.map(\.id))
            accepted = incoming.filter { acceptedIDs.contains($0.id) }
        }

        private static func rank(_ state: RollState) -> Int {
            switch state {
            case .shooting: 0
            case .needsRewind: 1
            case .canDevelop: 2
            case .waiting, .developing: 3
            case .ready: 4
            }
        }

        static func inCamera(_ roll: Roll) -> Bool {
            roll.state == .shooting || roll.state == .needsRewind
        }
    }

    /// Newly linked files have unique names. A crash cannot replace an original
    /// and recovery only removes files that the published index does not reference.
    struct Journal: Codable {
        struct Link: Codable {
            let roll: UUID
            let source: String
            let name: String
        }
        var folders = [UUID]()
        var links = [Link]()

        mutating func merge(_ incoming: Roll, into local: Roll) -> Roll {
            var roll = incoming
            roll.albumName = local.albumName ?? incoming.albumName
            if local.returnTicket == true { roll.returnTicket = true }
            if incoming.assignmentID == nil {
                roll.assignmentID = local.assignmentID
                roll.promptsPaused = local.promptsPaused
            }
            for i in roll.frames.indices {
                let frame = incoming.frames[i]
                if i < local.frames.count {
                    roll.frames[i] = local.frames[i]
                    if !local.frames[i].developed { roll.frames[i].favorite = frame.favorite }
                    if local.frames[i].developed || !frame.developed { continue }
                } else {
                    if let first = local.pendingExposure, first.id == frame.id {
                        roll.frames[i].fileName = first.fileName
                    } else {
                        roll.frames[i].fileName = linkNegative(frame.fileName, roll: roll.id)
                    }
                    if let second = frame.secondExposure {
                        roll.frames[i].secondExposure?.fileName = linkNegative(second.fileName, roll: roll.id)
                    }
                }
                if let pos = frame.posFileName {
                    let name = UUID().uuidString + "_pos.jpg"
                    links.append(Link(roll: roll.id, source: pos, name: name))
                    roll.frames[i].posFileName = name
                    roll.frames[i].developed = true
                }
            }
            if let first = incoming.pendingExposure {
                roll.pendingExposure?.fileName = linkNegative(first.fileName, roll: roll.id)
            }
            return roll
        }

        private mutating func linkNegative(_ source: String, roll: UUID) -> String {
            let name = UUID().uuidString + ".neg"
            links.append(Link(roll: roll, source: source, name: name))
            return name
        }

        func install(from root: URL, to library: URL) throws {
            let fm = FileManager.default
            for id in folders {
                try fm.moveItem(at: root.appendingPathComponent(id.uuidString),
                                to: library.appendingPathComponent(id.uuidString))
            }
            for link in links {
                let dir = library.appendingPathComponent(link.roll.uuidString)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let src = root.appendingPathComponent(link.roll.uuidString).appendingPathComponent(link.source)
                try fm.linkItem(at: src, to: dir.appendingPathComponent(link.name))
            }
        }

        func cleanup(in library: URL, keeping rolls: [Roll]) throws {
            let fm = FileManager.default
            func remove(_ url: URL) throws {
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            }
            for id in folders where !rolls.contains(where: { $0.id == id }) {
                try remove(library.appendingPathComponent(id.uuidString))
            }
            for link in links {
                guard !link.name.contains("/"), UUID(uuidString: String(link.name.prefix(36))) != nil,
                      [".neg", "_pos.jpg"].contains(String(link.name.dropFirst(36))) else { throw Failure.invalid }
                let saved = rolls.first { $0.id == link.roll }
                if saved?.capturedFrames.contains(where: {
                    $0.fileName == link.name || $0.secondExposure?.fileName == link.name || $0.posFileName == link.name
                }) != true {
                    try remove(library.appendingPathComponent(link.roll.uuidString).appendingPathComponent(link.name))
                }
            }
        }
    }

    static let subdirectory = "HALF CAM Backups"
    private static let magic = Data("HALFCAM-LIB-1\n".utf8)
    private static let manager = FileManager.default
    typealias Progress = @Sendable (Int, Int) -> Void

    static func withScope<T>(_ url: URL, work: () throws -> T) rethrows -> T {
        let grant = url.startAccessingSecurityScopedResource()
        defer { if grant { url.stopAccessingSecurityScopedResource() } }
        return try work()
    }

    static func coordinated<T>(_ url: URL, writing: Bool = false, _ work: (URL) throws -> T) throws -> T {
        var error: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator()
        if writing {
            coordinator.coordinate(writingItemAt: url, options: [], error: &error) { path in
                result = Result { try work(path) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &error) { path in
                result = Result { try work(path) }
            }
        }
        if let error { throw error }
        guard let result else { throw Failure.inaccessible }
        return try result.get()
    }

    private static func directory(_ folder: URL, create: Bool) throws -> URL {
        let dir = folder.lastPathComponent == subdirectory ? folder : folder.appendingPathComponent(subdirectory, isDirectory: true)
        if create { try manager.createDirectory(at: dir, withIntermediateDirectories: true) }
        guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.invalid }
        return dir
    }

    static func history(in folder: URL) throws -> [String] {
        try withScope(folder) {
            try coordinated(folder) { folder in
                let dir: URL
                do { dir = try directory(folder, create: false) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    return []
                }
                return try manager.contentsOfDirectory(atPath: dir.path)
                    .map { name in
                        // iCloud may list a remote-only version as a hidden placeholder.
                        if name.hasPrefix(".HC-"), name.hasSuffix(".hcindex.icloud") {
                            return String(name.dropFirst().dropLast(".icloud".count))
                        }
                        return name
                    }
                    .filter { $0.hasPrefix("HC-") && $0.hasSuffix(".hcindex") }
                    .reduce(into: Set<String>()) { $0.insert($1) }.sorted(by: >)
            }
        }
    }

    private static func transfer(_ input: FileHandle, bytes: UInt64, to output: FileHandle?) throws -> Data {
        var remaining = bytes
        var digest = SHA256()
        while remaining > 0 {
            try Task.checkCancellation()
            let size = Int(min(1_048_576, remaining))
            try autoreleasepool {
                guard let data = try input.read(upToCount: size), !data.isEmpty else { throw Failure.invalid }
                digest.update(data: data)
                try output?.write(contentsOf: data)
                remaining -= UInt64(data.count)
            }
        }
        return Data(digest.finalize())
    }

    private static func openOutput(_ url: URL) throws -> FileHandle {
        try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        return try FileHandle(forWritingTo: url)
    }

    private static func encode(_ index: Index, password: String) throws -> Data {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let key = try RollArchive.key(password, salt: salt)
        let data = try JSONEncoder().encode(index)
        guard let sealed = try AES.GCM.seal(data, using: key, authenticating: magic).combined,
              sealed.count < 16_777_216 else { throw Failure.invalid }
        return magic + salt + sealed + withUnsafeBytes(of: UInt32(sealed.count).bigEndian) { Data($0) }
    }

    private static func decode(_ file: FileHandle, password: String) throws -> (Index, UInt64) {
        let end = try file.seekToEnd()
        guard end >= 4 else { throw Failure.invalid }
        try file.seek(toOffset: end - 4)
        let length = (try file.read(upToCount: 4) ?? Data()).reduce(0) { $0 * 256 + Int($1) }
        let total = UInt64(length + magic.count + 20)
        guard (28..<16_777_216).contains(length), end >= total else { throw Failure.invalid }
        try file.seek(toOffset: end - total)
        guard try file.read(upToCount: magic.count) == magic,
              let salt = try file.read(upToCount: 16), salt.count == 16,
              let data = try file.read(upToCount: length), data.count == length else { throw Failure.invalid }
        let key = try RollArchive.key(password, salt: salt)
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: magic)
        let index = try JSONDecoder().decode(Index.self, from: plain)
        guard !index.items.isEmpty, Set(index.items.map(\.rollID)).count == index.items.count,
              index.items.allSatisfy({ $0.size > 0 && $0.size < 40_000_000_000 }) else { throw Failure.invalid }
        try file.seek(toOffset: 0)
        return (index, end - total)
    }

    private static func object(_ id: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent(id.uuidString + ".hcpart")
    }

    static func revision(of roll: Roll) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(RollArchive.portable(roll, library: true))))
    }

    static func pendingRolls(_ rolls: [Roll], since index: Index?) throws -> Int {
        let revisions = Dictionary((index?.items ?? []).map { ($0.rollID, $0.revision) },
                                   uniquingKeysWith: { first, _ in first })
        return try rolls.filter { try revision(of: $0) != revisions[$0.id] }.count
    }

    enum Upload { case uploaded, waiting, failed, unknown }
    static func uploadState(_ index: Index, in folder: URL) throws -> Upload {
        guard index.name.hasPrefix("HC-"), !index.name.contains("/") else { throw Failure.invalid }
        let dir = try directory(folder, create: false)
        let urls = [dir.appendingPathComponent(index.name)] + index.items.map { object($0.object, in: dir) }
        var state = Upload.uploaded
        for url in urls {
            try Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey,
                .ubiquitousItemUploadingErrorKey, .ubiquitousItemHasUnresolvedConflictsKey]) else {
                state = .unknown
                continue
            }
            if values.ubiquitousItemUploadingError != nil || values.ubiquitousItemHasUnresolvedConflicts == true {
                return .failed
            }
            if values.ubiquitousItemIsUploaded == nil { state = .unknown }
            else if values.ubiquitousItemIsUploaded == false && state == .uploaded { state = .waiting }
        }
        return state
    }

    private static func matches(_ item: Item, at url: URL) throws -> Bool {
        try coordinated(url) { file in
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return false }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            guard try handle.seekToEnd() == item.size else { return false }
            try handle.seek(toOffset: 0)
            return try transfer(handle, bytes: item.size, to: nil) == item.digest
        }
    }

    private static func validIndex(_ previous: Index, folder: URL, password: String) throws -> Bool {
        guard previous.name.hasPrefix("HC-"), previous.name.hasSuffix(".hcindex"),
              !previous.name.contains("/") else { return false }
        return try coordinated(folder.appendingPathComponent(previous.name)) { file in
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return false }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let (index, bytes) = try decode(handle, password: password)
            return bytes == 0 && index.name == previous.name && index.items == previous.items
                && index.preferences == previous.preferences
        }
    }

    static func write(_ snapshot: Snapshot, password: String, destination: URL,
                      folderMode: Bool, previous: Index? = nil,
                      progress: Progress = { _, _ in }) throws -> Index {
        guard !snapshot.rolls.isEmpty else { throw Failure.empty }
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: temp) }
        let folder = folderMode ? try directory(destination, create: true) : temp
        let out = folderMode ? nil : try openOutput(destination)
        var complete = false
        var created = [URL]()
        defer {
            try? out?.close()
            if !complete {
                if !folderMode { try? manager.removeItem(at: destination) }
                for url in created { try? manager.removeItem(at: url) }
            }
        }
        let reusable = folderMode && previous.map { (try? validIndex($0, folder: folder, password: password)) == true } == true
        let cache = Dictionary((reusable ? previous?.items ?? [] : []).map { ($0.rollID, $0) }, uniquingKeysWith: { first, _ in first })
        var items = [Item]()
        for (position, roll) in snapshot.rolls.enumerated() {
            try Task.checkCancellation()
            progress(position, snapshot.rolls.count)
            let revision = try revision(of: roll)
            if folderMode, let cached = cache[roll.id], cached.revision == revision {
                let url = object(cached.object, in: folder)
                if (try? matches(cached, at: url)) == true {
                    items.append(cached)
                    continue
                }
            }
            try Task.checkCancellation()
            let id = UUID()
            let local = object(id, in: temp)
            try RollArchive.write(roll, folder: snapshot.root.appendingPathComponent(roll.id.uuidString),
                                  password: password, to: local, library: true)
            let input = try FileHandle(forReadingFrom: local)
            let size = try input.seekToEnd()
            try input.seek(toOffset: 0)
            let digest = try transfer(input, bytes: size, to: out)
            try input.close()
            let item = Item(rollID: roll.id, object: id, revision: revision, digest: digest, size: size)
            if folderMode {
                let remote = object(id, in: folder)
                try coordinated(remote, writing: true) { try manager.copyItem(at: local, to: $0) }
                created.append(remote)
                guard try matches(item, at: remote) else { throw Failure.invalid }
            }
            try manager.removeItem(at: local)
            items.append(item)
        }
        progress(items.count, items.count)
        try Task.checkCancellation()
        if folderMode, let previous, previous.items == items, previous.preferences == snapshot.preferences,
           !previous.name.contains("/"), manager.fileExists(atPath: folder.appendingPathComponent(previous.name).path) {
            complete = true
            return previous
        }
        let now = Date()
        let name = "HC-\(Int64(now.timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8)).hcindex"
        let index = Index(created: now, preferences: snapshot.preferences, items: items, name: name)
        let data = try encode(index, password: password)
        if let out {
            try out.write(contentsOf: data)
            try out.synchronize()
        } else {
            try coordinated(folder.appendingPathComponent(name), writing: true) {
                try data.write(to: $0, options: [.atomic, .completeFileProtection])
            }
        }
        complete = true
        return index
    }

    static func stage(_ source: URL, version: String?, password: String,
                      progress: Progress = { _, _ in }) throws -> Staged {
        try withScope(source) {
            let folder = version == nil ? nil : try directory(source, create: false)
            var manifest = source
            if let version, let folder {
                guard version.hasPrefix("HC-"), version.hasSuffix(".hcindex"), !version.contains("/") else { throw Failure.invalid }
                manifest = folder.appendingPathComponent(version)
            }
            return try coordinated(manifest) { local in
                guard try local.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.invalid }
                let input = try FileHandle(forReadingFrom: local)
                defer { try? input.close() }
                let (index, embedded) = try decode(input, password: password)
                guard folder == nil ? index.items.reduce(UInt64(0), { $0 + $1.size }) == embedded :
                        embedded == 0 && index.name == version else { throw Failure.invalid }
                let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try manager.createDirectory(at: root, withIntermediateDirectories: false)
                var rolls: [Roll] = []
                var complete = false
                defer { if !complete { try? manager.removeItem(at: root) } }
                for (i, item) in index.items.enumerated() {
                    try Task.checkCancellation()
                    progress(i, index.items.count)
                    let part = object(item.object, in: root)
                    let output = try openOutput(part)
                    let digest: Data
                    if let folder {
                        digest = try coordinated(object(item.object, in: folder)) { path in
                            guard try path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.invalid }
                            let handle = try FileHandle(forReadingFrom: path)
                            defer { try? handle.close() }
                            guard try handle.seekToEnd() == item.size else { throw Failure.invalid }
                            try handle.seek(toOffset: 0)
                            return try transfer(handle, bytes: item.size, to: output)
                        }
                    } else {
                        digest = try transfer(input, bytes: item.size, to: output)
                    }
                    try output.close()
                    guard digest == item.digest else { throw Failure.invalid }
                    let dir = root.appendingPathComponent(item.rollID.uuidString)
                    var roll = try RollArchive.unpack(part, password: password, into: dir, library: true)
                    guard roll.id == item.rollID else { throw Failure.invalid }
                    if roll.state == .developing {
                        roll.state = .waiting
                        roll.developReadyAt = Date(timeIntervalSince1970: 0)
                    }
                    rolls.append(roll)
                    try manager.removeItem(at: part)
                }
                guard rolls.filter(Plan.inCamera).count <= 1 else { throw Failure.invalid }
                progress(rolls.count, rolls.count)
                complete = true
                return Staged(root: root, rolls: rolls, index: index)
            }
        }
    }
}
