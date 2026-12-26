import SwiftUI
import UIKit

/// Keep the 18 × 24 image and 19 mm pitch. Crop only the two outer
/// rebates to 3 mm each for the displayed strip and the bordered JPEG.
struct FilmGeometry {
    let count: Int
    let bordered: Bool
    static let pitch: CGFloat = 190
    static let holesPerFrame = 6
    static let holeSpacing = pitch / CGFloat(holesPerFrame)
    // Cut through the first and last holes. Adjacent frames share one centre.
    static func holeCenters(frames: Int) -> [CGFloat] {
        guard frames > 0 else { return [] }
        return (0...(frames * holesPerFrame)).map { CGFloat($0) * holeSpacing }
    }

    static func perforationPath(center: CGFloat, row: CGFloat) -> CGPath {
        let rect = CGRect(x: center - 4.875, y: row - 6, width: 9.75, height: 12)
        return CGPath(roundedRect: rect, cornerWidth: 2.25, cornerHeight: 2.25, transform: nil)
    }

    static let pictureHeight: CGFloat = 240
    static let rebate: CGFloat = 30
    static let stripHeight = pictureHeight + 2 * rebate
    var step: CGFloat { bordered ? Self.pitch : 180 }
    // The clean spread retains the original 10 px gutter at 1600 px high.
    private var cleanPair: Bool { !bordered && count == 2 }
    var size: CGSize { CGSize(width: step * CGFloat(count) + (cleanPair ? Self.pictureHeight / 160 : 0), height: bordered ? Self.stripHeight : Self.pictureHeight) }
    var aspect: CGFloat { size.width / size.height }

    func photo(_ slot: Int, in bounds: CGSize) -> CGRect {
        if cleanPair {
            let width = bounds.height * 0.75
            return CGRect(x: slot == 0 ? 0 : bounds.width - width, y: 0, width: width, height: bounds.height)
        }
        let x = CGFloat(slot) * step + (bordered ? 5 : 0)
        let y: CGFloat = bordered ? Self.rebate : 0
        return CGRect(x: x * bounds.width / size.width, y: y * bounds.height / size.height,
                      width: 180 * bounds.width / size.width, height: Self.pictureHeight * bounds.height / size.height)
    }

    func fitted(in available: CGSize) -> CGSize {
        guard count > 0 else { return .zero }
        let width = max(0, min(available.width, available.height * aspect))
        return CGSize(width: width, height: width / aspect)
    }

    /// Keep all output dimensions integral, independent of the display scale.
    /// Use the same ratio as the preview, keeping the photo at the source resolution where possible.
    func pixelSize(for sources: [CGSize], maxPixels: Int) -> CGSize? {
        guard (1...2).contains(count), sources.count == count, maxPixels > 0,
              sources.allSatisfy({ $0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0 }),
              let height = sources.map({ min($0.height, $0.width * 4 / 3) }).max() else { return nil }
        let divisor: CGFloat = bordered ? 10 : 60
        let unit = CGSize(width: size.width / divisor, height: size.height / divisor)
        let step = Self.pictureHeight / divisor
        let budget = sqrt(CGFloat(maxPixels) / (unit.width * unit.height))
        let scale = min(height / step, budget).rounded(.down)
        guard scale >= 1, scale * step >= min(480, height * 0.85) else { return nil }
        if cleanPair {
            // Round only the seam. Both images keep their full, integral 3:4 rectangles.
            var h = scale * step
            while h >= min(480, height * 0.85) && h >= step {
                let w = 1.5 * h + max(1, (h / 160).rounded())
                if w * h <= CGFloat(maxPixels) { return CGSize(width: w, height: h) }
                h -= step
            }
            return nil
        }
        return CGSize(width: unit.width * scale, height: unit.height * scale)
    }

    static func filled(_ source: CGSize, in box: CGRect) -> CGRect {
        guard source.width > 0 && source.height > 0 else { return box }
        let scale = max(box.width / source.width, box.height / source.height)
        let width = source.width * scale
        let height = source.height * scale
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
    }
}

struct FilmEdgeMarks: Sendable {
    let stock: String
    let process: String
    let pages: Int
    let indices: [Int]
    let shotAt: Date?
    let shotZone: TimeZone?

    init(sampleStock: FilmRecipe) {
        stock = sampleStock.name
        process = sampleStock.process.label
        pages = 1
        indices = [1, 2]
        shotAt = nil
        shotZone = nil
    }

    init(roll: Roll, frames: [Frame]) {
        let recipe = FilmCatalog.recipe(id: roll.filmId)
        stock = recipe.name
        process = recipe.process.label
        pages = max(1, (roll.frames.count + 1) / 2)
        indices = frames.map(\.index)
        shotAt = frames.first?.shotAt
        shotZone = frames.first?.imprintZone
    }

