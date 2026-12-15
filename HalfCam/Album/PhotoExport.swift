import ImageIO
import os
import Photos
import UniformTypeIdentifiers
import UIKit

enum PhotoExport {
    static let batchSize = 6
    static let batchByteLimit = 24 * 1024 * 1024
    private static let composeWork = BoundedWorkQueue(name: "halfcam.export.compose", maximumConcurrentOperations: 1)
    private static let maximumSourcePixels = 4096 * 4096
    private static let maximumCanvasPixels = 32 * 1024 * 1024

    static func composeJPEG(urls: [URL], rebates: [String] = [], filmBorder: Bool = false) async -> Data? {
        let trace = PerformanceTrace.begin("ComposeExport")
        defer { PerformanceTrace.end("ComposeExport", trace) }
        return await composeWork.run {
            compose(urls: urls, rebates: rebates, filmBorder: filmBorder)
        } ?? nil
    }

    private static func compose(urls: [URL], rebates: [String], filmBorder: Bool) -> Data? {
        return autoreleasepool {
            guard !urls.isEmpty, urls.count <= 2 else { return nil }
            if filmBorder {
                let sources = urls.compactMap(readSource)
                guard sources.count == urls.count,
                      let layout = stripLayout(sources.map(\.size)),
                      let jpeg = makeStripJPEG(sources, layout: layout, rebates: rebates) else { return nil }
                return FilmRenderer.stampExport(jpeg, likeURL: urls[0], useOutputDimensions: true,
                                                includeGPS: urls.count == 1)
            }
            if urls.count == 1, let data = try? Data(contentsOf: urls[0]), !data.isEmpty { return data }
            let images = urls.compactMap { ImageStore.decodeExport($0, maxSide: 1600) }
            guard images.count == urls.count else { return nil }
            let composed = stitch(images)
            guard let jpeg = composed.jpegData(compressionQuality: 0.92) else { return nil }
            return FilmRenderer.stampExport(jpeg, likeURL: urls[0], includeGPS: urls.count == 1)
        }
    }

