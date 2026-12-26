import UIKit
import CoreText

/// Ink is stored in page coordinates, separately from the cassette's original label.
struct ContactNotes: Codable, Equatable, Sendable {
    struct Stroke: Codable, Equatable, Sendable {
        var first: Int
        var points: [CGPoint]
    }
    var marked = Set<Int>()
    var lines: [Stroke] = []
    var name = ""
    var ink: [Data] = []
    var tape = true
    var shift: CGFloat = 0
    var lift: CGFloat = 0
    var angle: CGFloat = -2
    // Old notes use a fixed footer offset. New placements follow the page height across a spread.
    var tapeY: CGFloat?
    static let angles: ClosedRange<CGFloat> = -90...90
    var pointCount: Int { lines.reduce(0) { $0 + $1.points.count } }

    static func load(_ roll: Roll) -> Self {
        if let data = roll.contactNotes, let saved = try? JSONDecoder().decode(Self.self, from: data),
           saved.marked.allSatisfy(roll.frames.indices.contains),
           saved.lines.count <= 128, saved.pointCount <= 6500,
           saved.lines.allSatisfy({ $0.points.allSatisfy { abs($0.x) < 5000 && abs($0.y) < 5000 } }),
           saved.ink.count <= 128, saved.ink.reduce(0, { $0 + $1.count }) <= 32768,
           saved.ink.allSatisfy({ (2...4096).contains($0.count) && $0.count.isMultiple(of: 2) }),
           saved.name.utf8.count <= 1024, Self.angles.contains(saved.angle),
           abs(saved.shift) <= ContactPage.width, (0...1).contains(saved.tapeY ?? 0), abs(saved.lift) <= 12 { return saved }
        return Self(name: roll.albumName ?? "", ink: roll.labelInk)
    }

    func tapeRect(_ page: ContactPage) -> CGRect {
        let size = CGSize(width: 576, height: 137)
        let radians = angle * .pi / 180
        let w = abs(cos(radians)), h = abs(sin(radians))
        let dx = (size.width * w + size.height * h) / 2 + 12
        let dy = (size.width * h + size.height * w) / 2 + 12
        let x = min(ContactPage.width - dx, max(dx, 1114 + shift))
        let preferredY = tapeY.map { $0 * page.height } ?? (page.height - 127.5 + lift)
        let y = min(page.height - dy, max(dy, preferredY))
        return CGRect(x: x - size.width/2, y: y - size.height/2, width: size.width, height: size.height)
    }

    mutating func placeTape(at point: CGPoint, on page: ContactPage) {
        shift = point.x - 1114
        tapeY = point.y / page.height
        let box = tapeRect(page)
        shift = box.midX - 1114
        tapeY = box.midY / page.height
    }
}

struct ContactOutput: Equatable, Sendable {
    enum Style: CaseIterable, Sendable { case print, desk, feature }
    enum Ratio: CaseIterable, Sendable {
        case portrait, post, story
        var label: String {
            switch self { case .portrait: "3:4"; case .post: "4:5"; case .story: "9:16" }
        }
        var height: CGFloat {
            switch self { case .portrait: 2000; case .post: 1875; case .story: 2667 }
        }
    }
    var notes: ContactNotes
    var style: Style = .print
    var ratio: Ratio = .portrait
    var annotations = true
    var sleeve = false
    var hero: Int?
    var deskPosition: CGFloat = 0
    func height(_ page: ContactPage) -> CGFloat { style == .print ? page.height : ratio.height }
}

private extension CGContext {
    func paint(_ rect: CGRect, _ color: UIColor) {
        setFillColor(color.cgColor)
        fill(rect)
    }
    func shade(_ rect: CGRect, _ colors: [UIColor], across: Bool = false) {
        guard let gradient = CGGradient(colorsSpace: nil, colors: colors.map(\.cgColor) as CFArray, locations: nil) else { return }
        saveGState()
        clip(to: rect)
        drawLinearGradient(gradient, start: rect.origin,
                           end: CGPoint(x: across ? rect.maxX : rect.minX, y: across ? rect.minY : rect.maxY), options: [])
        restoreGState()
    }
    func speckle(_ rect: CGRect, strength: CGFloat, pitch: CGFloat = 260) {
        guard let tile = ContactSheet.grain else { return }
        saveGState()
        clip(to: rect)
        setAlpha(strength)
        setBlendMode(.softLight)
        draw(tile, in: CGRect(x: 0, y: 0, width: pitch, height: pitch), byTiling: true)
        restoreGState()
    }
}

