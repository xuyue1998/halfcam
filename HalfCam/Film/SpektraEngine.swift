import CoreGraphics
import CoreImage
import Foundation
import Metal
import UIKit

final class SpektraEngine {
    static let shared = SpektraEngine()
    static let previewEdge: CGFloat = 2048
    static let exportEdge: CGFloat = 4032

    private(set) var metalDevice: MTLDevice?
    private var jpegContext: CIContext?
    private let lock = NSLock()
    private var cachedReady: Bool?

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

    private func prepare(_ ticket: UInt64) throws {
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
                try prepare(ticket)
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

    func develop(data: Data, recipe: FilmRecipe, roll: Roll, frame: Frame,
                 ticket: UInt64, attempt: Int) throws -> FilmRenderer.Output {
        let trace = PerformanceTrace.begin("SpectralDevelop")
        defer { PerformanceTrace.end("SpectralDevelop", trace) }
        lock.lock()
        defer { lock.unlock() }
        // Serialize decoding too: multiple waiting callers must not each allocate a
        // full floating-point frame while another render is using the GPU.
        do {
            try prepare(ticket)
            return try render(data: data, recipe: recipe, roll: roll, frame: frame, ticket: ticket, attempt: attempt)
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

    private func render(data: Data, recipe: FilmRecipe, roll: Roll, frame: Frame,
                        ticket: UInt64, attempt: Int) throws -> FilmRenderer.Output {
        try autoreleasepool {
            guard hc_spk_generation() == ticket else { throw DevelopError.paused }
            guard var linear = try PerformanceTrace.measure("LinearIngest", {
                try Ingest.linearRGB(data: data, longEdge: Self.exportEdge, ticket: ticket)
            }) else { throw DevelopError.decode }
            guard hc_spk_generation() == ticket else { throw DevelopError.paused }
            let json = paramsJSON(recipe: recipe, roll: roll, frame: frame)
            let session: UnsafeMutableRawPointer? = linear.rgb.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                return json.withCString { cjson in
                    PerformanceTrace.measure("SpectralSolve") {
                        hc_spk_open(base, UInt32(linear.width), UInt32(linear.height), cjson)
                    }
                }
            }
            linear.rgb.removeAll(keepingCapacity: false)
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
                                       expectedSize: (linear.width, linear.height))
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
        if let texture, let jpeg = jpeg(texture: texture) {
            return jpeg
        }
        guard hc_spk_generation() == ticket else { throw DevelopError.paused }
        guard let rgba, let data = jpeg(rgba16: UnsafePointer(rgba), width: Int(width),
                                         height: Int(height), stride: Int(stride)) else { throw DevelopError.jpeg }
        return data
    }

    private func resourcesDir() -> String {
        Bundle.main.resourceURL?.appendingPathComponent("engine", isDirectory: true).path ?? ""
    }

    private func paramsJSON(recipe: FilmRecipe, roll: Roll, frame: Frame) -> String {
        let grain = Double(min(2, max(0, roll.grain.resolvedAmount(seed: roll.rollSeed, frame: frame.index))))
        var obj: [String: Any] = [
            "film_stock": FilmCatalog.spkFilm(id: recipe.id),
            "print_stock": FilmCatalog.spkPaper(id: recipe.id, paperId: roll.paperId),
            "scan_film": FilmCatalog.spkScanFilm(id: recipe.id),
            "grain_amount": grain,
            "grain_active": grain > 0.001,
            "preview_long_edge": 2048,
            "film_format_mm": 24,
            "input_color_space": "ProPhoto RGB",
            "input_cctf_decoding": false
        ]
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
            obj["date_imprint_active"] = true
            obj["date_imprint_style"] = "lcd"
            obj["date_imprint_placement"] = "frame"
            obj["date_imprint_corner"] = "br"
            obj["date_imprint_text"] = dateText(frame.shotAt)
            obj["date_imprint_ev"] = 3.5
            obj["date_imprint_size"] = 1.0
        }
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let json = String(data: data, encoding: .utf8) else { return "{}" }
        return json
    }

    private func dateText(_ date: Date) -> String {
        let cal = Calendar.current
        let y = cal.component(.year, from: date) % 100
        let m = cal.component(.month, from: date)
        let d = cal.component(.day, from: date)
        return String(format: "%02d %02d %02d", y, m, d)
    }

    private func jpeg(texture: UnsafeMutableRawPointer) -> Data? {
        let mtl = Unmanaged<MTLTexture>.fromOpaque(texture).takeUnretainedValue()
        let space = CGColorSpace(name: CGColorSpace.rommrgb)
        var options: [CIImageOption: Any] = [:]
        if let space { options[.colorSpace] = space }
        guard var image = CIImage(mtlTexture: mtl, options: options) else { return nil }
        image = image.transformed(by: CGAffineTransform(scaleX: 1, y: -1))
            .transformed(by: CGAffineTransform(translationX: 0, y: image.extent.height))
        return jpeg(image)
    }

    private func jpeg(rgba16: UnsafePointer<UInt16>, width: Int, height: Int, stride: Int) -> Data? {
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
        return jpeg(CIImage(cgImage: cg)) ?? UIImage(cgImage: cg).jpegData(compressionQuality: 0.92)
    }

    private func jpeg(_ image: CIImage) -> Data? {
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
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92]
        )
    }
}
