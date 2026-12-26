import CoreText
import ImageIO
import os
import Photos
import UniformTypeIdentifiers
import UIKit

/// The worker holds a snapshot only while looking up Photos identifiers.
/// Apply the missing IDs to live frames so an export during the scan survives.
struct ExportAudit: Sendable {
    var missing = Set<String>()
    var affected = Set<UUID>()

    static func scan(_ rolls: [Roll], fetch: (Set<String>) -> Set<String>) -> Self {
        var ids = Set<String>()
        for roll in rolls {
            guard !Task.isCancelled else { return Self() }
            for frame in roll.frames {
                ids.formUnion(frame.exportedAssetIds)
                ids.formUnion(frame.exportedPairAssetIds)
            }
        }
        ids.remove("")
        guard !ids.isEmpty, !Task.isCancelled else { return Self() }
        ids.subtract(fetch(ids))
        guard !ids.isEmpty, !Task.isCancelled else { return Self() }
        var result = Self(missing: ids)
        for roll in rolls {
            guard !Task.isCancelled else { return Self() }
            if roll.frames.contains(where: {
                !ids.isDisjoint(with: $0.exportedAssetIds) || !ids.isDisjoint(with: $0.exportedPairAssetIds)
            }) {
                result.affected.insert(roll.id)
            }
        }
        return result
    }

    func apply(to roll: inout Roll) -> Bool {
        var changed = false
        for i in roll.frames.indices {
            let singles = roll.frames[i].exportedAssetIds
            if !missing.isDisjoint(with: singles) {
                let kept = singles.filter { !missing.contains($0) }
                roll.frames[i].exportedAssetIds = kept
                if kept.isEmpty { roll.frames[i].exported = false }
                changed = true
            }
            let pairs = roll.frames[i].exportedPairAssetIds
            if !missing.isDisjoint(with: pairs) {
                roll.frames[i].exportedPairAssetIds = pairs.filter { !missing.contains($0) }
                changed = true
            }
        }
        return changed
    }
}

enum PhotoExport {
    static let batchSize = 6
    static let batchByteLimit = 24 * 1024 * 1024
    private static let composeWork = BoundedWorkQueue(name: "halfcam.export.compose", maximumConcurrentOperations: 1)
    private static let maximumSourcePixels = 4096 * 4096
    private static let maximumCanvasPixels = 32 * 1024 * 1024