    static let ink = UIColor(displayP3Red: 214/255, green: 162/255, blue: 96/255, alpha: 1)
    static let base = UIColor(displayP3Red: 20/255, green: 14/255, blue: 9/255, alpha: 1)
    static let perforation = UIColor(displayP3Red: 201/255, green: 185/255, blue: 158/255, alpha: 1)

    // A fixed grain tile keeps the fibres stationary as the viewpoint changes.
    static let grain: CGImage? = {
        var seed: UInt32 = 135
        let bytes: [UInt8] = (0..<(256 * 256)).map { _ in
            seed = seed &* 1664525 &+ 1013904223
            return UInt8(seed >> 24)
        }
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 256,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: data, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }()

    // The six-pitch strip is continuous across frame boundaries. Clip the
    // texture to the rebate so the developed pixels are never painted over.
    static func drawBlackGold(in context: CGContext, count: Int, compact: Bool, backlit: Bool = false) {
        let geometry = FilmGeometry(count: count, bordered: true)
        let bounds = CGRect(origin: .zero, size: geometry.size)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        let row: CGFloat = compact ? 15 : 19
        context.setFillColor((backlit ? UIColor(red: 0.993, green: 0.985, blue: 0.935, alpha: 1) : perforation).cgColor)
        for center in FilmGeometry.holeCenters(frames: count) {
            for y in [row, bounds.height - row] {
                context.addPath(FilmGeometry.perforationPath(center: center, row: y))
            }
        }
        context.fillPath()
        guard !compact, let grain else { return }
        context.addRect(bounds)
        for slot in 0..<count {
            context.addRect(geometry.photo(slot, in: bounds.size))
        }
        context.clip(using: .evenOdd)
        context.setAlpha(0.032)
        context.draw(grain, in: CGRect(x: 0, y: 0, width: FilmGeometry.pitch / 3, height: 64), byTiling: true)
    }

    /// Pure film artwork. Selection, focus rings and save status are applied
    /// by the viewer outside this drawing, never by the image writer.
    func draw(in context: CGContext, size: CGSize, compact: Bool, backlit: Bool = false) {
        guard let first = indices.first, size.width > 0, size.height > 0 else { return }
        let pitch = FilmGeometry.pitch
        let width = CGFloat(indices.count) * pitch
        let height = FilmGeometry.stripHeight
        let page = max(1, (first + 1) / 2)
        let pageNumber = String(format: "%02d/%02d", page, pages)
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: size.width / width, y: size.height / height)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        Self.drawBlackGold(in: context, count: indices.count, compact: compact, backlit: backlit)
        guard !compact else { return }
        context.setFillColor(Self.ink.cgColor)
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ fontSize: CGFloat,
                   anchor: CGFloat = 0.5, spacing: CGFloat = 0.45) {
            let font = UIFont(name: "Menlo-Bold", size: fontSize) ?? UIFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: Self.ink, .kern: spacing
            ]
            let mark = text as NSString
            let origin = CGPoint(x: x - anchor * mark.size(withAttributes: attributes).width, y: y - mark.size(withAttributes: attributes).height / 2)
            mark.draw(at: origin, withAttributes: attributes)
        }
        let bottom = height - 6
        for (slot, number) in indices.enumerated() {
            let x = (CGFloat(slot) + 0.5) * pitch
            context.move(to: CGPoint(x: x - 13, y: 3))
            context.addLine(to: CGPoint(x: x - 13, y: 8))
            context.addLine(to: CGPoint(x: x - 9, y: 5.5))
            context.closePath()
            context.fillPath()
            label(filmRebate(number), x - 5, 5.5, 7.75, anchor: 0)
        }
        let typeSize = min(7.75, (66 / CGFloat(max(1, stock.count)) - 0.35) / 0.62)
        label(stock, 5, 5.75, typeSize, anchor: 0, spacing: 0.35)
        label(process, width - 5, 5.75, 7.75, anchor: 1)
        label(pageNumber, 5, bottom, 7.75, anchor: 0)
        label("HALF CAM", width / 2, bottom, 7.75, spacing: 1)
        for (i, bar) in [1, 2, 1, 3, 1, 1, 2, 3, 1, 2, 1, 1].enumerated() {
            context.fill(CGRect(x: width - 41.75 + CGFloat(i) * 3.25, y: bottom + 3.25 - (i % 3 == 0 ? 6.5 : 4.75), width: CGFloat(bar),
                                height: i % 3 == 0 ? 6.5 : 4.75))
        }
    }
}

extension EnvironmentValues {
    @Entry var printSpace: Namespace.ID? = nil
}

private extension View {
    @ViewBuilder func printPosition(_ id: UUID, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            opacity(0).background { Color.clear.matchedGeometryEffect(id: id, in: namespace) }
        } else {
            self
        }
    }
}