    private static func exportRenderer(size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        // Export dimensions are pixels, not points on the current (2x/3x) screen.
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    private static func stitch(_ images: [UIImage]) -> UIImage {
        let h: CGFloat = 1600
        let w: CGFloat = h * 3 / 4
        let gap: CGFloat = images.count > 1 ? 10 : 0
        let canvas = CGSize(width: w * CGFloat(images.count) + gap * CGFloat(max(0, images.count - 1)), height: h)
        let renderer = exportRenderer(size: canvas)
        return renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: canvas))
            for (i, img) in images.enumerated() {
                img.draw(in: CGRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: h))
            }
        }
    }

    private struct Source {
        let image: CGImageSource
        let size: CGSize
    }

    private static func readSource(_ url: URL) -> Source? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let image = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(image) == 1,
              CGImageSourceGetStatus(image) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height),
              width * height <= maximumSourcePixels else { return nil }
        // ImageIO can decode a truncated JPEG with the missing area filled in.
        // Positives written by the app always end with the JPEG EOI marker.
        if CGImageSourceGetType(image) as String? == UTType.jpeg.identifier, !hasJPEGEndMarker(url) {
            return nil
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        guard (1...8).contains(orientation) else { return nil }
        let size = orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        return Source(image: image, size: size)
    }

    static func hasJPEGEndMarker(_ url: URL) -> Bool {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            guard size >= 4 else { return false }
            try file.seek(toOffset: size - 2)
            return try file.read(upToCount: 2) == Data([0xff, 0xd9])
        } catch {
            return false
        }
    }

    private struct StripLayout {
        let canvas: CGSize
        let photos: [CGRect]
        let edge: CGFloat
        let scale: CGFloat
    }

    private static func stripLayout(_ sizes: [CGSize]) -> StripLayout? {
        guard let photoH = sizes.map(\.height).max() else { return nil }
        let scale = photoH / 237
        let edge = max(1, (30 * scale).rounded())
        let gap = max(1, (2 * scale).rounded())
        let canvas = CGSize(
            width: sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(sizes.count - 1),
            height: photoH + edge * 2
        )
        let pixels = Int(canvas.width * canvas.height)
        guard canvas.width <= 16384, canvas.height <= 16384, pixels <= maximumCanvasPixels else { return nil }
        #if !targetEnvironment(simulator)
        let largestSource = sizes.map { Int($0.width * $0.height) }.max() ?? 0
        // Allow for the canvas, image encoding, and one decoded input at a time.
        let workingBytes = (pixels + largestSource) * 8 + 64 * 1024 * 1024
        guard os_proc_available_memory() >= workingBytes else { return nil }
        #endif
        var x: CGFloat = 0
        let photos = sizes.map { size in
            defer { x += size.width + gap }
            return CGRect(x: x, y: edge + ((photoH - size.height) / 2).rounded(.down),
                          width: size.width, height: size.height)
        }
        return StripLayout(canvas: canvas, photos: photos, edge: edge, scale: scale)
    }

    private static func makeStripJPEG(_ sources: [Source], layout: StripLayout, rebates: [String]) -> Data? {
        autoreleasepool {
            let canvas = layout.canvas
            let width = Int(canvas.width)
            let height = Int(canvas.height)
            guard let space = CGColorSpace(name: CGColorSpace.displayP3),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.translateBy(x: 0, y: canvas.height)
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            let base = UIColor(red: 0.07, green: 0.055, blue: 0.04, alpha: 1)
            context.setFillColor(base.cgColor)
            context.fill(CGRect(origin: .zero, size: canvas))
            for (source, rect) in zip(sources, layout.photos) {
                let drawn = autoreleasepool {
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: Int(max(rect.width, rect.height))
                    ]
                    guard let image = CGImageSourceCreateThumbnailAtIndex(source.image, 0, options as CFDictionary),
                          CGImageSourceGetStatusAtIndex(source.image, 0) == .statusComplete,
                          image.width == Int(rect.width), image.height == Int(rect.height) else { return false }
                    UIImage(cgImage: image).draw(in: rect)
                    return true
                }
                guard drawn else { return nil }
            }
            drawEdge(canvas: canvas, y: 0, height: layout.edge, scale: layout.scale,
                     rebates: rebates, centers: layout.photos.map(\.midX), mark: nil)
            drawEdge(canvas: canvas, y: canvas.height - layout.edge, height: layout.edge, scale: layout.scale,
                     rebates: [], centers: [], mark: "HALFCAM")
            guard let image = context.makeImage() else { return nil }
            return UIImage(cgImage: image).jpegData(compressionQuality: 0.92)
        }
    }

    private static func drawEdge(
        canvas: CGSize,
        y: CGFloat,
        height: CGFloat,
        scale: CGFloat,
        rebates: [String],
        centers: [CGFloat],
        mark: String?
    ) {
        let holeW = 13.5 * scale
        let holeH = 9.4 * scale
        let pitch = 23 * scale
        let top = mark == nil
        let leftover = height - holeH
        // Top: holes sit toward the outer edge. Bottom: same, so HALFCAM can
        // live in the inner black rebate and never sit on a perforation.
        let holeY = y + (top ? leftover * 0.42 : leftover * 0.78)
        let fill = UIColor(red: 0.93, green: 0.90, blue: 0.82, alpha: 1)
        let rim = UIColor(red: 0.22, green: 0.18, blue: 0.12, alpha: 1)
        var x = -holeW * 0.45
        while x < canvas.width {
            let rect = CGRect(x: x, y: holeY, width: holeW, height: holeH)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 1.8 * scale)
            fill.setFill()
            path.fill()
            rim.setStroke()
            path.lineWidth = 0.7 * scale
            path.stroke()
            let inner = CGRect(x: rect.minX + 1.6 * scale, y: rect.minY + 0.6 * scale, width: rect.width - 3.2 * scale, height: 2.4 * scale)
            UIColor.white.withAlphaComponent(0.22).setFill()
            UIBezierPath(ovalIn: inner).fill()
            x += pitch
        }
        let ink = UIColor(red: 0.86, green: 0.62, blue: 0.18, alpha: 0.92)
        if top {
            let font = UIFont.monospacedSystemFont(ofSize: 9 * scale, weight: .medium)
            for (code, cx) in zip(rebates, centers) {
                drawCentered(code, at: CGPoint(x: cx, y: y + height - font.lineHeight - 1.5 * scale), font: font, color: ink)
            }
        }
        if let mark {
            let font = UIFont.monospacedSystemFont(ofSize: 8.2 * scale, weight: .medium)
            let gap = 1.2 * scale
            let band = holeY - y
            let textY = y + max(gap, (band - font.lineHeight) * 0.5)
            drawCentered(
                mark,
                at: CGPoint(x: canvas.width / 2, y: min(textY, holeY - font.lineHeight - gap)),
                font: font,
                color: ink
            )
        }
    }

    private static func drawCentered(_ text: String, at origin: CGPoint, font: UIFont, color: UIColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .kern: font.pointSize * 0.12
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: origin.x - size.width / 2, y: origin.y), withAttributes: attrs)
    }

    enum Outcome {
        case saved(Int, [String])
        case noPrints
        case noPermission
        case failed
    }

    static func saveJPEGs(_ payloads: [Data]) async -> Outcome {
        guard !Task.isCancelled, payloads.count <= batchSize else { return .failed }
        guard payloads.contains(where: { !$0.isEmpty }) else { return .noPrints }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return .noPermission }
        let box = IdentifierBox()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                var ids: [String] = []
                ids.reserveCapacity(payloads.count)
                for data in payloads {
                    guard !data.isEmpty else {
                        ids.append("")
                        continue
                    }
                    let req = PHAssetCreationRequest.forAsset()
                    req.addResource(with: .photo, data: data, options: nil)
                    ids.append(req.placeholderForCreatedAsset?.localIdentifier ?? "")
                }
                box.ids = ids
            }
            let saved = payloads.filter { !$0.isEmpty }.count
            return .saved(saved, box.ids)
        } catch {
            return .failed
        }
    }

    static func liveAssetIds(_ ids: [String]) -> Set<String> {
        let unique = Array(Set(ids.filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return [] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: unique, options: nil)
        var live: Set<String> = []
        live.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            live.insert(asset.localIdentifier)
        }
        return live
    }

    @MainActor
    static func toast(_ outcome: Outcome) -> String {
        switch outcome {
        case .saved: L("已倒进系统相册")
        case .noPrints: L("没有成片")
        case .noPermission: L("没有相册权限")
        case .failed: L("倒出失败")
        }
    }
}

private final class IdentifierBox: @unchecked Sendable {
    var ids: [String] = []
}