    // Reserve room for source decoding, the destination bitmap and encoder scratch buffers.
    static var highResolutionAvailable: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        os_proc_available_memory() >= 512 * 1024 * 1024
        #endif
    }

    static func composePrint(urls: [URL], marks: FilmEdgeMarks, filmBorder: Bool, paper: PrintPaper? = nil,
                             note: PrintNote = .text(""), forSharing: Bool = false) async -> Data? {
        let trace = PerformanceTrace.begin("ComposeExport")
        defer { PerformanceTrace.end("ComposeExport", trace) }
        return await composeWork.run {
            guard let data = compose(urls: urls, marks: marks, filmBorder: filmBorder, paper: paper, note: note,
                                     forSharing: forSharing) else { return nil as Data? }
            // Shared PNGs are freshly rendered without source metadata.
            return forSharing && paper?.transparent != true ? FilmRenderer.removingGPS(data) : data
        } ?? nil
    }

    static func paperPreview(urls: [URL], artwork: PrintArtwork, face: PrintArtwork.Face,
                             limit: CGFloat = 960) async -> UIImage? {
        await composeWork.run {
            let sources = urls.compactMap(readSource)
            guard !sources.isEmpty, sources.count == artwork.marks.indices.count else { return nil as UIImage? }
            return renderPaper(sources, artwork: artwork, face: face, limit: limit)
        } ?? nil
    }

    private static func renderPaper(_ sources: [Source], artwork: PrintArtwork, face: PrintArtwork.Face,
                                    limit: CGFloat? = nil) -> UIImage? {
        guard let layout = stripLayout(sources.map(\.size), bordered: false) else { return nil }
        let bounds = artwork.bounds(face)
        let budget: CGFloat = highResolutionAvailable ? 18_000_000 : 5_000_000
        let scale = min(layout.canvas.width / artwork.picture.width,
                        sqrt(budget / (bounds.width * bounds.height)),
                        (limit ?? 6400) / max(bounds.width, bounds.height))
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        return bitmap(size, transparent: artwork.paper.transparent) { context in
            artwork.draw(in: context, size: size, face: face) { picture in
                context.setFillColor(UIColor.black.cgColor)
                context.fill(picture)
                let sx = picture.width / layout.canvas.width
                let sy = picture.height / layout.canvas.height
                for (source, box) in zip(sources, layout.photos) {
                    let rect = CGRect(x: picture.minX + box.minX * sx, y: picture.minY + box.minY * sy,
                                      width: box.width * sx, height: box.height * sy)
                    guard drawSource(source, in: context, box: rect, scale: scale) else { return false }
                }
                return true
            }
        }
    }

    private static func compose(urls: [URL], marks: FilmEdgeMarks, filmBorder: Bool, paper: PrintPaper?, note: PrintNote,
                                forSharing: Bool) -> Data? {
        return autoreleasepool {
            guard !urls.isEmpty, urls.count <= 2 else { return nil }
            let sources = urls.compactMap(readSource)
            guard sources.count == urls.count, marks.indices.count == urls.count else { return nil }
            if !filmBorder, urls.count == 1, paper?.hasBack != true, sources[0].size.width * 4 == sources[0].size.height * 3,
               CGImageSourceGetType(sources[0].image) as String? == UTType.jpeg.identifier,
               let data = try? Data(contentsOf: urls[0]), !data.isEmpty { return data }
            let encoded: Data?
            if let paper, paper.hasBack {
                let artwork = PrintArtwork(paper: paper, marks: marks, note: note)
                guard let image = renderPaper(sources, artwork: artwork, face: .output) else { return nil }
                encoded = paper.transparent ? image.pngData() : image.jpegData(compressionQuality: 0.98)
                if paper.transparent && forSharing { return encoded }
            } else {
                guard let layout = stripLayout(sources.map(\.size), bordered: filmBorder) else { return nil }
                encoded = makeStripJPEG(sources, layout: layout, marks: filmBorder ? marks : nil)
            }
            guard let encoded else { return nil }
            return FilmRenderer.stampExport(encoded, likeURL: urls[0], useOutputDimensions: true,
                                            pairedWith: urls.count == 2 ? urls[1] : nil)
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
    }

    private static func stripLayout(_ sizes: [CGSize], bordered: Bool) -> StripLayout? {
        let film = FilmGeometry(count: sizes.count, bordered: bordered)
        var maxPixels = maximumCanvasPixels
        #if !targetEnvironment(simulator)
        let sourceBudget = (sizes.map { Int($0.width * $0.height) }.max() ?? 0) * 8
        let available = Int(clamping: os_proc_available_memory())
        let spare = available - sourceBudget - 64 * 1024 * 1024
        guard spare > 0 else { return nil }
        maxPixels = min(maxPixels, spare / 8)
        #endif
        guard let canvas = film.pixelSize(for: sizes, maxPixels: maxPixels),
              canvas.width <= 16384, canvas.height <= 16384,
              Int(canvas.width * canvas.height) <= maxPixels else { return nil }
        return StripLayout(canvas: canvas, photos: sizes.indices.map { film.photo($0, in: canvas) })
    }

    private static func makeStripJPEG(_ sources: [Source], layout: StripLayout, marks: FilmEdgeMarks?) -> Data? {
        bitmap(layout.canvas) { context in
            let canvas = layout.canvas
            let base = marks == nil ? UIColor.black : FilmEdgeMarks.base
            context.setFillColor(base.cgColor)
            context.fill(CGRect(origin: .zero, size: canvas))
            for (source, box) in zip(sources, layout.photos) {
                let drawn = drawSource(source, in: context, box: box, scale: 1)
                guard drawn else { return false }
            }
            marks?.draw(in: context, size: canvas, compact: false)
            return true
        }?.jpegData(compressionQuality: 0.98)
    }

    // Decode one positive at its printed size, then release it before the next.
    private static func drawSource(_ source: Source, in context: CGContext, box: CGRect, scale: CGFloat) -> Bool {
        autoreleasepool {
            let rect = FilmGeometry.filled(source.size, in: box)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(ceil(max(rect.width, rect.height) * scale))
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source.image, 0, options as CFDictionary),
                  CGImageSourceGetStatusAtIndex(source.image, 0) == .statusComplete,
                  image.width > 0, image.height > 0 else { return false }
            context.saveGState()
            context.interpolationQuality = .high
            context.clip(to: box)
            UIImage(cgImage: image).draw(in: rect)
            context.restoreGState()
            return true
        }
    }

    private static func bitmap(_ canvas: CGSize, transparent: Bool = false, draw: (CGContext) -> Bool) -> UIImage? {
        autoreleasepool {
            let width = Int(canvas.width)
            let height = Int(canvas.height)
            let alpha = transparent ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast
            guard width > 0, height > 0, width * height <= maximumCanvasPixels,
                  let space = CGColorSpace(name: CGColorSpace.displayP3),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: alpha.rawValue) else { return nil }
            context.translateBy(x: 0, y: canvas.height)
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            guard draw(context), let image = context.makeImage() else { return nil }
            return UIImage(cgImage: image)
        }
    }

    static func contactPreview(_ sheet: ContactSheet, index: Int, options: ContactOutput? = nil,
                               scale: CGFloat = 1) async -> UIImage? {
        guard sheet.pages.indices.contains(index) else { return nil }
        return await composeWork.run {
            renderContact(sheet, page: sheet.pages[index], options: options, scale: scale)
        } ?? nil
    }

    private static func renderContact(_ sheet: ContactSheet, page: ContactPage,
                                      options: ContactOutput?, scale: CGFloat) -> UIImage? {
        let height = options?.height(page) ?? page.height
        return bitmap(CGSize(width: 1500 * scale, height: ceil(height * scale))) { context in
            context.scaleBy(x: scale, y: scale)
            return sheet.compose(page, options: options, in: context) { url, box, local in
                autoreleasepool {
                    guard let source = readSource(url) else { return false }
                    return drawSource(source, in: context, box: box, scale: scale * local)
                }
            }
        }
    }

    static func contactJPEGs(_ sheet: ContactSheet, options: ContactOutput) async -> [Data]? {
        var payloads: [Data] = []
        for page in sheet.pages {
            let height = options.height(page)
            let scales: [CGFloat] = highResolutionAvailable ? [4, 3.5, 3, 2.5] : []
            let scale = scales.first {
                1500 * $0 * ceil(height * $0) <= CGFloat(maximumCanvasPixels)
            } ?? 2
            // Keep the full bitmap (up to 128 MiB) inside one serial job.
            // Queuing encoding separately lets another render overlap its lifetime.
            guard !Task.isCancelled else { return nil }
            let encoded = await composeWork.run {
                renderContact(sheet, page: page, options: options, scale: scale)?.jpegData(compressionQuality: 0.98)
            } ?? nil
            guard let jpeg = encoded, !jpeg.isEmpty else { return nil }
            payloads.append(jpeg)
        }
        return payloads
    }

    static func saveContactSheet(_ sheet: ContactSheet, options: ContactOutput) async -> Outcome {
        guard !sheet.pages.isEmpty else { return .noPrints }
        guard let payloads = await contactJPEGs(sheet, options: options) else { return .failed }
        // Commit all pages together. Contact sheets do not satisfy print exports.
        return await saveJPEGs(payloads)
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
        // Saving a print does not require access to the user's other photos.
        // Existing read/write grants are still used for optional reconciliation.
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .noPermission }
        // The user may have cancelled the export while the system prompt was open.
        guard !Task.isCancelled else { return .failed }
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

    static func liveAssetIds(_ ids: Set<String>) -> Set<String> {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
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

/// A backlit carrier for loose half-frame positives. All distances are in
/// the same units as FilmGeometry. The last pocket row stays centred.
struct ClipMount {
    let count: Int
    let columns: Int
    let rows: Int
    let size: CGSize
    static let top: CGFloat = 92
    static let step: CGFloat = 214
    static let stride: CGFloat = 330
    static let tile = CGSize(width: 190, height: 300)

    private let highResolution: Bool
    init(count: Int, highResolution: Bool = true) {
        self.highResolution = highResolution
        precondition(count > 0)
        self.count = count
        // A five-frame sheet needs three pockets across. Two would leave
        // a lone frame on a third row and push the sheet off a phone screen.
        let preferred = count <= 6 ? [1, 2, 3, 2, 3, 3][count - 1]
            : Int((Double(count) * 1.22).squareRoot().rounded())
        columns = min(6, preferred)
        rows = (count + columns - 1) / columns
        size = CGSize(width: 60 + CGFloat(columns) * Self.step,
                      height: Self.top + CGFloat(rows) * Self.stride + 34)
    }

    func rect(_ index: Int) -> CGRect {
        let row = index / columns
        let used = min(columns, count - row * columns)
        let x = (size.width - CGFloat(used) * Self.step) / 2 + 12 + CGFloat(index % columns) * Self.step
        return CGRect(x: x, y: Self.top + CGFloat(row) * Self.stride + 15, width: Self.tile.width, height: Self.tile.height)
    }

    var scale: CGFloat {
        let edge = max(size.width, size.height)
        guard highResolution else { return min(8, 4608 / edge) }
        let budget = sqrt(CGFloat(32 * 1024 * 1024) / ((size.width + 1) * (size.height + 1)))
        return min(12, 6400 / edge, budget)
    }
    var canvas: CGSize { CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale)) }
    static func tilt(_ index: Int) -> CGFloat {
        [-0.005, 0.003, -0.002, 0.004, -0.003, 0.005, 0.001][index % 7]
    }
}