private func pigment(_ rgb: Int, _ alpha: CGFloat = 1) -> UIColor {
    UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

private func letter(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ width: CGFloat,
                    _ color: UIColor, face: String? = nil, center: Bool = false) {
    var font = face.flatMap { UIFont(name: $0, size: size) } ?? .monospacedSystemFont(ofSize: size, weight: .medium)
    let string = text as NSString
    let w = string.size(withAttributes: [.font: font]).width
    if w > width { font = font.withSize(size * width / w) }
    let measured = string.size(withAttributes: [.font: font])
    string.draw(at: CGPoint(x: x - (center ? measured.width / 2 : 0), y: y - measured.height / 2),
                withAttributes: [.font: font, .foregroundColor: color])
}

extension ContactSheet {
    fileprivate static let grain: CGImage? = {
        var rng = SeededRandom(400)
        let bytes = Data((0..<(256 * 256)).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 256,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }()
    private func imprint(_ c: CGContext, page: ContactPage) {
        let y = page.height - 116
        let ink = pigment(0x203253, 0.91)
        c.saveGState()
        c.translateBy(x: 93, y: y)
        c.rotate(by: -0.036)
        letter("HALF CAM", 0, -30, 42, 198, ink, face: "Courier-Bold")
        for (i, glyph) in "彩色冲印部".enumerated() {
            letter(String(glyph), CGFloat(i)*40, 16, 30, 34, ink, face: "SongtiSC-Semibold")
        }
        c.paint(CGRect(x: 1, y: 45, width: 194, height: 2.4), ink)
        var random = SeededRandom(UInt64(rollID.uuid.1)+31)
        for _ in 0..<790 {
            let x = CGFloat(random.unit())*200, y = CGFloat(random.unit())*101-52
            c.paint(CGRect(x: x, y: y, width: 1.2, height: 1.6), pigment(0xf7f2eb,0.46))
        }
        c.restoreGState()
        let carbon = pigment(0x302929,0.9)
        let range = String(format: "%02d–%02d", cells[page.slots.lowerBound].number, cells[page.slots.upperBound-1].number)
        let code = String(rollID.uuidString.prefix(6))
        letter(stock.uppercased()+"   "+process, 351, y-27, 32, 377, carbon, face: "Courier")
        letter("No. "+code+"   "+date, 351, y+22, 29, 377, carbon, face: "Courier")
        if pages.count > 1 {
            letter(range, 351, y+61, 20, 245, carbon, face: "Courier")
        }
    }

    private func sidelight(_ c: CGContext, area: CGRect, power: CGFloat) {
        c.saveGState()
        c.clip(to: area)
        let colors = [pigment(0xffefd8,power),pigment(0xfff2dc,power*0.26),UIColor.clear]
        if let gradient = CGGradient(colorsSpace: nil, colors: colors.map(\.cgColor) as CFArray, locations: nil) {
            let center = CGPoint(x: area.minX-45,y: area.minY)
            c.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                 endCenter: center, endRadius: area.width*0.64, options: [])
        }
        c.restoreGState()
    }

    func printBase(_ page: ContactPage, _ c: CGContext, photo: (URL, CGRect) -> Bool) -> Bool {
        let paper = CGRect(x: 0, y: 0, width: ContactPage.width, height: page.height)
        let bed = CGRect(x: 32, y: 32, width: 1436, height: page.height - 264)
        let black = pigment(0x0c0b0d)
        c.shade(paper, [pigment(0xfaf8ef), pigment(0xedeae1), pigment(0xf6f3ea)], across: true)
        c.paint(bed, black)
        let p = page.pitch, b = page.band
        for i in page.slots {
            let box = page.photo(i)
            let edge = box.insetBy(dx: -p * 0.026, dy: -b)
            let row = (i - page.slots.lowerBound) / page.columns
            let amber = pigment(row.isMultiple(of: 2) ? 0xd8a264 : 0xd49b61, 0.72)
            c.shade(edge.insetBy(dx: -0.35, dy: 0),
                    [pigment(0x131011),pigment(0x100e0f),pigment(0x100e10),pigment(0x141112)])
            c.saveGState()
            c.setShadow(offset: .zero, blur: p*0.007*hypot(c.ctm.a,c.ctm.b), color: black.cgColor)
            // Preserve paper coordinates for existing pencil strokes. Clip shared
            // half-holes at each cell boundary, using the same die as the strip.
            c.clip(to: edge)
            c.translateBy(x: edge.minX, y: edge.minY)
            let unit = p / FilmGeometry.pitch
            c.scaleBy(x: unit, y: unit)
            // The paper print transmits less light than the viewer's light table.
            c.setFillColor(FilmEdgeMarks.perforation.withAlphaComponent(0.42).cgColor)
            for center in FilmGeometry.holeCenters(frames: 1) {
                for y in [CGFloat(19), edge.height / unit - 19] {
                    c.addPath(FilmGeometry.perforationPath(center: center, row: y))
                }
            }
            c.fillPath()
            let code = filmRebate(cells[i].number)
            c.restoreGState()
            let x = edge.minX + p * 0.055
            let text = i.isMultiple(of: 2) ? stock.uppercased() : "◀  135   18×24"
            letter(text, x, box.minY - p*0.056, p*0.064, p*0.88, amber)
            letter("▸  " + code, x, box.maxY + p*0.055, p*0.072, p*0.38, amber)
            if i.isMultiple(of: 2) {
                // A visual edge pattern, never an encoded identifier.
                var rng = SeededRandom(UInt64(i + iso))
                var bar = box.midX
                while bar < box.maxX - p*0.036 {
                    let w = p * (0.004 + CGFloat(rng.unit()) * 0.011)
                    c.paint(CGRect(x: bar, y: box.maxY + p*0.025, width: w, height: p*0.055), amber)
                    bar += w + p * (0.006 + CGFloat(rng.unit()) * 0.01)
                }
            }
            guard let url = cells[i].url, photo(url, box) else { return false }
            c.setStrokeColor(pigment(0x160f08,0.36).cgColor)
            c.setLineWidth(1.2)
            c.stroke(box)
        }
        c.saveGState()
        c.clip(to: bed)
        c.shade(bed, [pigment(0xfff6df,0.012), .clear, pigment(0xb9d8fc,0.015)], across: true)
        c.restoreGState()
        imprint(c, page: page)
        sidelight(c, area: paper, power: 0.105)
        c.speckle(paper, strength: 0.19, pitch: 278)
        c.speckle(paper, strength: 0.09, pitch: 110)
        return true
    }

    func annotations(_ notes: ContactNotes, page: ContactPage, in c: CGContext, visible: Bool = true) {
        if visible {
            c.saveGState()
            c.clip(to: CGRect(x: 32, y: 32, width: 1436, height: page.height - 264))
            for i in page.slots where notes.marked.contains(i) {
                let outline = page.pencilMark(i, rollID: rollID)
                c.saveGState()
                c.addPath(outline)
                c.clip()
                c.paint(outline.boundingBox, Self.pencil)
                c.speckle(outline.boundingBox, strength: 0.8, pitch: 265)
                c.restoreGState()
            }
            for stroke in notes.lines where stroke.first == page.slots.lowerBound {
                Self.write(stroke.points, width: max(5, page.pitch * 0.024), color: Self.pencil, in: c)
            }
            c.restoreGState()
        }
        if notes.tape { tape(notes, page: page, in: c) }
    }

    static func write(_ points: [CGPoint], width: CGFloat, color: UIColor, in c: CGContext) {
        guard var last = points.first else { return }
        c.setLineCap(.round)
        c.setStrokeColor(color.cgColor)
        c.setFillColor(color.cgColor)
        if points.count == 1 {
            c.fillEllipse(in: CGRect(origin: last, size: .zero).insetBy(dx: -width/2, dy: -width/2))
        }
        c.move(to: last)
        for (i, point) in points.enumerated().dropFirst() {
            let end = i == points.count-1 ? point : CGPoint(x: (last.x+point.x)/2, y: (last.y+point.y)/2)
            let t = CGFloat(i) / CGFloat(points.count)
            c.setLineWidth(width * (0.85 + 0.25 * sin(t * .pi) + 0.08 * cos(CGFloat(i)*0.6)))
            c.addQuadCurve(to: end, control: last)
            c.strokePath()
            c.move(to: end)
            last = point
        }
        c.beginPath()
    }

    private func tape(_ notes: ContactNotes, page: ContactPage, in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        let box = notes.tapeRect(page)
        c.translateBy(x: box.midX, y: box.midY)
        c.rotate(by: notes.angle * .pi / 180)
        c.translateBy(x: -box.width/2, y: -box.height/2)
        let area = CGRect(origin: .zero, size: box.size)
        let paper = TapeTear(seed: rollID.paperSeed ^ 173)
        let tear = paper.outline(area)
        c.saveGState()
        let device = hypot(c.ctm.a,c.ctm.b)
        c.setShadow(offset: CGSize(width: device, height: 3*device), blur: 5*device, color: pigment(0x412605,0.38).cgColor)
        c.setFillColor(pigment(0xe9d9ae).cgColor)
        c.addPath(tear)
        c.fillPath()
        c.restoreGState()
        c.addPath(tear)
        c.clip()
        paper.drawPaper(in: c, area: area)
        let pen = pigment(0x243654)
        let pad = area.insetBy(dx: area.width * TapeTear.margin, dy: 14)
        if notes.ink.isEmpty {
            let text = notes.name.isEmpty ? date + "   /   135 HALF" : notes.name
            let candidates = ["Noteworthy-Bold", "HalfCamScriptTC-Regular", script, "HalfCamZhiMangXing-Regular"]
            let face = candidates.first { name in
                guard let font = UIFont(name: name, size: 30) else { return false }
                let set = CTFontCopyCharacterSet(font as CTFont) as CharacterSet
                return text.unicodeScalars.allSatisfy { set.contains($0) }
            } ?? "HelveticaNeue-Medium"
            if !notes.name.isEmpty && text.count > 11 {
                let mid = text.index(text.startIndex, offsetBy: (text.count+1)/2)
                letter(String(text[..<mid]), area.midX, area.midY-31, 50, pad.width, pen, face: face, center: true)
                letter(String(text[mid...]), area.midX, area.midY+31, 50, pad.width, pen, face: face, center: true)
            } else {
                letter(text, area.midX, area.midY, notes.name.isEmpty ? 43 : 82, pad.width, pen, face: face, center: true)
            }
        } else {
            for stroke in notes.ink {
                let points = stride(from: 0, to: stroke.count-1, by: 2).map { i in
                    CGPoint(x: pad.minX + CGFloat(stroke[i])*pad.width/255, y: pad.minY + CGFloat(stroke[i+1])*pad.height/255)
                }
                Self.write(points, width: 3.7, color: pen, in: c)
            }
        }
    }
}

extension ContactSheet {
    /// Draw directly into the final bitmap. No upscaling of the on-screen preview.
    func compose(_ page: ContactPage, options: ContactOutput?, in c: CGContext,
                 photo: (URL, CGRect, CGFloat) -> Bool) -> Bool {
        let style = options?.style ?? .print
        let height = options?.height(page) ?? page.height
        let canvas = CGRect(x: 0, y: 0, width: 1500, height: height)
        func shadow(_ box: CGRect) {
            c.saveGState()
            let device = hypot(c.ctm.a,c.ctm.b)
            c.setShadow(offset: CGSize(width: 6*device, height: 21*device), blur: 43*device, color: pigment(0x090606,0.63).cgColor)
            c.paint(box, pigment(0xddd8cd))
            c.setShadow(offset: CGSize(width: device, height: 4*device), blur: 5*device, color: pigment(0x000000,0.63).cgColor)
            c.paint(box, pigment(0xf6f3e9))
            c.restoreGState()
        }
        var scale: CGFloat = 1
        if let options, style != .print {
            c.shade(canvas, [pigment(0x463f39),pigment(0x292623),pigment(0x211e1b)], across: true)
            sidelight(c, area: canvas, power: 0.32)
            c.speckle(canvas, strength: 0.30, pitch: 299)
            var wear = SeededRandom(7783)
            for _ in 0..<1700 {
                let x = CGFloat(wear.unit())*1500, y = CGFloat(wear.unit())*height
                let length = CGFloat(15+180*wear.unit()*wear.unit())
                let angle = CGFloat(3.14*wear.unit())
                c.move(to: CGPoint(x: x,y: y))
                c.addLine(to: CGPoint(x: x+length*cos(angle),y: y+length*sin(angle)))
                c.setLineWidth(CGFloat(0.32+wear.unit()*1.25))
                c.setStrokeColor(pigment(0xe3d5bf,CGFloat(wear.unit())*0.215).cgColor)
                c.strokePath()
            }
            if style == .desk {
                scale = min(0.937, (height-176) / page.height)
                let clearance = max(0, (height - scale * page.height) / 2 - 90)
                let mid = height / 2 + clearance * options.deskPosition
                if options.sleeve {
                    c.saveGState()
                    c.translateBy(x: 750+37*scale, y: mid-59*scale)
                    c.rotate(by: -0.065)
                    c.scaleBy(x: scale, y: scale)
                    let bag = CGRect(x: -692, y: -page.height/2, width: 1384, height: page.height*0.93)
                    shadow(bag)
                    c.shade(bag, [pigment(0xe2c298),pigment(0xae8157),pigment(0xc69869)], across: true)
                    c.speckle(bag, strength: 0.28)
                    for offset in [CGFloat(0),2] {
                        c.move(to: CGPoint(x: bag.maxX-1, y: bag.minY+offset))
                        c.addLine(to: CGPoint(x: bag.maxX-100,y: bag.minY+110+offset))
                        c.setStrokeColor(pigment(offset == 0 ? 0x573519 : 0xffdfb8,0.8).cgColor)
                        c.setLineWidth(1.6)
                        c.strokePath()
                    }
                    c.restoreGState()
                }
                c.translateBy(x: 750, y: mid)
                c.rotate(by: -0.027)
            } else {
                guard let hero = options.hero, cells.indices.contains(hero), let url = cells[hero].url else { return false }
                let h = min(height*0.62, 1520)
                let rect = CGRect(x: -0.375*h, y: -h/2, width: h*0.75, height: h)
                c.saveGState()
                c.translateBy(x: 680, y: h/2 + 105)
                c.rotate(by: -0.051)
                var mount = rect.insetBy(dx: -34, dy: -34)
                mount.size.height += 57
                shadow(mount)
                letter("№ " + String(format: "%02d", cells[hero].number),
                       rect.minX, rect.maxY + 45, 36, 180, pigment(0x332c24), face: "Noteworthy-Bold")
                c.speckle(mount, strength: 0.13)
                guard photo(url, rect, 1) else { c.restoreGState(); return false }
                c.restoreGState()
                scale = min(0.74, (height-h-162) / page.height)
                c.translateBy(x: 915, y: height-96-page.height*scale/2)
                c.rotate(by: 0.042)

            }
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: -750, y: -page.height/2)
            shadow(CGRect(x: 0, y: 0, width: 1500, height: page.height))
        }
        guard printBase(page, c, photo: { photo($0, $1, scale) }) else { return false }
        if let options { annotations(options.notes, page: page, in: c, visible: options.annotations) }
        return true
    }
}

