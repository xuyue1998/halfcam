import Foundation
import CommonCrypto
import CryptoKit
import ImageIO

/// Version one consists of an encrypted roll record followed by each frame’s
/// original(s) and optional positive, then any pending MX exposure. No external paths are restored.
enum RollArchive {
    enum Failure: Error { case invalid, duplicate, missing, write }
    static let magic = Data("HALFCAM-ROLL-1\n".utf8)
    private static let block = 1024 * 1024

    static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        var bytes = [UInt8](repeating: 0, count: 32)
        let phrase = password.precomposedStringWithCanonicalMapping
        guard !phrase.isEmpty, phrase.utf8.count <= 1024 else { throw Failure.invalid }
        let status = phrase.withCString { chars in
            salt.withUnsafeBytes { raw in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars, phrase.utf8.count,
                                     raw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
            }
        }
        guard status == kCCSuccess else { throw Failure.invalid }
        return SymmetricKey(data: bytes)
    }

    private static func read(_ handle: FileHandle, _ count: Int) throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            guard let next = try handle.read(upToCount: count - bytes.count), !next.isEmpty else { throw Failure.invalid }
            bytes.append(next)
        }
        return bytes
    }

    // Only the encrypted library container can carry unfinished rolls.
    // A standalone archive must still describe one finished roll.
    static func portable(_ roll: Roll, library: Bool = false) throws -> Roll {
        guard !roll.isTutorial, library || roll.state == .ready,
              (1...72).contains(roll.capacity), (0...2).contains(roll.tailFrames), (0...roll.frameLimit).contains(roll.shotCount),
              roll.frames.count == roll.shotCount, (1...1_000_000).contains(roll.iso),
              Set(roll.frames.map(\.id)).count == roll.shotCount,
              roll.frames.enumerated().allSatisfy({ $0.element.index == $0.offset + 1 &&
                  $0.element.developed == ($0.element.posFileName != nil) })
        else { throw Failure.invalid }
        var copy = roll
        switch roll.state {
        case .shooting:
            guard !roll.isFull else { throw Failure.invalid }
        case .needsRewind:
            guard roll.isFull else { throw Failure.invalid }
        case .ready:
            guard !roll.frames.isEmpty, roll.frames.allSatisfy(\.developed) else { throw Failure.invalid }
        case .waiting, .developing, .canDevelop:
            guard !roll.frames.isEmpty else { throw Failure.invalid }
            if roll.state == .waiting && roll.developReadyAt == nil { throw Failure.invalid }
        }
        if roll.state != .shooting { copy.armed = false }
        if let first = roll.pendingExposure {
            guard library, roll.canShoot, roll.leaderConsumed, first.index == roll.shotCount + 1,
                  !first.developed, first.secondExposure == nil, first.posFileName == nil,
                  !roll.frames.contains(where: { $0.id == first.id }) else { throw Failure.invalid }
            copy.pendingExposure?.fileName = String(format: "%03d.neg", first.index)
            copy.pendingExposure?.thumbFileName = nil
            copy.pendingExposure?.exported = false
            copy.pendingExposure?.exportedAssetIds = []
            copy.pendingExposure?.exportedPairAssetIds = []
        }
        for i in copy.frames.indices {
            let base = String(format: "%03d", i + 1)
            copy.frames[i].fileName = base + ".neg"
            copy.frames[i].secondExposure?.fileName = base + "_mx.neg"
            copy.frames[i].posFileName = copy.frames[i].developed ? base + "_pos.jpg" : nil
            copy.frames[i].thumbFileName = nil
            copy.frames[i].exported = false
            copy.frames[i].exportedAssetIds = []
            copy.frames[i].exportedPairAssetIds = []
        }
        return copy
    }

    private static func imageIsReadable(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width), (1...16384).contains(height) else { return false }
        if CGImageSourceGetType(source) as String? == "public.jpeg" { return PhotoExport.hasJPEGEndMarker(url) }
        return true
    }

    static func write(_ roll: Roll, folder: URL, password: String, to url: URL, library: Bool = false) throws {
        let record = try portable(roll, library: library)
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let secret = try key(password, salt: salt)
        try (magic + salt).write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: url) } }
        let output = try FileHandle(forWritingTo: url)
        try output.seekToEnd()
        var sequence = 0
        func send(_ data: Data) throws {
            guard data.count <= block else { throw Failure.invalid }
            let aad = Data("v1:\(sequence)".utf8)
            guard let box = try AES.GCM.seal(data, using: secret, authenticating: aad).combined else { throw Failure.invalid }
            try output.write(contentsOf: withUnsafeBytes(of: UInt32(box.count).bigEndian) { Data($0) })
            try output.write(contentsOf: box)
            sequence += 1
        }
        try send(JSONEncoder().encode(record))
        for frame in roll.capturedFrames {
            for name in [frame.fileName, frame.secondExposure?.fileName, frame.posFileName].compactMap({ $0 }) {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard !name.contains("/"), !name.contains("\0"), name != ".." else { throw Failure.invalid }
                    let file = folder.appendingPathComponent(name)
                    let input = try FileHandle(forReadingFrom: file)
                    defer { try? input.close() }
                    let length = try input.seekToEnd()
                    guard length > 0, length <= 256 * 1024 * 1024 else { throw Failure.missing }
                    try input.seek(toOffset: 0)
                    let prefix = try read(input, 12)
                    try input.seek(toOffset: 0)
                    if name != frame.posFileName && !FrameCrypto.looksPlain(prefix) {
                        // Legacy sealed originals must be opened on their original device.
                        guard let data = try FrameCrypto.open(read(input, Int(length))) else { throw Failure.missing }
                        for offset in stride(from: 0, to: data.count, by: block) {
                            try Task.checkCancellation()
                            try send(data.subdata(in: offset..<min(offset + block, data.count)))
                        }
                    } else {
                        guard imageIsReadable(file) else { throw Failure.missing }
                        var left = Int(length)
                        while left > 0 {
                            try Task.checkCancellation()
                            let count = min(block, left)
                            try autoreleasepool { try send(read(input, count)) }
                            left -= count
                        }
                    }
                    try send(Data())
                }
            }
        }
        try output.synchronize()
        try output.close()
        complete = true
    }

    static func unpack(_ url: URL, password: String, into stage: URL, library: Bool = false) throws -> Roll {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard try read(input, magic.count) == magic else { throw Failure.invalid }
        let secret = try key(password, salt: read(input, 16))
        var sequence = 0
        func receive() throws -> Data {
            let length = try read(input, 4).reduce(0) { ($0 << 8) | Int($1) }
            guard (28...(block + 28)).contains(length) else { throw Failure.invalid }
            let box = try AES.GCM.SealedBox(combined: read(input, length))
            let aad = Data("v1:\(sequence)".utf8)
            sequence += 1
            return try AES.GCM.open(box, using: secret, authenticating: aad)
        }
        let roll = try portable(JSONDecoder().decode(Roll.self, from: receive()), library: library)
        let fm = FileManager.default
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        var complete = false
        defer { if !complete { try? fm.removeItem(at: stage) } }
        for frame in roll.capturedFrames {
            for name in [frame.fileName, frame.secondExposure?.fileName, frame.posFileName].compactMap({ $0 }) {
                try Task.checkCancellation()
                try autoreleasepool {
                    let file = stage.appendingPathComponent(name)
                    try Data().write(to: file, options: [.withoutOverwriting, .completeFileProtection])
                    let output = try FileHandle(forWritingTo: file)
                    var size = 0
                    while true {
                        try Task.checkCancellation()
                        let chunk = try autoreleasepool { try receive() }
                        if chunk.isEmpty { break }
                        size += chunk.count
                        guard size <= 256 * 1024 * 1024 else { throw Failure.invalid }
                        try output.write(contentsOf: chunk)
                    }
                    try output.close()
                    guard imageIsReadable(file) else { throw Failure.invalid }
                }
            }
        }
        guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw Failure.invalid }
        complete = true
        return roll
    }
}