extension PhotoExport {
    struct ClipSource: Sendable {
        let url: URL
        let marks: FilmEdgeMarks
    }

    static func clipPrint(_ sources: [ClipSource]) async -> Data? {
        guard (1...SelectionClip.limit).contains(sources.count) else { return nil }
        let mount = ClipMount(count: sources.count, highResolution: highResolutionAvailable)
        return await composeWork.run {
            bitmap(mount.canvas) { c in
                c.scaleBy(x: mount.scale, y: mount.scale)
                ViewingTable.draw(mount, in: c)
                for (index, item) in sources.enumerated() {
                    guard !Task.isCancelled, item.marks.indices.count == 1 else { return false }
                    let rect = mount.rect(index)
                    c.saveGState()
                    defer { c.restoreGState() }
                    c.translateBy(x: rect.midX, y: rect.midY)
                    c.rotate(by: ClipMount.tilt(index))
                    c.translateBy(x: -rect.width / 2, y: -rect.height / 2)
                    ViewingTable.filmBase(in: c)
                    let photo = FilmGeometry(count: 1, bordered: true).photo(0, in: rect.size)
                    let drawn = autoreleasepool {
                        guard let source = readSource(item.url) else { return false }
                        return drawSource(source, in: c, box: photo, scale: mount.scale)
                    }
                    guard drawn else { return false }
                    item.marks.draw(in: c, size: rect.size, compact: false, backlit: true)
                    ViewingTable.reflection(in: c)
                }
                return true
            }?.jpegData(compressionQuality: 0.98)
        } ?? nil
    }
}

