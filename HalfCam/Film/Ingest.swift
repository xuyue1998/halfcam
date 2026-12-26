import CoreImage
import CoreGraphics
import ImageIO
import UIKit

enum Ingest {
    struct LinearFrame {
        var width: Int
        var height: Int
        enum Storage {
            case bitmap([Float])
            case shared(MTLBuffer)
        }
        var storage: Storage

        // spk_open copies the input before returning. Release it before rendering either tier.
        mutating func consumeRGB<R>(_ body: (UnsafePointer<Float>) -> R?) -> R? {
            defer { storage = .bitmap([]) }
            switch storage {
            case .bitmap(let values):
                return values.withUnsafeBufferPointer { $0.baseAddress.flatMap(body) }
            case .shared(let buffer):
                return withExtendedLifetime(buffer) {
                    body(UnsafePointer(buffer.contents().assumingMemoryBound(to: Float.self)))
                }
            }
        }
    }

    private static let linearProPhoto: CGColorSpace? = {
        let d50: [CGFloat] = [0.9642, 1.0000, 0.8249]
        let black: [CGFloat] = [0, 0, 0]
        let gamma: [CGFloat] = [1, 1, 1]
        let primaries: [CGFloat] = [
            0.7976749, 0.2880402, 0.0000000,
            0.1351917, 0.7118741, 0.0000000,
            0.0313534, 0.0000857, 0.8252100
        ]
        return d50.withUnsafeBufferPointer { wp in
            black.withUnsafeBufferPointer { bp in
                gamma.withUnsafeBufferPointer { gp in
                    primaries.withUnsafeBufferPointer { mp in
                        CGColorSpace(
                            calibratedRGBWhitePoint: wp.baseAddress!,
                            blackPoint: bp.baseAddress,
                            gamma: gp.baseAddress!,
                            matrix: mp.baseAddress
                        )
                    }
                }
            }
        }
    }()

    // Accessed only under SpektraEngine's render lock.
    private static var cachedContext: CIContext?
    static func clearCaches() {
        cachedContext?.clearCaches()
        cachedContext = nil
    }

