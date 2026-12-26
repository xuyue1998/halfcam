import CoreText
import Photos
import UIKit

enum StereoFormat: String, CaseIterable {
    case video, live, gif, strip
    var title: String {
        switch self {
        case .video: "MP4 · 4 s"
        case .live: "Live Photo"
        case .gif: "GIF"
        case .strip: L("四联底片")
        }
    }
}

struct StereoSettings: Equatable {
    var focus = CGPoint(x: 0.5, y: 0.5)
    var strength = 1
    var speed = 1
    enum Border: CaseIterable {
        case none, negative, paper, instant, lenticular, silver, cyanotype

        static let papers: [Self] = [.paper, .lenticular, .cyanotype]
        static let selectable: [Self] = [.none, .negative] + papers

        var premium: Bool { self != .none && self != .negative }
    }
    var border = Border.none
    var format = StereoFormat.video

    var requiresMembership: Bool { strength != 1 || speed != 1 || (format != .strip && border.premium) || format == .live }
}

extension StereoSettings.Border {
    // The signature print leaves a deeper margin below the image. Use this
    // aperture for drawing, focus markers and hit testing at every scale.
    func photo(_ slot: Int, geometry: FilmGeometry, size: CGSize) -> CGRect {
        var box = geometry.photo(slot, in: size)
        if premium {
            let margin: CGFloat = switch self {
            case .instant: 8
            case .silver: 17
            case .lenticular: 5
            case .cyanotype: 13
            default: 11
            }
            let top: CGFloat = self == .silver ? 26 : self == .lenticular ? 23 : margin
            let width = 190 - 2 * margin
            box = CGRect(x: margin * size.width / 190, y: top * size.height / 300,
                         width: width * size.width / 190, height: width * 4 / 3 * size.height / 300)
        }
        return box
    }

    var base: UIColor {
        switch self {
        case .none, .negative: FilmEdgeMarks.base
        case .paper: UIColor(red: 1, green: 0.978, blue: 0.922, alpha: 1)
        case .instant: UIColor(white: 0.99, alpha: 1)
        case .silver: UIColor(red: 0.118, green: 0.124, blue: 0.13, alpha: 1)
        case .lenticular: UIColor(white: 0.07, alpha: 1)
        case .cyanotype: UIColor(red: 0.973, green: 0.973, blue: 0.941, alpha: 1)
        }
    }
}