/// Shared Core Graphics artwork for the interactive table and its exported image.
enum ViewingTable {
    private static func tone(_ white: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        UIColor(white: white, alpha: alpha).cgColor
    }

    private static func path(_ box: CGRect, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private static func ramp(_ c: CGContext, _ box: CGRect, _ colors: [CGColor],
                             radius: CGFloat = 0, horizontal: Bool = false) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.displayP3),
                                        colors: colors as CFArray, locations: nil) else { return }
        c.saveGState()
        c.addPath(path(box, radius))
        c.clip()
        c.drawLinearGradient(gradient, start: box.origin,
                             end: horizontal ? CGPoint(x: box.maxX, y: box.minY) : CGPoint(x: box.minX, y: box.maxY),
                             options: [.drawsAfterEndLocation])
        c.restoreGState()
    }

    private static func grain(_ c: CGContext, _ box: CGRect, pitch: CGSize, opacity: CGFloat) {
        guard let tile = FilmEdgeMarks.grain else { return }
        c.saveGState()
        c.clip(to: box)
        c.setAlpha(opacity)
        c.draw(tile, in: CGRect(origin: .zero, size: pitch), byTiling: true)
        c.restoreGState()
    }

    private static func shadow(_ c: CGContext, _ y: CGFloat, _ blur: CGFloat, _ opacity: CGFloat) {
        let scale = hypot(c.ctm.a, c.ctm.b)
        c.setShadow(offset: CGSize(width: 0.32 * y * scale, height: -y * scale),
                    blur: blur * scale, color: tone(0, opacity))
    }

    static func draw(_ mount: ClipMount, in c: CGContext) {
        let w = mount.size.width, h = mount.size.height
        let base = CGRect(origin: .zero, size: mount.size)
        c.saveGState()
        defer { c.restoreGState() }
        // Anodised rim, the dark gasket, then the diffuser behind the sleeve.
        ramp(c, base.insetBy(dx: -1, dy: -1), [tone(0.23),tone(0.36),tone(0.19),tone(0.3),tone(0.16)], horizontal: true)
        grain(c, base, pitch: CGSize(width: 620, height: 58), opacity: 0.095)
        ramp(c, CGRect(x: 0, y: 0, width: w, height: 2),
             [tone(0, 0.42), tone(1, 0.48), tone(1, 0)])
        let lip = CGRect(x: 14, y: 47, width: w - 28, height: h - 61)
        ramp(c, lip.insetBy(dx: -2, dy: -2), [tone(0.06),tone(0.65)], radius: 11)
        ramp(c, lip, [tone(0.025),tone(0.1)], radius: 9)
        let panel = lip.insetBy(dx: 4, dy: 4)
        let white = UIColor(red: 1, green: 0.992, blue: 0.942, alpha: 1).cgColor
        let edge = UIColor(red: 0.765, green: 0.787, blue: 0.764, alpha: 1).cgColor
        ramp(c, panel, [edge, white, white, white, edge], radius: 6, horizontal: true)
        c.saveGState()
        c.addPath(path(panel, 6))
        c.clip()
        ramp(c, CGRect(x: 18, y: 51, width: w - 36, height: 29), [tone(0,0.47),tone(0,0.09),tone(0,0)])
        ramp(c, CGRect(x: 18, y: h-38, width: w - 36, height: 20), [tone(0,0),tone(0,0.08),tone(0,0.4)])
        for x in [CGFloat(18), w - 32] {
            var shade = [tone(0,0.37),tone(0,0.06),tone(0,0)]
            if x > 18 { shade.reverse() }
            ramp(c, CGRect(x: x, y: 51, width: 14, height: panel.height), shade, horizontal: true)
        }
        grain(c, panel, pitch: CGSize(width: 96, height: 96), opacity: 0.032)
        c.restoreGState()
        let sleeve = CGRect(x: 29, y: 69, width: w-58, height: h-99)
        c.saveGState()
        shadow(c, 1.5, 3, 0.42)
        c.setStrokeColor(tone(0.45,0.66))
        c.setLineWidth(0.72)
        c.addPath(path(sleeve, 2))
        c.strokePath()
        c.restoreGState()
        c.setStrokeColor(tone(1,0.92))
        c.stroke(sleeve.insetBy(dx: 1, dy: 1), width: 1)
        // Heat-welded ribs run between the transparent pockets.
        for row in 0...mount.rows {
            let y = ClipMount.top + CGFloat(row) * ClipMount.stride
            let rib = CGRect(x: 30, y: y - 2, width: w-60, height: 4)
            ramp(c, rib, [tone(0.18,0.36), tone(1,0.92), tone(0.6,0.21),tone(0.24,0.32)])
            c.saveGState()
            c.setLineDash(phase: 0, lengths: [1.6, 2])
            c.setStrokeColor(tone(0.35,0.4))
            c.setLineWidth(0.85)
            c.move(to: CGPoint(x: 31, y: y))
            c.addLine(to: CGPoint(x: w-31, y: y))
            c.strokePath()
            c.restoreGState()
            guard row < mount.rows else { continue }
            let first = row * mount.columns
            for col in 1..<min(mount.columns, mount.count - first) {
                let x = mount.rect(first + col).minX - 12
                ramp(c, CGRect(x: x-1.4, y: y+2, width: 2.8, height: ClipMount.stride-4),
                     [tone(0.22,0.28),tone(1,0.97),tone(0.45,0.29)], horizontal: true)
            }
        }
        for x in [CGFloat(22), w-22] {
            c.saveGState()
            c.translateBy(x: x, y: 23)
            let screw = CGRect(x: -6, y: -6, width: 12, height: 12)
            // Countersink, polished rim and flat brushed head.
            ramp(c, screw.insetBy(dx: -1.6, dy: -1.6), [tone(0.06), tone(0.63)], radius: 7.6)
            ramp(c, screw.insetBy(dx: -0.9, dy: -0.9), [tone(0.02), tone(0.13)], radius: 6.9)
            ramp(c, screw, [tone(0.9),tone(0.43),tone(0.21),tone(0.5)], radius: 6)
            let head = screw.insetBy(dx: 0.65, dy: 0.65)
            ramp(c, head, [tone(0.48),tone(0.67),tone(0.35),tone(0.28)], radius: 5.35)
            c.addPath(path(head, 5.35))
            c.clip()
            grain(c, head, pitch: CGSize(width: 23, height: 9), opacity: 0.1)
            c.rotate(by: x == 22 ? -0.54 : 1.06)
            ramp(c, CGRect(x: -4.8, y: -1, width: 9.6, height: 2), [tone(0.03),tone(0.06),tone(0.7)], radius: 0.7)
            c.restoreGState()
        }
        engraving(c, width: w)
        clamp(c, width: w)
    }

    // Align the centre of the capital letters with the screw heads.
    private static let cap: CGFloat = 16
    private static let wordmark = wordmarkPath()

    private static func wordmarkPath() -> CGPath? {
        let cut = CGMutablePath()
        var x: CGFloat = 0
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 24, nil)
        let factor = cap / CTFontGetCapHeight(font)
        for var letter in "HALF CAM".utf16 {
            if letter == 32 { x += 6; continue }
            var glyph: CGGlyph = 0
            guard CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1),
                  let outline = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
            let bounds = outline.boundingBoxOfPath
            let transform = CGAffineTransform(a: factor, b: 0, c: 0, d: -factor,
                                              tx: x - bounds.minX * factor, ty: cap)
            cut.addPath(outline, transform: transform)
            x += bounds.width * factor + 2.7
        }
        return cut.copy()
    }

    private static func engraving(_ c: CGContext, width: CGFloat) {
        let compact = width < 400
        guard let cut = wordmark else { return }
        let length = cut.boundingBoxOfPath.width
        let scale = min((compact ? 47 : width * 0.17) / length, 1.22)
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: compact ? 36 : 43, y: 23 - cap * scale / 2)
        c.scaleBy(x: scale, y: scale)

        // The lower lip catches light while the upper wall shades the inlay.
        for (dy, ink) in [(CGFloat(0.52), tone(1, 0.28)), (-0.58, tone(0, 0.63))] {
            var shift = CGAffineTransform(translationX: 0, y: dy)
            guard let lip = cut.copy(using: &shift) else { continue }
            c.addPath(lip)
            c.setFillColor(ink)
            c.drawPath(using: .eoFill)
        }
        c.addPath(cut)
        c.clip(using: .evenOdd)
        let finish = CGRect(x: -1, y: -2, width: length + 2, height: 20)
        let levels: [CGFloat] = [0.61, 0.95, 0.87, 0.75, 0.92]
        let silver = levels.map { level in
            UIColor(red: level, green: level * 0.974, blue: level * 0.90, alpha: 1).cgColor
        }
        ramp(c, finish, silver)
        ramp(c, finish, [tone(1, 0.24), tone(0, 0.08), tone(1, 0.18), tone(0, 0.06)], horizontal: true)
        grain(c, finish, pitch: CGSize(width: 92, height: 18), opacity: 0.09)
    }

    private static func clamp(_ c: CGContext, width: CGFloat) {
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: width/2, y: 0)
        let k = min(1.22, width / 490)
        c.scaleBy(x: k, y: 1)
        let jaw = CGRect(x: -77, y: 16, width: 154, height: 61)
        c.saveGState()
        shadow(c, 6, 9, 0.58)
        c.setFillColor(tone(0.033))
        c.addPath(path(jaw, 5))
        c.fillPath()
        c.restoreGState()
        ramp(c, jaw, [tone(0.48),tone(0.12),tone(0.055),tone(0.105),tone(0.14),tone(0.05)], radius: 5)
        ramp(c, CGRect(x: -74, y: 19, width: 148, height: 3), [tone(0.49),tone(0.15)], radius: 1)
        ramp(c, CGRect(x: -76, y: 67, width: 152, height: 11), [tone(0.08),tone(0.32),tone(0.1),tone(0.02)], radius: 3)
        grain(c, jaw.insetBy(dx: 3, dy: 4), pitch: CGSize(width: 75,height: 65), opacity: 0.046)
        let chrome = [tone(0.1),tone(0.55),tone(0.98),tone(0.44),tone(0.18),tone(0.65),tone(0.17)]
        ramp(c, CGRect(x: -80, y: 37, width: 160, height: 6), chrome, radius: 2)
        for x in [-70,-29,29,70] {
            ramp(c, CGRect(x: CGFloat(x)-7, y: 33, width: 14, height: 14),
                 [tone(0.05),tone(0.39),tone(0.16),tone(0.04)], radius: 2)
        }
        // Rolled spring wire, with separate contact shadows and specular highlights.
        for x in [-50,50] {
            for i in -3...3 {
                let box = CGRect(x: CGFloat(x) + CGFloat(i)*3.8 - 2, y: 30, width: 4.2, height: 20)
                ramp(c, box, chrome, radius: 1.8)
                ramp(c, box, [tone(0,0.7),tone(1,0.04),tone(0,0.58)], radius: 1.8, horizontal: true)
            }
        }
        c.saveGState()
        shadow(c, 3, 5, 0.8)
        let tab = CGRect(x: -37, y: 6, width: 74, height: 50)
        let shape = CGMutablePath()
        shape.addRoundedRect(in: tab, cornerWidth: 6, cornerHeight: 6)
        shape.addEllipse(in: CGRect(x: -7, y: 14, width: 14, height: 14))
        c.addPath(shape)
        c.setFillColor(tone(0.12))
        c.fillPath(using: .evenOdd)
        c.restoreGState()
        c.addPath(shape)
        c.clip(using: .evenOdd)
        ramp(c, tab, [tone(0.73),tone(0.24),tone(0.21),tone(0.11),tone(0.07),tone(0.14),tone(0.48)], radius: 6)
        for y in [34.0,39,44] {
            ramp(c, CGRect(x: -24, y: y, width: 48, height: 2.5), [tone(0.06),tone(0.31)], radius: 1.2)
        }
    }

    static func filmBase(in c: CGContext) {
        let bounds = CGRect(origin: .zero, size: ClipMount.tile)
        c.setFillColor(FilmEdgeMarks.base.cgColor)
        for v in [5.0, 1.1] {
            c.saveGState()
            shadow(c, v * 0.47, v, 0.40)
            c.fill(bounds)
            c.restoreGState()
        }
    }

    static func reflection(in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        let tile = ClipMount.tile
        c.clip(to: CGRect(origin: .zero, size: tile))
        let highlights = [0.09,0.008,0.004,0.052,0.008,0.001].map { tone(1,$0) }
        if let beam = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.displayP3),
                                 colors: highlights as CFArray, locations: [0,0.24,0.60,0.635,0.65,1]) {
            c.drawLinearGradient(beam, start: .zero, end: CGPoint(x: 190,y: 125), options: [.drawsAfterEndLocation])
        }
    }
}
