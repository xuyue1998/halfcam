import CoreGraphics
import CoreImage
import Foundation
import Metal
import UIKit

enum HalfFrameDateBack {
    static func apply(to params: inout [String: Any], shotAt: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let text = String(format: "'%02d %02d %02d", locale: Locale(identifier: "en_US_POSIX"),
                          calendar.component(.year, from: shotAt) % 100,
                          calendar.component(.month, from: shotAt),
                          calendar.component(.day, from: shotAt))

        // The engine uses the film transport direction even with overscan off.
        params["overscan_format"] = "135_half"
        params["date_imprint_active"] = true
        params["date_imprint_style"] = "lcd"
        params["date_imprint_placement"] = "frame"
        params["date_imprint_corner"] = "br"
        params["date_imprint_text"] = text
        params["date_imprint_ev"] = 3.1
        params["date_imprint_size"] = 0.70  // 0.91 mm on the negative
        params["date_imprint_inset_x"] = 1.35
        params["date_imprint_inset_y"] = 1.15
    }
}

final class SpektraEngine {
    static let shared = SpektraEngine()
    // The album displays a 1200px preview. Zoom and export use the full print.
    static let previewEdge: CGFloat = 1200
    static let exportEdge: CGFloat = 4032

    private(set) var metalDevice: MTLDevice?
    private var jpegContext: CIContext?
    private let lock = NSLock()
    private var cachedReady: Bool?
    private var usingKumi = false

    private init() {}

    // Never take the engine lock on the main thread. By the time this runs
    // all sessions and results owned by the preceding render have been freed.
    func releaseResources() {
        lock.withLock { resetLocked() }
    }

    private func resetLocked() {
        jpegContext?.clearCaches()
        jpegContext = nil
        Ingest.clearCaches()
        hc_spk_reset()
        cachedReady = nil
        metalDevice = nil
    }

    private func readyLocked() -> Bool {
        if cachedReady == true { return true }
        let ready = resourcesDir().withCString { dir -> Bool in
            if let device = metalDevice {
                return hc_spk_ready(dir, Unmanaged.passUnretained(device).toOpaque()) != 0
            }
            return hc_spk_ready(dir, nil) != 0
        }
        if ready { cachedReady = true }
        return ready
    }

    private func prepare(_ ticket: UInt64, film: String) throws {
        let kumi = film == "hc3_kumi400"
        if usingKumi != kumi {
            resetLocked()
            usingKumi = kumi
            hc_spk_select_kumi(kumi ? 1 : 0)
        }
        guard hc_spk_begin_work(ticket) != 0 else { throw DevelopError.paused }
        if metalDevice == nil { metalDevice = MTLCreateSystemDefaultDevice() }
        guard metalDevice != nil else { throw DevelopError.engine }
        guard readyLocked() else { throw DevelopError.native(.engine) }
    }

    func warmUp(film: String, paper: String, ticket: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        autoreleasepool {
            do {
                try prepare(ticket, film: film)
                guard hc_spk_generation() == ticket else { throw DevelopError.paused }
                let status = film.withCString { f in
                    paper.withCString { p in hc_spk_warm_up(f, p) }
                }
                guard status == 0 else { throw DevelopError.native(.solve) }
            } catch {
                if hc_spk_generation() == ticket {
                    DevelopDiagnostics.record(error as? DevelopError ?? .engine, film: film, attempt: 0)
                }
                resetLocked()
            }
        }
    }

    func develop(data: Data, second: Data?, recipe: FilmRecipe, roll: Roll, frame: Frame,
                 ticket: UInt64, attempt: Int) throws -> FilmRenderer.Output {
        let trace = PerformanceTrace.begin("SpectralDevelop")
        defer { PerformanceTrace.end("SpectralDevelop", trace) }
        PerformanceTrace.measure("SpectralLockWait") { lock.lock() }
        defer { lock.unlock() }
        // Serialize decoding too: multiple waiting callers must not each allocate a
        // full floating-point frame while another render is using the GPU.
        do {
            try PerformanceTrace.measure("SpectralPrepare") { try prepare(ticket, film: recipe.id) }
            return try render(data: data, second: second, recipe: recipe, roll: roll, frame: frame, ticket: ticket, attempt: attempt)
        } catch {
            // Unwind the session before destroying its engine. The native
            // error slot is thread-local, so snapshot it before releasing lock.
            let issue = hc_spk_generation() == ticket ? (error as? DevelopError ?? .render) : .paused
            DevelopDiagnostics.record(issue, film: recipe.id, attempt: attempt, input: data,
                                      metal: hc_spk_metal_error(), status: hc_spk_status())
            if issue != .decode { resetLocked() }
            throw issue
        }
    }