// A roll keeps its tear across editing, the cassette and the lab envelope.
// Sample in normalized coordinates so preview size never changes the silhouette.
struct TapeTear {
    static let margin: CGFloat = 0.15
    static let editorMargin: CGFloat = 0.07

    // Uniform scaling keeps the archived handwriting aspect ratio intact.
    static func writingRect(_ size: CGSize) -> CGRect {
        CGRect(origin: .zero, size: size).insetBy(dx: size.width * editorMargin, dy: size.height * editorMargin)
    }

    let seed: UInt64
    var editing = false

    func outline(_ rect: CGRect, inner: Bool = false) -> CGPath {
        let path = CGMutablePath()
        var rng = SeededRandom(seed ^ 0xb4a1)
        let unit = rect.width / 3
        for right in [true, false] {
            // Each end gets its own coarse fracture, with smaller tears riding on it.
            let mode = rng.next() % 5
            let reverse = rng.unit() < 0.5
            let peak = 0.23 + rng.unit() * 0.54
            let depth = 0.28 + rng.unit() * 0.10
            let span = 0.16 + rng.unit() * 0.26
            let step = 0.075 + rng.unit() * 0.08
            var drift = 0.0, nap = 0.0
            for i in 0...240 {
                let t = Double(i) / 240
                let u = reverse ? 1 - t : t
                drift = drift * 0.94 + (rng.unit() - 0.5) * 0.017
                nap = nap * 0.89 + rng.unit() * 0.11
                let distance = (u - peak) / span
                let notch = max(0, 1 - abs(distance) * (distance < 0 ? 1.6 : 0.78))
                let fracture: Double
                switch mode {
                case 0: fracture = depth * u
                case 1: fracture = depth * notch + step * max(0, 1 - 4 * u)
                case 2: fracture = depth * max(0, 1 - u * 2.2) + step * notch
                case 3: fracture = depth * min(1, max(0, (u - peak) * 8)) * (1.2 - 0.5 * u)
                default: fracture = step * (u + notch * 0.6)
                }
                let fibre = (rng.unit() - 0.5) * 0.014 + (rng.unit() < 0.055 ? -0.014 : 0)
                let lip = 0.003 + 0.055 * nap * nap + (rng.unit() - 0.5) * 0.013
                let cut = 0.025 + fracture + drift + fibre
                // Compress only the torn ends while editing, leaving the print unchanged.
                let tear = min(rect.width * 0.14, unit * (max(0, cut) + (inner ? max(0, lip) : 0)))
                let inset = editing ? tear * 0.4 : tear
                let p = CGPoint(x: right ? rect.maxX - inset : rect.minX + inset,
                                y: rect.minY + rect.height * (right ? t : 1 - t))
                if right && i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
        }
        path.closeSubpath()
        return path
    }
}

extension TapeTear {
    // Bake the paper stock once. The larger mottling and the fine tooth are
    // separate scales so small labels do not collapse into horizontal stripes.
    private static let stock: CGImage? = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let area = CGRect(x: 0, y: 0, width: 360, height: 120)
        return UIGraphicsImageRenderer(size: area.size, format: format).image { r in
            let c = r.cgContext
            c.shade(area, [pigment(0xf4ecd5), pigment(0xfbf5e3), pigment(0xf6eed9), pigment(0xefe4cc)])
            var rng = SeededRandom(400)
            if let grain = ContactSheet.grain {
                c.saveGState()
                c.setBlendMode(.multiply)
                c.interpolationQuality = .medium
                for (pitch, opacity) in [(100.0, 0.066), (430.0, 0.043), (2300.0, 0.035)] {
                    c.setAlpha(opacity)
                    c.draw(grain, in: CGRect(x: -pitch * 0.12, y: -pitch * 0.23, width: pitch, height: pitch), byTiling: true)
                }
                c.restoreGState()
            }
            for light in [false, true] {
                c.setStrokeColor((light ? pigment(0xffffff, 0.39) : pigment(0x816638, 0.075)).cgColor)
                c.setLineWidth(0.28)
                for _ in 0..<3400 {
                    let x = rng.unit() * area.width, y = rng.unit() * area.height
                    let length = 0.5 + rng.unit() * 5
                    let angle = (rng.unit() - 0.5) * 3.1
                    let end = CGPoint(x: x + cos(angle) * length, y: y + sin(angle) * length)
                    c.move(to: CGPoint(x: x, y: y))
                    c.addQuadCurve(to: end, control: CGPoint(x: (x + end.x) / 2,
                                                           y: (y + end.y) / 2 + rng.unit() - 0.5))
                }
                c.strokePath()
            }
        }.cgImage
    }()