/// Uses the bordered JPEG artwork at view resolution. The photo and
/// selection controls stay separate so zooming never resamples the edge.
struct FilmBorder: View {
    let marks: FilmEdgeMarks
    var compact = false

    var body: some View {
        Canvas { context, box in
            context.withCGContext { marks.draw(in: $0, size: box, compact: compact) }
        }
        .background(Color(uiColor: FilmEdgeMarks.base))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var albumHits: Set<UUID>? = nil
    @Entry var albumFavoritesEnabled = false
}

struct FilmStrip: View {
    @Environment(\.albumHits) private var hits
    @Environment(\.albumFavoritesEnabled) private var favoritesEnabled
    @Environment(\.printSpace) private var printSpace
    let roll: Roll
    let frames: [Frame]
    var bordered = true
    var compact = false
    var selected: UUID?
    var kind: FrameStill.Kind = .preview
    var lesson = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var choose: ((Int) -> Void)?
    var enlarge: ((Int) -> Void)?
    var negative = false
    var reveal: Double = 1
    var rightReveal: Double?
    var movingCover = false

    var body: some View {
        let film = FilmGeometry(count: frames.count, bordered: bordered)
        let marks = FilmEdgeMarks(roll: roll, frames: frames)
        GeometryReader { geo in
            let size = film.fitted(in: geo.size)
            ZStack(alignment: .topLeading) {
                if bordered {
                    FilmBorder(marks: marks, compact: compact)
                } else if frames.count == 2 {
                    Color.black.frame(width: size.width, height: size.height)
                }
                ForEach(Array(frames.enumerated()), id: \.element.id) { slot, frame in
                    let photo = film.photo(slot, in: size)
                    let highlighted = frame.id == selected && frames.count > 1
                    ZStack {
                        if negative {
                            FrameStill(roll: roll, frame: frame, kind: .negative, empty: Color(hex: 0x4a301c))
                        }
                        FrameStill(roll: roll, frame: frame, kind: kind).opacity(slot == 0 ? reveal : (rightReveal ?? reveal))
                    }
                    .frame(width: photo.width, height: photo.height)
                    .clipped()
                    .opacity(hits?.contains(frame.id) == false ? 0.32 : 1)
                    .brightness(lesson && selected != nil && !highlighted ? -0.28 : 0)
                    .overlay {
                        if lesson && selected == nil && slot == 0 {
                            FilmCorners().stroke(MarkII.lightGold, style: .init(lineWidth: 2, lineCap: .round))
                                .padding(5).shadow(color: .black, radius: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if hits?.contains(frame.id) == true {
                            Capsule().fill(MarkII.lightGold).frame(width: 16, height: 3).padding(3).shadow(radius: 1)
                        }
                    }
                    .overlay {
                        if highlighted {
                            FilmCorners().stroke(MarkII.lightGold, style: .init(lineWidth: 1.5, lineCap: .square))
                                .padding(-min(2.7, photo.width / 65)).shadow(color: .black, radius: 0.8)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        // Keep viewer state out of the printed border and the reveal.
                        if favoritesEnabled, choose != nil, frames.count == 2, frame.favorite == true,
                           frames.contains(where: { $0.favorite != true }) {
                            Image(systemName: "heart.fill").font(.caption.bold())
                                .foregroundStyle(MarkII.lightGold).padding(6)
                                .background(.black.opacity(0.72), in: Circle()).padding(6)
                                .allowsHitTesting(false)
                        }
                    }
                    .animation(lesson && !reduced ? HalfMotion.optical : nil, value: selected)
                    .position(x: photo.midX, y: photo.midY)
                    .accessibilityHidden(true)
                    if let choose {
                        let w = size.width / CGFloat(max(1, frames.count))
                        Color.clear.frame(width: w, height: size.height)
                            .contentShape(Rectangle())
                            .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { result in
                                switch result {
                                case .first: (enlarge ?? choose)(slot)
                                case .second: choose(slot)
                                }
                            })
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(L("第 \(frame.index) 格"))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityValue(favoritesEnabled && frame.favorite == true ? L("已收藏") : "")
                            .accessibilityAddTraits(highlighted ? .isSelected : [])
                            .accessibilityAction { choose(slot) }
                            .accessibilityIdentifier("album.frame.\(frame.index)")
                            .position(x: w * (CGFloat(slot) + 0.5), y: size.height / 2)
                    }
                }
            }
            .printPosition(roll.id, in: movingCover ? printSpace : nil)
            .frame(width: size.width, height: size.height)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }
}

private struct FilmCorners: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let length = min(13, rect.width * 0.12)
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                path.move(to: CGPoint(x: x + (x == rect.minX ? length : -length), y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + (y == rect.minY ? length : -length)))
            }
        }
        return path
    }
}
