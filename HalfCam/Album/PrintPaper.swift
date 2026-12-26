import UIKit

enum PrintPaper: String, CaseIterable, Sendable {
    case film, clean, white, ivory, silk, instant, deckle, mount

    var transparent: Bool { self == .deckle }
    var hasBack: Bool { self != .film && self != .clean }

    var title: String {
        switch self {
        case .film: L("胶片原边")
        case .clean: L("净片")
        case .white: L("窄白边")
        case .ivory: L("象牙纸")
        case .silk: L("丝面相纸")
        case .instant: L("即时相纸")
        case .deckle: L("花边相纸")
        case .mount: L("黑卡装裱")
        }
    }

    // Insets in thousandths of the physical sheet width.
    var edges: (side: CGFloat, bottom: CGFloat, base: UInt32, ink: UInt32) {
        switch self {
        case .white: (29, 42, 0xfafaf8, 0x655f59)
        case .ivory: (57, 79, 0xf4edda, 0x876846)
        case .silk: (48, 67, 0xe7eef1, 0x4d6069)
        case .instant: (44, 158, 0xf7f6f1, 0x696359)
        case .deckle: (55, 85, 0xffedce, 0x896445)
        case .mount: (65, 105, 0x272726, 0xdeddd6)
        case .film, .clean: (0, 0, 0, 0)
        }
    }
}

enum PrintNote: Sendable, Hashable {
    case text(String)
    case ink(strokes: Data, png: Data)

    static func lines(_ text: String) -> [String] {
        guard text.count > 11 else { return [text] }
        let half = (text.count + 1) / 2
        let spaces = text.enumerated().compactMap { $0.element.isWhitespace ? $0.offset : nil }
        if let split = spaces.min(by: { abs($0 - half) < abs($1 - half) }) {
            return [String(text.prefix(split)), String(text.dropFirst(split + 1))]
        }
        // The label scales to fit an unbroken Latin word. CJK can wrap between characters.
        if text.allSatisfy({ $0.isASCII }) { return [text] }
        return [String(text.prefix(half)), String(text.dropFirst(half))]
    }

    var isEmpty: Bool {
        switch self {
        case .text(let value): value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .ink(_, let png): png.isEmpty
        }
    }
}

struct PrintOptions: Sendable {
    var paper: PrintPaper = .film
    var notes: [[UUID]: PrintNote] = [:]

    func message(_ frames: [Frame]) -> PrintNote {
        guard paper.hasBack else { return .text("") }
        return notes[frames.map(\.id)] ?? .text("")
    }
}

/// Normalized geometry shared by the preview, the full resolution photo and movie frames.
struct PrintArtwork: Sendable {
    enum Face: Sendable { case front, back, output }
    let paper: PrintPaper
    let marks: FilmEdgeMarks
    let note: PrintNote

    var single: Bool { marks.indices.count == 1 }
    var picture: CGRect {
        let inset = paper.edges.side * (single ? 1.2 : 1)
        let width = 1000 - inset * 2
        let geometry = FilmGeometry(count: marks.indices.count, bordered: false)
        return CGRect(x: inset, y: inset, width: width, height: width / geometry.aspect)
    }
    var sheet: CGRect {
        CGRect(x: 0, y: 0, width: 1000, height: picture.maxY + paper.edges.bottom * (single ? 1.32 : 1))
    }
    var frames: String { marks.indices.map { String(format: "%02d", $0) }.joined(separator: " – ") }

    func bounds(_ face: Face) -> CGRect {
        guard face == .output, !note.isEmpty else { return sheet }
        let next = single ? sheet.offsetBy(dx: 1032, dy: 0) : sheet.offsetBy(dx: 0, dy: sheet.height + 32)
        return sheet.union(next).insetBy(dx: -48, dy: -48)
    }

    private func color(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private func label(_ text: String, at point: CGPoint, size: CGFloat, ink: UInt32,
                       tracking: CGFloat = 0, maxWidth: CGFloat = 850, script: String? = nil) {
        let font = script.flatMap { UIFont(name: $0, size: size) }
            ?? (script == nil ? .monospacedSystemFont(ofSize: size, weight: .medium) : .systemFont(ofSize: size))
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(ink), .kern: tracking]
        let string = text as NSString
        let measure = string.size(withAttributes: attrs)
        let scale = min(1, maxWidth / max(1, measure.width))
        guard let c = UIGraphicsGetCurrentContext() else { return }
        c.saveGState()
        c.translateBy(x: point.x, y: point.y)
        c.scaleBy(x: scale, y: scale)
        string.draw(at: CGPoint(x: -measure.width / 2, y: -measure.height / 2), withAttributes: attrs)
        c.restoreGState()
    }