    private func render(data: Data, second: Data?, recipe: FilmRecipe, roll: Roll, frame: Frame,
                        ticket: UInt64, attempt: Int) throws -> FilmRenderer.Output {
        try autoreleasepool {
            guard hc_spk_generation() == ticket else { throw DevelopError.paused }
            guard var linear = try PerformanceTrace.measure("LinearIngest", {
                try Ingest.linearRGB(data: data, second: second, longEdge: Self.exportEdge, ticket: ticket)
            }) else { throw DevelopError.decode }
            guard hc_spk_generation() == ticket else { throw DevelopError.paused }
            let json = paramsJSON(recipe: recipe, roll: roll, frame: frame)
            let size = (linear.width, linear.height)
            let session: UnsafeMutableRawPointer? = linear.consumeRGB { base in
                return json.withCString { cjson in
                    PerformanceTrace.measure("SpectralSolve") {
                        hc_spk_open(base, UInt32(size.0), UInt32(size.1), cjson)
                    }
                }
            }
            guard let session else { throw DevelopError.native(.solve) }
            defer { hc_spk_close(session) }

            guard hc_spk_generation() == ticket else { throw DevelopError.paused }
            // Skip live on recovery. A missing preview can be rebuilt from
            // the print, and must not prevent it from being rendered.
            var thumb: Data?
            if attempt == 0 {
                do { thumb = try reprint(session, tier: "live", ticket: ticket) }
                catch DevelopError.jpeg { thumb = nil }
                // A GPU failure invalidates the session. Let it unwind and
                // retry full-only in a fresh one rather than reusing it.
            }
            guard hc_spk_generation() == ticket else { throw DevelopError.paused }
            if hc_spk_metal_error() != 0 { throw DevelopError.native(.render) }
            let positive = try reprint(session, tier: "full", ticket: ticket,
                                       expectedSize: size)
            guard hc_spk_generation() == ticket else { throw DevelopError.paused }
            return FilmRenderer.Output(
                positive: FilmRenderer.stamp(positive, original: data, frame: frame, recipe: recipe),
                thumb: thumb
            )
        }
    }

    private func reprint(_ session: UnsafeMutableRawPointer, tier: String, ticket: UInt64,
                         expectedSize: (Int, Int)? = nil) throws -> Data {
        let name: StaticString = tier == "full" ? "RenderFull" : "RenderThumbnail"
        let trace = PerformanceTrace.begin(name)
        defer { PerformanceTrace.end(name, trace) }
        var rgba: UnsafeMutablePointer<UInt16>?
        var width: UInt32 = 0
        var height: UInt32 = 0
        var stride: UInt32 = 0
        var texture: UnsafeMutableRawPointer?
        var hold: UnsafeMutableRawPointer?
        let ok = tier.withCString { ctier in
            hc_spk_reprint(session, ctier, &rgba, &width, &height, &stride, &texture, &hold)
        }
        defer { hc_spk_result_free(hold) }
        guard ok == 0, width > 0, height > 0 else { throw DevelopError.native(.render) }
        if let expectedSize, (Int(width), Int(height)) != expectedSize { throw DevelopError.invalid }
        guard hc_spk_generation() == ticket else { throw DevelopError.paused }
        let quality: CGFloat = tier == "full" ? 0.97 : 0.92
        if let texture, let jpeg = jpeg(texture: texture, quality: quality) {
            return jpeg
        }
        guard hc_spk_generation() == ticket else { throw DevelopError.paused }
        guard let rgba, let data = jpeg(rgba16: UnsafePointer(rgba), width: Int(width),
                                         height: Int(height), stride: Int(stride), quality: quality) else { throw DevelopError.jpeg }
        return data
    }