enum StereoExport {
    static func save(source: URL, depth: StereoDepth, settings: StereoSettings, marks: FilmEdgeMarks) async throws {
        let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard permission == .authorized || permission == .limited else { throw StereoError.permission }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let kind = settings.format
        let highResolution = PhotoExport.highResolutionAvailable
        let width: Int = switch kind {
        case .gif: highResolution ? 720 : 432
        case .strip: highResolution ? 1440 : 720
        case .video, .live: highResolution ? 1620 : 1080
        }
        var frames = try await StereoEngine.shared.render(source, depth: depth, focus: settings.focus,
                                                           strength: settings.strength, width: width)
        let border = kind == .strip ? StereoSettings.Border.negative : settings.border
        if border != .none {
            for i in frames.indices {
                frames[i] = try bordered(frames[i], marks: marks, index: i, style: border)
            }
        }
        let still = dir.appendingPathComponent(kind == .gif ? "Wiggle.gif" : "Wiggle.jpg")
        let movie = dir.appendingPathComponent(kind == .live ? "Wiggle.mov" : "Wiggle.mp4")
        switch kind {
        case .video:
            try await StereoMovie.write(frames, to: movie, speed: settings.speed, liveID: nil)
        case .live:
            let pair = UUID().uuidString
            try StereoMovie.image(frames, to: still, speed: settings.speed, liveID: pair)
            try await StereoMovie.write(frames, to: movie, speed: settings.speed, liveID: pair)
        case .gif:
            try StereoMovie.image(frames, to: still, speed: settings.speed)
        case .strip:
            let size = CGSize(width: frames[0].width * 4, height: frames[0].height)
            let strip = try bitmap(size) { _ in
                for (i, frame) in frames.enumerated() {
                    UIImage(cgImage: frame).draw(at: CGPoint(x: i * frame.width, y: 0))
                }
            }
            try StereoMovie.image([strip], to: still, speed: settings.speed)
        }
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            if kind != .video { request.addResource(with: .photo, fileURL: still, options: nil) }
            if kind == .video || kind == .live {
                request.addResource(with: kind == .live ? .pairedVideo : .video, fileURL: movie, options: nil)
            }
        }
    }

    static func bordered(_ frame: CGImage, marks: FilmEdgeMarks, index: Int, style: StereoSettings.Border) throws -> CGImage {
        let geometry = FilmGeometry(count: 1, bordered: true)
        let scale = CGFloat(frame.width) / 180
        let size = CGSize(width: 190 * scale, height: 300 * scale)
        let image = style == .cyanotype ? try cyanotype(frame) : frame
        return try bitmap(size) { ctx in
            ctx.setFillColor(style.base.cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.scaleBy(x: scale, y: scale)
            let aperture = style.photo(0, geometry: geometry, size: geometry.size)
            if style.premium {
                if style == .lenticular {
                    foil(ctx, index: index)
                } else {
                    paperSurface(ctx, blue: style == .cyanotype)
                }
                if style == .cyanotype { brushEdges(ctx, box: aperture) }
                if style == .lenticular || style == .silver {
                    UIImage(cgImage: image).draw(in: aperture)
                } else {
                    printImage(image, in: aperture, context: ctx, blue: style == .cyanotype)
                }
                finish(ctx, aperture, style, index)
            } else {
                UIImage(cgImage: frame).draw(in: aperture)
            }
            drawRebate(ctx, marks: marks, index: index, style: style, aperture: aperture)
        }
    }

    private static func foil(_ ctx: CGContext, index: Int) {
        let colors = [0x879cac, 0xd7e9da, 0x99d7df, 0xb7adf0, 0xf2c6db, 0xf1ecbf, 0xa4dfd4, 0xb0bce8]
            .map { rgb in UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                                  blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                       colors: colors as CFArray, locations: nil) else { return }
        let shift = CGFloat(index) * 21
        ctx.drawLinearGradient(gradient, start: CGPoint(x: -70 + shift, y: 0),
                               end: CGPoint(x: 195 + shift, y: 98),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func finish(_ ctx: CGContext, _ box: CGRect, _ style: StereoSettings.Border, _ index: Int) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        func rule(_ rect: CGRect, _ color: UIColor, _ width: CGFloat) {
            ctx.setStrokeColor(color.cgColor)
            ctx.stroke(rect, width: width)
        }
        switch style {
        case .lenticular:
            rule(box.insetBy(dx: -0.6, dy: -0.6), .black, 1.2)
            // A fixed lens pitch, with a moving specular ridge for each view.
            ctx.clip(to: box)
            for i in 0..<120 {
                let x = box.minX + CGFloat(i) * 1.5
                ctx.setFillColor(UIColor.black.withAlphaComponent(0.10).cgColor)
                ctx.fill(CGRect(x: x, y: box.minY, width: 0.28, height: box.height))
                ctx.setFillColor(UIColor.white.withAlphaComponent(0.09).cgColor)
                ctx.fill(CGRect(x: x + 0.35 + CGFloat(index) * 0.26, y: box.minY, width: 0.27, height: box.height))
            }
            let gleam = [0.0, 0.09, 0.0].map { UIColor(white: 1, alpha: $0).cgColor }
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gleam as CFArray, locations: nil) {
                let x = CGFloat(index) * 39
                ctx.drawLinearGradient(g, start: CGPoint(x: x, y: 124), end: CGPoint(x: x + 68, y: 141), options: [])
            }
        case .instant:
            rule(box.insetBy(dx: -0.4, dy: -0.4), .black.withAlphaComponent(0.21), 0.8)
            rule(box.insetBy(dx: -1, dy: -1), .white, 0.7)
            for y: CGFloat in [3, 294, 296] {
                ctx.setFillColor(UIColor(white: 0, alpha: 0.095).cgColor)
                ctx.fill(CGRect(x: 0, y: y, width: 190, height: 0.5))
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.fill(CGRect(x: 0, y: y + 0.5, width: 190, height: 0.7))
            }
            ctx.clip(to: box)
            let gloss = [0.0, 0.09, 0.025, 0.0].map { UIColor(white: 1, alpha: $0).cgColor }
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gloss as CFArray, locations: nil) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 40, y: 0), end: CGPoint(x: 115, y: 120), options: [])
            }
        case .silver:
            rule(box.insetBy(dx: -4, dy: -4), .white.withAlphaComponent(0.48), 0.35)
            rule(box.insetBy(dx: -1, dy: -1), UIColor(white: 0.72, alpha: 1), 2)
            rule(box.insetBy(dx: -0.35, dy: -0.35), UIColor(white: 0.24, alpha: 1), 0.7)
            rule(CGRect(x: 5, y: 5, width: 180, height: 290), .white.withAlphaComponent(0.23), 0.4)
        default: break
        }
    }

    // Paired highlights and shadows give the fibres relief. Generate just once,
    // with the same paper coordinates for previews, GIFs and full-size prints.
    private static let fibres: CGImage? = try? bitmap(CGSize(width: 512, height: 512)) { ctx in
        var seed: UInt32 = 401
        func sample() -> CGFloat {
            seed = seed &* 1664525 &+ 1013904223
            return CGFloat(seed >> 8) / 16777216
        }
        ctx.setFillColor(UIColor(white: 0.5, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
        ctx.setLineCap(.round)
        for _ in 0..<9800 {
            let x = sample() * 512, y = sample() * 512
            let angle = sample() * .pi
            let length = 2 + 19 * pow(sample(), 4)
            let dx = cos(angle) * length, dy = sin(angle) * length
            let bend = (sample() - 0.5) * length * 0.4
            let width = 0.6 + sample() * 1.7
            ctx.setLineWidth(width)
            for light in [true, false] {
                let offset = light ? 0 : width * 0.85
                ctx.setStrokeColor(UIColor(white: light ? 1 : 0, alpha: 0.62).cgColor)
                ctx.move(to: CGPoint(x: x, y: y + offset))
                ctx.addQuadCurve(to: CGPoint(x: x + dx, y: y + dy + offset),
                                 control: CGPoint(x: x + dx / 2, y: y + dy / 2 + offset + bend))
                ctx.strokePath()
            }
        }
    }

    // A fixed tonal scale keeps density stable as the four viewpoints alternate.
    private static let prussianBlue: CGColorSpace? = {
        let tones: [[Double]] = [[4, 20, 51], [9, 45, 99], [19, 82, 142],
                                 [78, 151, 188], [180, 215, 219], [249, 248, 232]]
        var table: [UInt8] = []
        for value in 0...255 {
            let t = Double(value) / 51
            let i = min(4, Int(t))
            for channel in 0..<3 {
                let a = tones[i][channel], b = tones[i + 1][channel]
                table.append(UInt8((a + (b - a) * (t - Double(i))).rounded()))
            }
        }
        return CGColorSpace(indexedBaseSpace: CGColorSpaceCreateDeviceRGB(), last: 255, colorTable: table)
    }()

    private static func cyanotype(_ source: CGImage) throws -> CGImage {
        let w = source.width, h = source.height
        guard let palette = prussianBlue,
              let gray = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw StereoError.render }
        gray.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let provider = gray.makeImage()?.dataProvider,
              let print = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: gray.bytesPerRow, space: palette, bitmapInfo: [],
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw StereoError.render }
        return print
    }

    // Brush the emulsion past the negative with dry bristles at the ends.
    private static func brushEdges(_ ctx: CGContext, box: CGRect) {
        var random = SeededRandom(1842)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: box.midX, y: box.midY)
        for side in 0..<4 {
            let w = (side.isMultiple(of: 2) ? box.width : box.height) / 2
            let h = (side.isMultiple(of: 2) ? box.height : box.width) / 2
            for i in 0..<90 {
                let t = CGFloat(i) / 90
                let y = -h + 0.7 - t * 6
                let start = -w - 6 * CGFloat(random.unit()) + 18 * pow(t, 5)
                let end = w + 6 * CGFloat(random.unit()) - 35 * pow(t, 6)
                ctx.setStrokeColor(UIColor(red: 0.02, green: 0.18 + CGFloat(random.unit()) * 0.1, blue: 0.43,
                                           alpha: (1 - t) * 0.63).cgColor)
                ctx.setLineWidth(0.12 + CGFloat(random.unit()) * 0.52)
                ctx.move(to: CGPoint(x: start, y: y))
                ctx.addQuadCurve(to: CGPoint(x: end, y: y + CGFloat(random.unit()) - 0.5),
                                 control: CGPoint(x: 0, y: y + CGFloat(random.unit()) * 3 - 1.5))
                ctx.strokePath()
            }
            ctx.rotate(by: .pi / 2)
        }
    }

    private static func paperSurface(_ ctx: CGContext, blue: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setBlendMode(.multiply)
        ctx.interpolationQuality = .high
        if let grain = FilmEdgeMarks.grain {
            ctx.setAlpha(0.052)
            ctx.draw(grain, in: CGRect(x: 0, y: 0, width: 79, height: 79), byTiling: true)
            ctx.setAlpha(0.025)
            ctx.draw(grain, in: CGRect(x: 0, y: 0, width: 497, height: 428), byTiling: true)
        }
        if let fibres {
            ctx.setAlpha(blue ? 0.18 : 0.105)
            ctx.draw(fibres, in: CGRect(x: 0, y: 0, width: 134, height: 134), byTiling: true)
        }
    }

    // Print into the same sheet. Thin the ink at the perimeter to reveal the
    // actual paper beneath it, keeping the full image rectangle and focus mapping.
    private static func printImage(_ frame: CGImage, in box: CGRect, context ctx: CGContext, blue: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: box)
        ctx.beginTransparencyLayer(in: box, auxiliaryInfo: nil)
        UIImage(cgImage: frame).draw(in: box)
        ctx.saveGState()
        ctx.setBlendMode(.softLight)
        if let grain = FilmEdgeMarks.grain {
            ctx.setAlpha(0.046)
            ctx.draw(grain, in: CGRect(x: 0, y: 0, width: 79, height: 79), byTiling: true)
        }
        if let fibres {
            ctx.setAlpha(blue ? 0.095 : 0.075)
            ctx.draw(fibres, in: CGRect(x: 0, y: 0, width: 134, height: 134), byTiling: true)
        }
        ctx.restoreGState()
        let alpha: CGFloat = blue ? 0.45 : 0.23
        let stops = [alpha, alpha * 0.24, 0].map { UIColor(white: 0, alpha: $0).cgColor }
        if let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops as CFArray,
                                 locations: [0, 0.23, 1]) {
            ctx.setBlendMode(.destinationOut)
            let depth: CGFloat = blue ? 3.2 : 1.8
            for edge in [CGPoint(x: box.minX, y: box.midY), CGPoint(x: box.maxX, y: box.midY),
                         CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.midX, y: box.maxY)] {
                let end = CGPoint(x: edge.x + (box.midX - edge.x) * depth / (box.width / 2),
                                  y: edge.y + (box.midY - edge.y) * depth / (box.height / 2))
                ctx.drawLinearGradient(fade, start: edge, end: end, options: [])
            }
        }
        ctx.endTransparencyLayer()
    }

    private static func drawRebate(_ ctx: CGContext, marks: FilmEdgeMarks, index: Int,
                                   style: StereoSettings.Border, aperture: CGRect) {
        let left = aperture.minX, rightEdge = aperture.maxX
        let brand = "HALF CAM"
        let paper = style == .paper
        let blue = style == .cyanotype
        let ink: UIColor = switch style {
        case .cyanotype: UIColor(red: 0.035, green: 0.17, blue: 0.37, alpha: 1)
        case .silver: UIColor(white: 0.86, alpha: 1)
        case .lenticular, .instant: UIColor(white: 0.10, alpha: 1)
        case .paper: UIColor(red: 0.21, green: 0.14, blue: 0.10, alpha: 1)
        default: FilmEdgeMarks.ink
        }
        let accent = UIColor(red: 0.73, green: 0.16, blue: 0.09, alpha: 1)
        let number = String(format: "%02d", marks.indices.first ?? 1)
        func text(_ value: String, x: CGFloat, y: CGFloat, size: CGFloat, width: CGFloat,
                  fontName: String? = nil, right: Bool = false, color: UIColor? = nil,
                  spacing: CGFloat = 0.35) {
            let font = fontName.flatMap { UIFont(name: $0, size: size) }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font ?? UIFont.monospacedSystemFont(ofSize: size, weight: .bold),
                .foregroundColor: color ?? ink, .kern: spacing
            ]
            if style.premium {
                // Align visible ink, excluding side bearings, italic overhang and trailing tracking.
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
                let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                guard !bounds.isEmpty else { return }
                let fit = min(1, width / bounds.width)
                ctx.saveGState()
                ctx.translateBy(x: x, y: y)
                ctx.scaleBy(x: fit, y: -fit)
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x: -(right ? bounds.maxX : bounds.minX), y: -bounds.midY)
                CTLineDraw(line, ctx)
                ctx.restoreGState()
                return
            }
            let label = value as NSString
            let bounds = label.size(withAttributes: attributes)
            let fit = min(1, width / max(1, bounds.width))
            ctx.saveGState()
            ctx.translateBy(x: x - bounds.width * fit * (right ? 1 : 0), y: y)
            ctx.scaleBy(x: fit, y: fit)
            label.draw(at: CGPoint(x: 0, y: -bounds.height / 2), withAttributes: attributes)
            ctx.restoreGState()
        }
        func lenses(at x: CGFloat, y: CGFloat, size: CGFloat) {
            ctx.setLineWidth(0.75)
            for i in 0..<4 {
                let rect = CGRect(x: x + CGFloat(i) * (size + 3), y: y - size / 2, width: size, height: size)
                ctx.setStrokeColor(ink.cgColor)
                ctx.strokeEllipse(in: rect)
                if i == index {
                    ctx.setFillColor(ink.cgColor)
                    ctx.fillEllipse(in: rect.insetBy(dx: 1.05, dy: 1.05))
                }
            }
        }
        if style == .instant {
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.timeZone = marks.shotZone
            date.dateFormat = "MMM d, yyyy"
            let day = marks.shotAt.map { date.string(from: $0) } ?? "Nº " + number
            ctx.saveGState()
            ctx.translateBy(x: 15, y: 269)
            ctx.rotate(by: -0.055)
            text(day, x: 0, y: 0, size: 16, width: 123, fontName: "Noteworthy-Bold", spacing: 0.2)
            ctx.restoreGState()
            text(brand, x: 177, y: 264, size: 6, width: 40, right: true)
            for i in 0..<4 {
                ctx.setFillColor(UIColor(white: i == index ? 0.42 : 0.83, alpha: 1).cgColor)
                ctx.fill(CGRect(x: 157 + CGFloat(i) * 5, y: 278, width: 3, height: 5))
            }
        } else if style == .lenticular {
            text("WIGGLE", x: 6, y: 11.5, size: 13, width: 89, fontName: "HelveticaNeue-CondensedBlack", spacing: 0.85)
            text("LENTICULAR  /  04", x: 184, y: 11.5, size: 6, width: 85, right: true, spacing: 0.6)
            text("0" + String(index + 1), x: 7, y: 281, size: 20, width: 29, fontName: "HelveticaNeue-Bold", spacing: -0.9)
            for i in 0..<32 {
                ctx.setFillColor(ink.withAlphaComponent(i / 8 == index ? 1 : 0.27).cgColor)
                ctx.fill(CGRect(x: 41 + CGFloat(i) * 2.2, y: 274, width: 1.2, height: 14))
            }
            text(marks.stock, x: 183, y: 277, size: 6.5, width: 63, right: true)
            text(brand + "  /  " + number, x: 183, y: 286, size: 6.3, width: 63, right: true, spacing: 0.45)
        } else if style == .silver {
            text(brand, x: left, y: 14, size: 6.2, width: 84, fontName: "Baskerville", spacing: 2.5)
            text("PLATE   " + number, x: rightEdge, y: 14, size: 5.7, width: 62, right: true)
            text(marks.stock, x: left, y: 254, size: 12, width: 121, fontName: "Baskerville", spacing: 0.5)
            text("SILVER   •   STEREO  SERIES", x: left, y: 274, size: 5, width: 112, spacing: 0.9)
            let numeral = ["I", "II", "III", "IV"][index % 4]
            ctx.setStrokeColor(ink.withAlphaComponent(0.7).cgColor)
            ctx.strokeEllipse(in: CGRect(x: 146, y: 252, width: 27, height: 27))
            let width: CGFloat = [3, 6, 9, 10][index % 4]
            text(numeral, x: 159.5 - width / 2, y: 265.5, size: 10, width: width, fontName: "Baskerville")
        } else if blue {
            text("Cyanotype", x: left, y: 258, size: 19, width: 102, fontName: "Baskerville-Italic", spacing: -0.4)
            text(brand, x: rightEdge, y: 254, size: 8.5, width: 55, fontName: "Baskerville", right: true, spacing: 0.9)
            text("PL. " + number, x: rightEdge, y: 264, size: 5.8, width: 42, right: true)
            ctx.setFillColor(ink.cgColor)
            ctx.fill(CGRect(x: left, y: 272, width: aperture.width, height: 0.45))
            text(marks.stock, x: left, y: 282, size: 6.3, width: 101, spacing: 1)
            for i in 0..<4 {
                let x = rightEdge - 10 - CGFloat(3 - i) * 12
                ctx.setFillColor(ink.withAlphaComponent(1 - CGFloat(i) * 0.21).cgColor)
                ctx.fill(CGRect(x: x, y: 279, width: 10, height: 6))
                if i == index {
                    ctx.setFillColor(ink.cgColor)
                    ctx.fill(CGRect(x: x, y: 287, width: 10, height: 1))
                }
            }
        } else if paper {
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.timeZone = marks.shotZone
            date.dateFormat = "dd MMM yyyy"
            let day = marks.shotAt.map { date.string(from: $0).uppercased() } ?? "Nº " + number
            text("Half Cam", x: left, y: 257, size: 21, width: 102, fontName: "SnellRoundhand-Bold", spacing: 0)
            text(marks.stock + "   /   Nº " + number, x: left, y: 282, size: 6.2, width: 102, spacing: 0.6)
            ctx.saveGState()
            ctx.translateBy(x: 153, y: 266)
            ctx.rotate(by: -0.19)
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(accent.cgColor)
            for r: CGFloat in [22, 20] {
                ctx.setLineWidth(r == 22 ? 0.9 : 0.35)
                ctx.strokeEllipse(in: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
            }
            for y: CGFloat in [-6, 6] {
                ctx.move(to: CGPoint(x: -21, y: y))
                ctx.addLine(to: CGPoint(x: 21, y: y))
                ctx.strokePath()
            }
            for i in 0..<3 {
                let y = CGFloat(i - 1) * 4
                ctx.move(to: CGPoint(x: -44, y: y))
                ctx.addCurve(to: CGPoint(x: -24, y: y), control1: CGPoint(x: -37, y: y - 6),
                             control2: CGPoint(x: -31, y: y + 6))
                ctx.strokePath()
            }
            text(day, x: -17, y: 0, size: 5, width: 34, color: accent, spacing: 0.1)
            text("STEREO", x: -10, y: -12, size: 4.8, width: 20, color: accent)
            for i in 0..<4 {
                let x = CGFloat(i) * 5 - 7.5
                let dot = CGRect(x: x - 1.5, y: 10.5, width: 3, height: 3)
                ctx.setFillColor(accent.cgColor)
                if i == index { ctx.fillEllipse(in: dot) } else { ctx.strokeEllipse(in: dot) }
            }
            ctx.restoreGState()
        } else {
            FilmEdgeMarks.drawBlackGold(in: ctx, count: 1, compact: false)
            text(marks.stock, x: 5, y: 6.4, size: 7.6, width: 91)
            text("▶ " + number, x: 103, y: 6.4, size: 7.6, width: 32)
            text(marks.process, x: 185, y: 6.4, size: 7.6, width: 46, right: true)
            text(brand, x: 5, y: 293.5, size: 7.8, width: 54)
            lenses(at: 78, y: 293.5, size: 6.4)
            text("0" + String(index + 1) + " / 04", x: 185, y: 293.5, size: 7.6, width: 52, right: true)
        }
    }

    static func swatches(_ source: CGImage, marks: FilmEdgeMarks) throws -> [StereoSettings.Border: CGImage] {
        let size = CGSize(width: 180, height: 240)
        let small = try bitmap(size) { _ in
            UIImage(cgImage: source).draw(in: CGRect(origin: .zero, size: size))
        }
        var images: [StereoSettings.Border: CGImage] = [.none: small]
        for style in StereoSettings.Border.selectable where style != .none {
            try Task.checkCancellation()
            images[style] = try bordered(small, marks: marks, index: 0, style: style)
        }
        return images
    }

    private static func bitmap(_ size: CGSize, draw: (CGContext) -> Void) throws -> CGImage {
        try autoreleasepool {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
            guard let cg = image.cgImage else { throw StereoError.render }
            return cg
        }
    }
}

extension StereoEngine {
    func paperSamples(_ source: CGImage, marks: FilmEdgeMarks) throws -> [StereoSettings.Border: CGImage] {
        try StereoExport.swatches(source, marks: marks)
    }

    func addBorders(_ frames: [CGImage], marks: FilmEdgeMarks, style: StereoSettings.Border) throws -> [CGImage] {
        try frames.enumerated().map { index, frame in
            try Task.checkCancellation()
            return try StereoExport.bordered(frame, marks: marks, index: index, style: style)
        }
    }
}