    private var outline: CGPath {
        if paper != .deckle { return CGPath(rect: sheet, transform: nil) }
        return scallopedEdge(sheet, across: single ? 19 : 24)
    }

    private func silkFinish(_ c: CGContext, onPhoto: Bool) {
        c.saveGState()
        defer { c.restoreGState() }
        if let tile = PaperRelief.silk {
            c.saveGState()
            c.setBlendMode(onPhoto ? .softLight : .multiply)
            c.setAlpha(onPhoto ? 0.055 : 0.18)
            c.draw(tile, in: CGRect(x: 0, y: 0, width: 192, height: 192), byTiling: true)
            c.restoreGState()
        }
        let clear = UIColor.white.withAlphaComponent(0).cgColor
        let pearl = UIColor.white.withAlphaComponent(onPhoto ? 0.026 : 0.84).cgColor
        let shade = color(0x688296).withAlphaComponent(onPhoto ? 0 : 0.24).cgColor
        if let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [shade, pearl, clear, shade, pearl, clear] as CFArray,
                                  locations: [0, 0.25, 0.37, 0.54, 0.76, 1]) {
            c.drawLinearGradient(sheen, start: .zero, end: CGPoint(x: 1000, y: sheet.height), options: [])
        }
    }

    private func surface(_ c: CGContext, reverse: Bool) {
        c.setFillColor(color(paper.edges.base).cgColor)
        c.fill(sheet)
        if paper != .silk, let grain = PaperRelief.texture(for: paper) {
            c.saveGState()
            c.setBlendMode(paper == .mount ? .screen : .multiply)
            c.setAlpha(paper == .white ? 0.016 : paper == .deckle ? 0.11 : 0.06)
            let pitch: CGFloat = paper == .mount ? 94 : 134
            c.draw(grain, in: CGRect(x: 0, y: 0, width: pitch, height: pitch), byTiling: true)
            c.restoreGState()
        }
        let light = UIColor.white.withAlphaComponent(paper == .white ? 0.38 : 0.085)
        let shade = UIColor.black.withAlphaComponent(paper == .mount ? 0.18 : 0.034)
        if let falloff = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                    colors: [light.cgColor, UIColor.clear.cgColor, shade.cgColor] as CFArray,
                                    locations: [0, 0.42, 1]) {
            c.drawLinearGradient(falloff, start: .zero, end: CGPoint(x: 1000, y: sheet.height), options: [])
        }
        if paper == .silk { silkFinish(c, onPhoto: false) }
        if reverse { back(c) }
    }

    private func back(_ c: CGContext) {
        let height = sheet.height
        if paper == .instant {
            c.setFillColor(color(0x282625).cgColor)
            c.fill(CGRect(x: 44, y: 44, width: 912, height: height * 0.74))
        }
        if paper == .instant || paper == .mount {
            c.saveGState()
            c.translateBy(x: 500, y: height * 0.475)
            c.rotate(by: -0.018)
            c.translateBy(x: -500, y: -height * 0.475)
            c.setShadow(offset: CGSize(width: 1, height: 3), blur: 7, color: UIColor.black.withAlphaComponent(0.38).cgColor)
            c.setFillColor(color(0xf3eee3).cgColor)
            let slip = CGRect(x: 84, y: height * 0.28, width: 832, height: height * 0.39)
            c.fill(slip)
            c.setShadow(offset: .zero, blur: 0, color: nil)
            c.clip(to: slip)
            if let tile = PaperRelief.fibre {
                c.setAlpha(0.07)
                c.setBlendMode(.multiply)
                c.draw(tile, in: CGRect(x: 0, y: 0, width: 170, height: 170), byTiling: true)
            }
            c.restoreGState()
        } else if paper == .deckle {
            c.saveGState()
            c.translateBy(x: 196, y: height * 0.17)
            c.rotate(by: -0.09)
            c.setAlpha(0.7)
            c.setStrokeColor(color(0x864f3b).cgColor)
            c.stroke(CGRect(x: -110, y: -37, width: 220, height: 74), width: 2)
            label("HALF CAM", at: CGPoint(x: 0, y: -11), size: 25, ink: 0x864f3b, tracking: 3)
            label("PRINT LAB", at: CGPoint(x: 0, y: 17), size: 15, ink: 0x864f3b, tracking: 3)
            c.restoreGState()
        }
        switch note {
        case .ink(_, let png):
            if let image = UIImage(data: png) {
                let maxHeight = height * (paper == .instant || paper == .mount ? 0.26 : 0.31)
                let scale = min(662 / image.size.width, maxHeight / image.size.height)
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: 500 - size.width / 2, y: height * 0.475 - size.height / 2,
                                      width: size.width, height: size.height))
            }
        case .text(let text):
            guard !text.isEmpty else { break }
            let scripts = ["Noteworthy-Bold", "HalfCamScriptTC-Regular", "HalfCamZhiMangXing-Regular", "STKaiti"]
            let face = scripts.first { HalfType.covers(text, face: $0) } ?? "HelveticaNeue"
            let lines = PrintNote.lines(text)
            for (i, line) in lines.enumerated() {
                let dy: CGFloat = lines.count == 1 ? 0 : (i == 0 ? -44 : 44)
                label(line, at: CGPoint(x: 500, y: height * 0.475 + dy), size: single ? 68 : 57,
                      ink: 0x364354, maxWidth: 740, script: face)
            }
        }
        let y = height * (paper == .instant ? 0.88 : 0.82)
        let ink: UInt32 = paper == .mount ? 0xdeddd6 : 0x6b6456
        label("HALF CAM", at: CGPoint(x: 500, y: y), size: single ? 26 : 20, ink: ink, tracking: single ? 6 : 4)
        let details = [marks.stock, marks.process, frames].filter { !$0.isEmpty }.joined(separator: "   /   ")
        label(details, at: CGPoint(x: 500, y: y + (single ? 44 : 32)),
              size: single ? 21 : 16, ink: ink, tracking: 1, maxWidth: 800)
    }

    func draw(in c: CGContext, size: CGSize, face: Face, photo: (CGRect) -> Bool) -> Bool {
        let canvas = bounds(face)
        let combined = face == .output && !note.isEmpty
        c.saveGState()
        defer { c.restoreGState() }
        c.scaleBy(x: size.width / canvas.width, y: size.height / canvas.height)
        c.translateBy(x: -canvas.minX, y: -canvas.minY)
        if paper.transparent {
            c.clear(canvas)
        } else {
            c.setFillColor(color(0xd8d3c9).cgColor)
            c.fill(canvas)
        }
        if combined, !paper.transparent, let texture = PaperRelief.linen {
            c.saveGState()
            c.setBlendMode(.multiply)
            c.setAlpha(0.046)
            c.draw(texture, in: CGRect(x: 0, y: 0, width: 156, height: 156), byTiling: true)
            c.restoreGState()
        }
        for reverse in combined ? [false, true] : [face == .back] {
            c.saveGState()
            defer { c.restoreGState() }
            if combined && reverse {
                c.translateBy(x: single ? 1032 : 0, y: single ? 0 : sheet.height + 32)
            }
            let path = outline
            if combined && !paper.transparent {
                c.saveGState()
                c.setShadow(offset: CGSize(width: 3, height: 8), blur: 15, color: UIColor.black.withAlphaComponent(0.16).cgColor)
                c.addPath(path)
                c.fillPath()
                c.setShadow(offset: CGSize(width: 0, height: 2), blur: 2, color: UIColor.black.withAlphaComponent(0.28).cgColor)
                c.addPath(path)
                c.fillPath()
                c.restoreGState()
            }
            c.addPath(path)
            c.clip()
            surface(c, reverse: reverse)
            if paper == .deckle {
                c.saveGState()
                c.setLineJoin(.round)
                c.setLineWidth(6)
                c.setStrokeColor(color(0xfffdf6).cgColor)
                c.addPath(path)
                c.strokePath()
                c.setLineWidth(2.6)
                c.setStrokeColor(color(0xb69168).cgColor)
                c.addPath(path)
                c.strokePath()
                c.restoreGState()
            }
            if reverse { continue }
            if paper == .mount {
                // Mat board: shade the near bevel, expose a lighter core on the far edge.
                let edge = picture.insetBy(dx: -8, dy: -8)
                c.setFillColor(color(0xaaa698).cgColor)
                c.fill(edge)
                c.setFillColor(color(0xe9e6d9).cgColor)
                c.move(to: CGPoint(x: edge.maxX, y: edge.minY))
                c.addLine(to: CGPoint(x: edge.maxX, y: edge.maxY))
                c.addLine(to: CGPoint(x: edge.minX, y: edge.maxY))
                c.fillPath()
                c.setStrokeColor(color(0x131311).cgColor)
                c.stroke(picture.insetBy(dx: -1, dy: -1), width: 2)
            }
            c.saveGState()
            let window = UIBezierPath(roundedRect: picture, cornerRadius: paper == .instant ? 7 : 0)
            window.addClip()
            let ok = photo(picture)
            if ok && paper == .silk { silkFinish(c, onPhoto: true) }
            c.restoreGState()
            guard ok else { return false }
            if paper == .instant {
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: 1.6), blur: 1.4, color: UIColor.white.cgColor)
                color(0xada99e).setStroke()
                window.lineWidth = 1.3
                window.stroke()
                c.restoreGState()
            }
            let y = (picture.maxY + sheet.height) / 2
            let font: CGFloat = single ? (paper == .white ? 23 : 26) : (paper == .white ? 16 : 19)
            let origin = CGPoint(x: paper == .mount ? 198 : 500, y: y)
            if paper == .instant || paper == .ivory {
                label("HALF CAM", at: CGPoint(x: origin.x, y: y + 1.6), size: font,
                      ink: 0xfffdf4, tracking: font * 0.2)
            }
            label("HALF CAM", at: origin, size: font, ink: paper.edges.ink, tracking: font * 0.2)
            if paper == .mount {
                label(frames, at: CGPoint(x: 835, y: y), size: font, ink: paper.edges.ink)
            }
        }
        return true
    }
}