    private func resourcesDir() -> String {
        Bundle.main.resourceURL?.appendingPathComponent(usingKumi ? "engine/kumi" : "engine", isDirectory: true).path ?? ""
    }

    private func paramsJSON(recipe: FilmRecipe, roll: Roll, frame: Frame) -> String {
        let grain = Double(min(2, max(0, roll.grain.resolvedAmount(seed: roll.rollSeed, frame: frame.index))))
        var obj: [String: Any] = [
            "film_stock": FilmCatalog.spkFilm(id: recipe.id),
            "print_stock": FilmCatalog.spkPaper(id: recipe.id, paperId: roll.paperId),
            "scan_film": FilmCatalog.spkScanFilm(id: recipe.id),
            "grain_amount": grain,
            "grain_active": grain > 0.001,
            "preview_long_edge": Self.previewEdge,
            "film_format_mm": 24,
            "input_color_space": "ProPhoto RGB",
            "input_cctf_decoding": false
        ]
        if recipe.id == "hc3_kumi400" {
            obj["hc_print_revision"] = 5
            obj["hc_emulsion"] = 1
            var rng = SeededRandom(UInt64(bitPattern:roll.rollSeed) &+ UInt64(clamping:frame.index) &* 0xe35a7bd3)
            obj["grain_seed"] = Int(rng.next() % 2147483646) + 1
        }
        if recipe.process == .bw {
            obj["grain_sublayers_active"] = false
            if !roll.cameraFilter.isEmpty {
                obj["camera_filter"] = roll.cameraFilter
            }
        }
        if recipe.id == "cinestill_800t" {
            obj["antihalation_removed"] = true
            obj["halation_headroom_ev"] = 4.0
        }
        if roll.dateStamp {
            HalfFrameDateBack.apply(to: &obj, shotAt: frame.shotAt, timeZone: frame.imprintZone)
        }
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let json = String(data: data, encoding: .utf8) else { return "{}" }
        return json
    }

    private func jpeg(texture: UnsafeMutableRawPointer, quality: CGFloat) -> Data? {
        let mtl = Unmanaged<MTLTexture>.fromOpaque(texture).takeUnretainedValue()
        let space = CGColorSpace(name: CGColorSpace.rommrgb)
        var options: [CIImageOption: Any] = [:]
        if let space { options[.colorSpace] = space }
        guard var image = CIImage(mtlTexture: mtl, options: options) else { return nil }
        image = image.transformed(by: CGAffineTransform(scaleX: 1, y: -1))
            .transformed(by: CGAffineTransform(translationX: 0, y: image.extent.height))
        return jpeg(image, quality: quality)
    }

    private func jpeg(rgba16: UnsafePointer<UInt16>, width: Int, height: Int, stride: Int, quality: CGFloat) -> Data? {
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              width * height <= 4096 * 4096, stride >= width, stride <= 16384 else { return nil }
        let pitch = stride
        let packed: Data
        if pitch == width {
            packed = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: rgba16), count: width * height * 8, deallocator: .none)
        } else {
            var data = Data(count: width * height * 8)
            data.withUnsafeMutableBytes { raw in
                guard let dstBase = raw.baseAddress else { return }
                for y in 0..<height {
                    memcpy(
                        dstBase.advanced(by: y * width * 8),
                        rgba16.advanced(by: y * pitch * 4),
                        width * 8
                    )
                }
            }
            packed = data
        }
        let space = CGColorSpace(name: CGColorSpace.rommrgb) ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        guard let provider = CGDataProvider(data: packed as CFData), let cg = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 64,
            bytesPerRow: width * 8,
            space: space,
            bitmapInfo: info,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .relativeColorimetric
        ) else { return nil }
        return jpeg(CIImage(cgImage: cg), quality: quality) ?? UIImage(cgImage: cg).jpegData(compressionQuality: quality)
    }

    private func jpeg(_ image: CIImage, quality: CGFloat) -> Data? {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        if jpegContext == nil, let metalDevice {
            jpegContext = CIContext(mtlDevice: metalDevice, options: [
                .workingColorSpace: CGColorSpace(name: CGColorSpace.rommrgb) as Any,
                .outputColorSpace: p3, .cacheIntermediates: false
            ])
        }
        return jpegContext?.jpegRepresentation(
            of: image,
            colorSpace: p3,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        )
    }
}