    private static var context: CIContext {
        if let cachedContext { return cachedContext }
        let options: [CIContextOption: Any] = [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) as Any,
            .outputColorSpace: linearProPhoto as Any,
            .cacheIntermediates: false
        ]
        let context = SpektraEngine.shared.metalDevice.map { CIContext(mtlDevice: $0, options: options) }
            ?? CIContext(options: options)
        cachedContext = context
        return context
    }

    static func linearRGB(data: Data, second: Data? = nil, longEdge: CGFloat, ticket: UInt64) throws -> LinearFrame? {
        guard longEdge.isFinite, longEdge > 0, longEdge <= 8192,
              let first = source(data, longEdge: longEdge) else { return nil }
        guard let second else { return try raster(first, ticket: ticket) }
        guard hc_spk_generation() == ticket else { throw DevelopError.paused }
        guard let other = source(second, longEdge: longEdge) else { return nil }
        // Both images are upright. Fill the first exposure’s gate without stretching.
        // Core Image evaluates this graph in extended linear P3 before one Float raster.
        let gate = first.extent
        let scale = max(gate.width / other.extent.width, gate.height / other.extent.height)
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: gate.midX - other.extent.midX * scale, ty: gate.midY - other.extent.midY * scale)
        let aligned = other.clampedToExtent().transformed(by: transform).cropped(to: gate)
        let composite = first.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: aligned, kCIInputTimeKey: 0.5
        ]).cropped(to: gate)
        return try raster(composite, ticket: ticket)
    }

    private static func source(_ data: Data, longEdge: CGFloat) -> CIImage? {
        let image: CIImage?
        if isRAW(data), let raw = rawLinear(data: data, longEdge: longEdge) {
            image = raw
        } else {
            image = CIImage(data: data, options: [.applyOrientationProperty: true])
        }
        guard let image else { return nil }
        return scaled(image, longEdge: longEdge)
    }

    private static func isRAW(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let header = [UInt8](data.prefix(12))
        if header[0] == 0xFF, header[1] == 0xD8 { return false }
        if data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) { return false }
        if header[0] == 0x89, header[1] == 0x50, header[2] == 0x4E, header[3] == 0x47 { return false }
        return true
    }

    private static func rawLinear(data: Data, longEdge: CGFloat) -> CIImage? {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: nil) else { return nil }
        if #available(iOS 27, *) {
            let supported = filter.supportedDecoderVersions
            let original = filter.decoderVersion
            if let preferred = [CIRAWDecoderVersion.version9DNG, .version9].first(where: supported.contains),
               preferred != original {
                // Changing decoders can reset adjustments. Apply them after selection.
                filter.decoderVersion = preferred
                if let image = adjustedRAW(filter, data: data, longEdge: longEdge) { return image }
                filter.decoderVersion = original
            }
        }
        return adjustedRAW(filter, data: data, longEdge: longEdge)
    }

    private static func adjustedRAW(_ filter: CIRAWFilter, data: Data, longEdge: CGFloat) -> CIImage? {
        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        filter.isGamutMappingEnabled = false
        filter.localToneMapAmount = 0
        filter.extendedDynamicRangeAmount = 0
        if let native = nativeLongEdge(data), native > longEdge, native > 0 {
            filter.scaleFactor = Float(longEdge / native)
        }
        return filter.outputImage
    }

    private static func nativeLongEdge(_ data: Data) -> CGFloat? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let w = props[kCGImagePropertyPixelWidth] as? CGFloat ?? CGFloat((props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0)
        let h = props[kCGImagePropertyPixelHeight] as? CGFloat ?? CGFloat((props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0)
        let long = max(w, h)
        return long > 0 ? long : nil
    }

    private static func scaled(_ image: CIImage, longEdge: CGFloat) -> CIImage? {
        guard !image.extent.isInfinite, !image.extent.isNull,
              image.extent.width.isFinite, image.extent.height.isFinite,
              image.extent.width > 0, image.extent.height > 0 else { return nil }
        let long = max(image.extent.width, image.extent.height)
        guard long > longEdge, long > 0 else { return image }
        let s = longEdge / long
        return image.transformed(by: CGAffineTransform(scaleX: s, y: s))
    }

    private static func rasterSize(_ rect: CGRect) -> (Int, Int)? {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0,
              rect.width <= 8192, rect.height <= 8192 else { return nil }
        let w = Int(rect.width)
        let h = Int(rect.height)
        let pixels = w * h
        guard w > 0, h > 0, pixels <= 4096 * 4096 else { return nil }
        return (w, h)
    }

    private static func raster(_ image: CIImage, ticket: UInt64) throws -> LinearFrame? {
        let rect = image.extent.integral
        guard let (w, h) = rasterSize(rect), let space = linearProPhoto else { return nil }
        let pixels = w * h
        // Wait for GPU completion before packing RGB in place.
        func render(_ target: CIRenderDestination) throws {
            target.colorSpace = space
            target.isFlipped = true
            guard hc_spk_generation() == ticket else { throw DevelopError.paused }
            do {
                let task = try context.startTask(toRender: image, from: rect, to: target, at: .zero)
                _ = try task.waitUntilCompleted()
            } catch let error as NSError {
                if error.domain == MTLCommandBufferErrorDomain {
                    if error.code == MTLCommandBufferError.Code.notPermitted.rawValue { throw DevelopError.permission }
                    if error.code == MTLCommandBufferError.Code.outOfMemory.rawValue { throw DevelopError.memory }
                }
                throw DevelopError.ingest
            }
        }

        // A linear Metal texture lets Core Image write straight into the storage
        // used by the RGB packer. Keep the bitmap path for unsupported strides.
        let stride = w * MemoryLayout<Float>.stride * 4
        #if !targetEnvironment(simulator)
        if let device = SpektraEngine.shared.metalDevice,
           stride.isMultiple(of: max(1, device.minimumLinearTextureAlignment(for: .rgba32Float))),
           let buffer = device.makeBuffer(length: stride * h, options: .storageModeShared) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float,
                width: w, height: h, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            if let texture = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: stride) {
                try render(CIRenderDestination(mtlTexture: texture, commandBuffer: nil))
                hc_pack_rgbaf_to_rgb(buffer.contents().assumingMemoryBound(to: Float.self), UInt32(pixels))
                return LinearFrame(width: w, height: h, storage: .shared(buffer))
            }
        }

        #endif
        var rgb = [Float](repeating: 0, count: pixels * 4)
        let ok = try rgb.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            try render(CIRenderDestination(bitmapData: base, width: w, height: h,
                                           bytesPerRow: stride, format: .RGBAf))
            return true
        }
        guard ok else { return nil }
        rgb.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            hc_pack_rgbaf_to_rgb(base, UInt32(pixels))
        }
        rgb.removeLast(pixels)
        return LinearFrame(width: w, height: h, storage: .bitmap(rgb))
    }
}