/// Directional relief maps, sampled at a different physical scale on the small
/// swatches. The tiling is periodic, so there is no seam on full-size prints.
enum PaperRelief {
    static let fibre = tile(.ivory)
    static let silk = tile(.silk)
    static let linen = tile(.mount)

    static func texture(for paper: PrintPaper) -> CGImage? {
        switch paper {
        case .ivory, .deckle: fibre
        case .silk: silk
        case .mount: linen
        default: FilmEdgeMarks.grain
        }
    }

    private static func tile(_ kind: PrintPaper) -> CGImage? {
        let n = 256
        var seed: UInt32 = 213
        func random() -> Double {
            seed = seed &* 1664525 &+ 1013904223
            return Double(seed) / Double(UInt32.max)
        }
        func position(_ x: Int, _ y: Int) -> Int { (y & 255) * n + (x & 255) }
        var height = (0..<(n*n)).map { _ in (random() - 0.5) * 0.28 }
        let wave = (0..<n).map { cos(Double($0) * .pi / 4) }
        if kind == .ivory {
            // Short overlapping fibres catch the upper-left light along one edge.
            for _ in 0..<6200 {
                let x = random() * 256, y = random() * 256
                let angle = random() * .pi * 2
                let dx = cos(angle), dy = sin(angle) * 0.75
                let relief = (random() - 0.48) * 0.48
                for i in 0..<(4 + Int(random() * 19)) {
                    let px = Int(x + Double(i) * dx), py = Int(y + Double(i) * dy)
                    height[position(px, py)] += relief
                    height[position(px, py + 1)] += relief * 0.5
                }
            }
        } else {
            for y in 0..<n {
                for x in 0..<n {
                    let a = wave[x], b = wave[y]
                    let emboss = kind == .silk ? a * b : (a + b) * 0.38 + a * b * 0.2
                    height[position(x, y)] += emboss * 0.72
                }
            }
        }
        var pixels = [UInt8](repeating: 0, count: n*n)
        for y in 0..<n {
            for x in 0..<n {
                let dx = height[position(x+1, y)] - height[position(x-1, y)]
                let dy = height[position(x, y+1)] - height[position(x, y-1)]
                pixels[position(x, y)] = UInt8(clamping: Int(128 + 95 * (dy + 0.55 * dx)))
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// Keep the same cut on both sides and across video frames.
func scallopedEdge(_ rect: CGRect, across: Int) -> CGPath {
    let path = CGMutablePath()
    var start = rect.origin
    path.move(to: start)
    let pitch = rect.width / CGFloat(across)
    for end in [CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY), rect.origin] {
        let count = max(1, Int((hypot(end.x - start.x, end.y - start.y) / pitch).rounded()))
        let dx = (end.x - start.x) / CGFloat(count)
        let dy = (end.y - start.y) / CGFloat(count)
        for i in 0..<count {
            let depth = 0.51 + 0.035 * sin(CGFloat(i) * 2.4)
            let next = CGPoint(x: start.x + dx, y: start.y + dy)
            path.addQuadCurve(to: next, control: CGPoint(x: start.x + dx / 2 - dy * depth,
                                                         y: start.y + dy / 2 + dx * depth))
            start = next
        }
        start = end
    }
    path.closeSubpath()
    return path
}