    func drawPaper(in c: CGContext, area: CGRect) {
        c.saveGState()
        defer { c.restoreGState() }
        c.paint(area, pigment(0xfffaea))
        c.addPath(outline(area, inner: true))
        c.clip()
        var rng = SeededRandom(seed ^ 0xa437)
        if let stock = Self.stock {
            c.saveGState()
            c.translateBy(x: -area.width * rng.unit() * 0.12, y: area.height * (1 + rng.unit() * 0.10))
            c.scaleBy(x: 1.14, y: -1.12)
            c.draw(stock, in: area)
            c.restoreGState()
        }
        // A few shallow compression folds starting at the torn ends.
        for right in [false, true] {
            for _ in 0..<3 {
                c.saveGState()
                c.translateBy(x: right ? area.width : 0, y: area.height * rng.unit())
                c.scaleBy(x: right ? -1 : 1, y: 1)
                c.rotate(by: (rng.unit() - 0.5) * 1.45)
                let length = area.height * (0.18 + rng.unit() * 0.42)
                let half = area.height * (0.012 + rng.unit() * 0.035)
                c.move(to: CGPoint(x: 0, y: -half))
                c.addLine(to: CGPoint(x: length, y: 0))
                c.addLine(to: CGPoint(x: 0, y: half))
                c.closePath()
                c.clip()
                c.shade(CGRect(x: 0, y: -half, width: length, height: 2 * half),
                        [.clear, pigment(0x896336, 0.09), pigment(0xffffff, 0.34), .clear])
                c.restoreGState()
            }
        }
        let rim = area.height * 0.009
        c.paint(CGRect(x: 0, y: 0, width: area.width, height: rim), pigment(0xffffff, 0.6))
        c.paint(CGRect(x: 0, y: area.height - rim, width: area.width, height: rim), pigment(0x77572d, 0.25))
    }
}
