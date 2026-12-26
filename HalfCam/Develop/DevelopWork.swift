import Foundation
import ImageIO
import Metal
import os
import UniformTypeIdentifiers

enum DevelopError: String, Error {
    case missing = "D101", read = "D102", decrypt = "D103", decode = "D201", ingest = "D202"
    case engine = "D301", permission = "D302", memory = "D303", solve = "D304", render = "D305"
    case resources = "D306"
    case jpeg = "D401", storage = "D402", write = "D403", invalid = "D404", index = "D405"
    case inconsistentRoll = "D406", paused = "paused"

    var retryable: Bool {
        switch self {
        case .read, .ingest, .engine, .permission, .memory, .solve, .render, .jpeg, .write, .invalid: true
        default: false
        }
    }

    var blocksQueue: Bool {
        switch self {
        case .engine, .resources, .permission, .memory, .storage, .index: true
        default: false
        }
    }

    var resumeWhenActive: Bool {
        switch self {
        case .read, .decrypt: true
        default: blocksQueue
        }
    }

    static func io(_ error: Error, fallback: Self) -> Self {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            if ns.code == NSFileWriteOutOfSpaceError { return .storage }
            if ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError { return .missing }
        }
        if ns.domain == NSPOSIXErrorDomain && ns.code == ENOSPC { return .storage }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain, underlying.code == ENOSPC { return .storage }
        return fallback
    }

    // Read on the calling thread, before any other engine call. Never log
    // the raw string: native IO errors can contain sandbox paths.
    static func native(_ fallback: Self) -> Self {
        let code = Int(hc_spk_metal_error())
        if code == MTLCommandBufferError.Code.notPermitted.rawValue { return .permission }
        if code == MTLCommandBufferError.Code.outOfMemory.rawValue { return .memory }
        let message = hc_spk_last_error().map { String(cString: $0).lowercased() } ?? ""
        if message.contains("no space left") { return .storage }
        if hc_spk_status() == -3 || message.contains("out of gpu memory") { return .memory }
        if fallback == .engine && (message.contains("not found") || message.contains("no such file")
            || message.contains("fast math") || message.contains("fast-math probe returned")) {
            return .resources
        }
        return fallback
    }
}

// Transient state only. The durable checkpoint is the validated print itself,
// so older rolls, including those interrupted before store.json, need no migration.
struct DevelopRun {
    enum Phase: Equatable {
        case queued, processing, background, locked, cooling, waitingForMemory, retrying, completed
        case stopped(DevelopError)
    }
    var phase: Phase = .queued
    var verified = Set<UUID>()
    var error: DevelopError? {
        if case .stopped(let issue) = phase { return issue }
        return nil
    }
}

enum DevelopDiagnostics {
    private static let lock = NSLock()
    private static let key = "halfcam.develop.recent"

    static func record(_ issue: DevelopError, film: String, attempt: Int, input: Data? = nil,
                       metal: Int32 = 0, status: Int32 = 0) {
        var dimensions = "-"
        if let input, let source = CGImageSourceCreateWithData(input as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            dimensions = "\(w)x\(h)"
        }
        let active = hc_spk_generation() & 1
        let memory = os_proc_available_memory() / 1_048_576
        let thermal = ProcessInfo.processInfo.thermalState.rawValue
        let line = "\(issue.rawValue) \(film) \(dimensions) retry=\(attempt) metal=\(metal) spk=\(status) active=\(active) availableMiB=\(memory) thermal=\(thermal)"
        lock.withLock {
            var lines = UserDefaults.standard.stringArray(forKey: key) ?? []
            guard lines.last != line else { return }
            lines.append(line)
            UserDefaults.standard.set(Array(lines.suffix(12)), forKey: key)
        }
    }

    static func report() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "-"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        let header = "HALF CAM \(version) (\(build)) · \(machine) · \(ProcessInfo.processInfo.operatingSystemVersionString)"
        let lines = UserDefaults.standard.stringArray(forKey: key) ?? []
        let disk = try? URL.applicationSupportDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        let available = disk.map { "Storage: \($0 / 1_048_576) MiB" } ?? "Storage: —"
        return ([header, available] + lines).joined(separator: "\n")
    }
}

struct DevelopFiles {
    let directory: URL
    let ticket: UInt64

    struct Print {
        let name: String
        let thumbnail: String?
    }

    private func checkActive() throws {
        guard ticket & 1 == 1, hc_spk_generation() == ticket else { throw DevelopError.paused }
    }

    // ImageIO may accept truncated JPEGs. Require both EOI and an actual
    // pixel decode, bounded in size even when file metadata is malformed.
    private func decode(_ url: URL, edge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              PhotoExport.hasJPEGEndMarker(url),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(w), (1...8192).contains(h), w * h <= 4096 * 4096 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return image
    }

    func canRebuildPreview(from url: URL) -> Bool {
        autoreleasepool { decode(url, edge: 128) != nil }
    }

    func recover(_ frame: Frame) -> Print? {
        autoreleasepool {
            let canonical = String(format: "%03d_pos.jpg", frame.index)
            var names = [canonical]
            if let previous = frame.posFileName, previous != canonical, previous.hasSuffix("_pos.jpg"),
               !previous.contains("/") { names.insert(previous, at: 0) }
            for name in names {
                let url = directory.appendingPathComponent(name)
                guard decode(url, edge: 128) != nil else { continue }
                return Print(name: name, thumbnail: thumbnail(frame, printURL: url, rendered: nil))
            }
            return nil
        }
    }

    private func thumbnail(_ frame: Frame, printURL: URL, rendered: Data?) -> String? {
        let name = String(format: "%03d_thm.jpg", frame.index)
        let url = directory.appendingPathComponent(name)
        if rendered == nil, decode(url, edge: 64) != nil { return name }
        guard hc_spk_generation() == ticket else { return nil }
        if let rendered, (try? rendered.write(to: url, options: .atomic)) != nil,
           decode(url, edge: 64) != nil { return name }
        guard let image = decode(printURL, edge: Int(SpektraEngine.previewEdge)) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest), (try? (data as Data).write(to: url, options: .atomic)) != nil,
              decode(url, edge: 64) != nil else { return nil }
        return name
    }

    // Stage on the same volume. Only a fully written, decodable positive
    // can replace a corrupt derived file. No write ever targets the negative.
    private func commit(_ data: Data, to url: URL) throws {
        let staged = directory.appendingPathComponent(".\(url.lastPathComponent).pending")
        defer { _ = unlink(staged.path) }
        do {
            try data.write(to: staged, options: .atomic)
            guard decode(staged, edge: 128) != nil else { throw DevelopError.invalid }
            try checkActive()
            if rename(staged.path, url.path) != 0 {
                throw errno == ENOSPC ? DevelopError.storage : DevelopError.write
            }
        } catch let issue as DevelopError { throw issue }
        catch { throw DevelopError.io(error, fallback: .write) }
    }

    private func readNegative(_ name: String) throws -> Data {
        try checkActive()
        guard !name.contains("/"), !name.contains("\0"), name != ".." else { throw DevelopError.read }
        let url = directory.appendingPathComponent(name)
        let sealed: Data
        do { sealed = try Data(contentsOf: url, options: .mappedIfSafe) }
        catch { throw DevelopError.io(error, fallback: .read) }
        guard let data = FrameCrypto.open(sealed) else { throw DevelopError.decrypt }
        guard !data.isEmpty, !data.starts(with: [0xff, 0xd8]) || data.suffix(2).elementsEqual([0xff, 0xd9])
        else { throw DevelopError.decode }
        return data
    }

    func develop(_ frame: Frame, roll: Roll, recipe: FilmRecipe, attempt: Int) throws -> Print {
        let data = try readNegative(frame.fileName)
        let second = try frame.secondExposure.map { try readNegative($0.fileName) }
        try checkActive()
        #if !targetEnvironment(simulator)
        // One 4032 x 3024 RGBAf input alone needs 186 MiB. Under pressure
        // let the queue reclaim caches before attempting that allocation.
        guard os_proc_available_memory() >= 256 * 1_048_576 else { throw DevelopError.memory }
        #endif
        // The engine maps a float RGB source and cached negative, plus the
        // preview. Include that scratch space, not just the final JPEG.
        if let space = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, space < 480 * 1_048_576 {
            var pixels = 4032 * 4032
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
               (1...16384).contains(w), (1...16384).contains(h) {
                pixels = min(pixels, w * h)
            }
            let required = 24 * pixels + 12 * min(pixels, 2048 * 2048) + 32 * 1_048_576
            guard space >= Int64(required) else { throw DevelopError.storage }
        }
        let output = try SpektraEngine.shared.develop(data: data, second: second, recipe: recipe, roll: roll, frame: frame,
                                                     ticket: ticket, attempt: attempt)
        try checkActive()
        let name = String(format: "%03d_pos.jpg", frame.index)
        let positive = directory.appendingPathComponent(name)
        try commit(output.positive, to: positive)
        return Print(name: name, thumbnail: thumbnail(frame, printURL: positive, rendered: output.thumb))
    }
}
