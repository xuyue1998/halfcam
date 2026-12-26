import SwiftUI
import CoreImage

// Screen-only tiles keep the paper grain out of the transition's drawing work.
// The print renderer still draws the full seeded paths at its output scale.
private struct PickupScreenKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var pickupScreen: Bool {
        get { self[PickupScreenKey.self] }
        set { self[PickupScreenKey.self] = newValue }
    }
}

struct LabPaper: View {
    var kraft: Bool
    var seed: UInt64 = 0
    var body: some View {
        LinearGradient(colors: (kraft ? [0xe4ba7c, 0xc69356, 0xd6a464, 0xbb844a]
                                      : [0xfff9e7, 0xf6edd6, 0xfffaed, 0xede1c6]).map { Color(hex: $0) },
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                if pickupScreen, let tile = kraft ? Self.kraftTile : Self.slipTile {
                    Rectangle().fill(ImagePaint(image: tile))
                } else {
                    fibers
                }
            }
    }

    @Environment(\.pickupScreen) private var pickupScreen
    private static let kraftTile = tile(kraft: true)
    private static let slipTile = tile(kraft: false)

    private static func tile(kraft: Bool) -> Image? {
        let renderer = ImageRenderer(content: LabPaper(kraft: kraft).fibers.frame(width: 72, height: 72))
        renderer.scale = 3
        return renderer.uiImage.map { Image(uiImage: $0) }
    }

    private var fibers: some View {
        Canvas { context, size in
            var random = SeededRandom(seed ^ (kraft ? 135 : 400))
            for layer in 0..<4 {
                var flecks = Path()
                let density = kraft ? 0.09 : 0.045
                for _ in 0..<Int(size.width * size.height * density) {
                    let x = random.unit() * size.width
                    let y = random.unit() * size.height
                    flecks.move(to: CGPoint(x: x, y: y))
                    let dx = layer == 0 ? 1 + random.unit() * 3 : 0.2 + random.unit()
                    flecks.addLine(to: CGPoint(x: x + dx, y: y + (random.unit() - 0.5) * dx))
                }
                let color: Color = layer.isMultiple(of: 2) ? Color(hex: 0x633a17) : .white
                context.stroke(flecks, with: .color(color.opacity(kraft ? 0.135 : 0.078)),
                               lineWidth: layer == 0 ? 0.32 : 0.58)
            }
        }
    }
}

// Light across slightly buckled stock, with the ink broken up by the paper grain.
private struct ReceiptSurface: View {
    let compact: Bool
    let seed: UInt64
    var body: some View {
        let umber = Color(hex: 0x754414)
        LinearGradient(stops: [
            .init(color: umber.opacity(0.20), location: 0),
            .init(color: .white.opacity(0.16), location: 0.026),
            .init(color: .clear, location: 0.12),
            .init(color: umber.opacity(0.075), location: 0.32),
            .init(color: .clear, location: 0.45),
            .init(color: .white.opacity(0.12), location: 0.62),
            .init(color: umber.opacity(0.07), location: 0.86),
            .init(color: .white.opacity(0.20), location: 0.974),
            .init(color: umber.opacity(0.22), location: 1)
        ], startPoint: .leading, endPoint: .trailing)
        .overlay {
            Canvas { ctx, size in
                let w = size.width, h = size.height
                var random = SeededRandom(seed ^ 2203)
                // Fine lint on the face of the paper catches light across the type.
                var lint = Path()
                for _ in 0..<Int(w * h * 0.044) {
                    let x = random.unit() * w, y = random.unit() * h
                    lint.move(to: CGPoint(x: x, y: y))
                    lint.addLine(to: CGPoint(x: x + random.unit() * 1.4, y: y + random.unit() - 0.5))
                }
                ctx.stroke(lint, with: .color(.white.opacity(0.26)), lineWidth: 0.48)
                guard !compact else { return }
                let y = h * (0.49 + random.unit() * 0.07)
                var crease = Path()
                crease.move(to: CGPoint(x: 0, y: y))
                crease.addLine(to: CGPoint(x: w, y: y - 3))
                ctx.stroke(crease, with: .color(.brown.opacity(0.07)), lineWidth: 1)
                ctx.drawLayer { layer in
                    layer.translateBy(x: 0, y: 1)
                    layer.stroke(crease, with: .color(.white.opacity(0.46)), lineWidth: 0.65)
                }
                guard seed % 3 != 0 else { return }
                // A turned corner casts a narrow shadow onto the face of the slip.
                var corner = Path()
                corner.move(to: CGPoint(x: w - 19, y: 0))
                corner.addQuadCurve(to: CGPoint(x: w - 16, y: 17), control: CGPoint(x: w - 15, y: 8))
                corner.addQuadCurve(to: CGPoint(x: w, y: 15), control: CGPoint(x: w - 10, y: 14))
                corner.closeSubpath()
                ctx.addFilter(.shadow(color: .black.opacity(0.35), radius: 1.8, x: -1, y: 1.5))
                ctx.fill(corner, with: .linearGradient(Gradient(colors: [0xc9b68c, 0xfffcef, 0xe8dabe].map { Color(hex: $0) }),
                    startPoint: CGPoint(x: w - 8, y: 6), endPoint: CGPoint(x: w - 16, y: 17)))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct ReceiptEdge: Shape {
    let compact: Bool
    let seed: UInt64
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: .zero)
        var random = SeededRandom(seed ^ 135)
        let turn: CGFloat = compact || seed % 3 == 0 ? 0 : 19
        let teeth = max(1, Int((rect.width - turn) / 3.5))
        let pitch = (rect.width - turn) / CGFloat(teeth)
        for i in 0..<teeth {
            let depth = (compact ? 1.0 : 1.6) + random.unit() * 1.3
            p.addLine(to: CGPoint(x: (CGFloat(i) + 0.35 + random.unit() * 0.3) * pitch, y: depth))
            p.addLine(to: CGPoint(x: CGFloat(i + 1) * pitch, y: 0))
        }
        if turn > 0 { p.addLine(to: CGPoint(x: rect.width, y: 15)) }
        p.addLine(to: CGPoint(x: rect.width, y: rect.height))
        p.addLine(to: CGPoint(x: 0, y: rect.height))
        p.closeSubpath()
        return p
    }
}

private struct EnvelopeLip: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(19, rect.height * 0.34)
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: rect.midX - radius, y: 0))
        path.addArc(center: CGPoint(x: rect.midX, y: 0), radius: radius,
                    startAngle: .degrees(180), endAngle: .zero, clockwise: true)
        path.addLine(to: CGPoint(x: rect.width, y: 0))
        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: rect.height))
        path.closeSubpath()
        return path
    }
}

// Thin exposed paper core and compressed gussets. Keep the illumination
// anchored to the pocket when the slip and prints move behind its lip.
private struct PocketCreases: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: .white.opacity(0.30), location: 0),
            .init(color: .clear, location: 0.019),
            .init(color: .black.opacity(0.045), location: 0.09),
            .init(color: .clear, location: 0.25),
            .init(color: .clear, location: 0.81),
            .init(color: .black.opacity(0.12), location: 0.968),
            .init(color: .white.opacity(0.09), location: 0.986),
            .init(color: .black.opacity(0.2), location: 1)
        ], startPoint: .top, endPoint: .bottom)
        .overlay {
            LinearGradient(stops: [
                .init(color: .black.opacity(0.14), location: 0),
                .init(color: .white.opacity(0.12), location: 0.025),
                .init(color: .clear, location: 0.12),
                .init(color: .clear, location: 0.87),
                .init(color: .black.opacity(0.10), location: 0.97),
                .init(color: .white.opacity(0.12), location: 1)
            ], startPoint: .leading, endPoint: .trailing)
        }
    }
}

private struct LabPocket: View {
    let ink: [Data]
    let express: Bool
    let compact: Bool
    let seed: UInt64
    var body: some View {
        ZStack {
            LabPaper(kraft: true, seed: seed)
            if !compact { PocketCreases() }
            Canvas { ctx, size in
                let w = size.width, h = size.height
                for side in [false, true] {
                    var fold = Path()
                    fold.move(to: CGPoint(x: side ? w : 0, y: 0))
                    let foldWidth = compact ? w * 0.13 : min(24, w * 0.08)
                    fold.addLine(to: CGPoint(x: side ? w - foldWidth : foldWidth, y: h))
                    fold.addLine(to: CGPoint(x: side ? w : 0, y: h))
                    ctx.fill(fold, with: .linearGradient(Gradient(colors: [.black.opacity(0.09), .white.opacity(0.06)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
                    ctx.stroke(fold, with: .color(.black.opacity(0.20)), lineWidth: 1.2)
                    ctx.translateBy(x: 0, y: 1)
                    ctx.stroke(fold, with: .color(.white.opacity(0.45)), lineWidth: 0.7)
                    ctx.translateBy(x: 0, y: -1)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    if !compact && !ink.isEmpty {
                        RollTape(name: nil, ink: ink, seed: seed).frame(width: 158, height: 53)
                            .rotationEffect(.degrees(-3)).padding(.bottom, 4)
                    } else {
                        Text(L("取件袋")).font(.system(size: compact ? 12 : 19, weight: .bold, design: .serif))
                    }
                    if !compact { Text(verbatim: "HALF CAM   /   PHOTO LAB").font(HalfType.mono(9)).tracking(0.7) }
                }
                Spacer()
                if compact && express {
                    ExpressStamp(compact: true).fixedSize()
                }
                labMark.fixedSize().blendMode(.multiply)
            }
            .lineLimit(1).minimumScaleFactor(0.65).padding(.horizontal, compact ? 19 : 31)
            .padding(.top, compact ? 0 : 12)
        }
        .frame(height: compact ? 28 : 120)
        .compositingGroup().clipShape(EnvelopeLip())
        .background {
            EnvelopeLip().fill(Color(hex: 0x724b27)).offset(y: compact ? -0.6 : -1.5)
        }
        .overlay(EnvelopeLip().stroke(.white.opacity(0.48), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.36), radius: 1, y: -1)
        .shadow(color: .black.opacity(0.21), radius: 4, y: -3)
    }

    private var labMark: some View {
        VStack(spacing: 3) {
            Text(verbatim: "HC • 135").font(HalfType.mono(compact ? 10 : 15, weight: .bold))
            if !compact {
                Rectangle().frame(width: 68, height: 1)
                Text(verbatim: "MARK  II").font(HalfType.mono(9)).tracking(2)
            }
        }
        .padding(.vertical, compact ? 2 : 5).padding(.horizontal, 7)
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(lineWidth: compact ? 1 : 1.8))
        .foregroundStyle(Color(hex: 0xab3624))
        .mask {
            Canvas { ctx, size in
                var rng = SeededRandom(seed ^ 135)
                let bounds = CGRect(origin: .zero, size: size)
                ctx.fill(Path(bounds), with: .linearGradient(Gradient(colors: [.white, .white.opacity(0.76)]),
                                                            startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
                ctx.blendMode = .destinationOut
                var pits = Path()
                for _ in 0..<(compact ? 90 : 430) {
                    pits.addEllipse(in: CGRect(x: size.width * rng.unit(), y: size.height * rng.unit(),
                                               width: 0.3 + rng.unit() * 1.2, height: 0.7))
                }
                ctx.fill(pits, with: .color(.black.opacity(0.65)))
            }
        }
        .rotationEffect(.degrees(-5 - Double(seed % 5)))
        .offset(x: compact ? 0 : CGFloat(seed % 7) - 3, y: compact ? 0 : CGFloat(seed % 9) - 4)
    }
}

struct PickupBag: View {
    let roll: Roll
    var compact = false
    var screen = false
    var lifted = true
    private var seed: UInt64 { roll.pickupSeed }

    var body: some View {
        let stock = roll.stockRecipe
        let count = roll.frames.count
        let number = String(roll.id.uuidString.prefix(8))
        VStack(spacing: 0) {
            VStack(spacing: 7) {
                HStack {
                    Text(verbatim: "HALF CAM").font(.custom("Georgia-Bold", size: 15))
                    Spacer()
                    Text(verbatim: "№ " + number).font(HalfType.mono(12))
                }
                if !compact {
                    Rectangle().frame(height: 1.5)
                    Text(stock.name)
                        .font(.custom("Georgia-Bold", size: 24))
                        .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.74)
                    HStack(spacing: 8) {
                        Text(verbatim: stock.process.label)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(MarkII.paper).background(MarkII.ink)
                        Text(verbatim: "ISO " + String(roll.iso))
                    }.font(HalfType.mono(12, weight: .bold))
                    if let name = roll.albumName {
                        Text(name)
                            .font(HalfType.mono(13))
                            .foregroundStyle(Color(hex: 0x51473b))
                            .lineLimit(2)
                    }
                    divider
                    VStack(spacing: 8) {
                        receiptRow(L("拍摄周期")) {
                            Text(roll.shootingRange(locale: L10n.shared.locale))
                        }
                        if let date = roll.developedAt {
                            receiptRow(L("取件日期")) {
                                Text(date.formatted(.verbatim("\(year: .defaultDigits).\(month: .twoDigits).\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian))))
                            }
                        }
                    }
                    divider
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("\(count) 格")).font(HalfType.mono(17, weight: .bold))
                            if roll.extraShots > 0 {
                                Text(L("含 \(roll.extraShots) 格加拍")).font(HalfType.mono(11))
                            }
                        }
                        if roll.expressSeconds != nil {
                            Spacer(minLength: 0)
                            ExpressStamp().fixedSize().blendMode(.multiply)
                        }
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(L("\(count / 2) 张对页"))
                            if count % 2 == 1 { Text(L("1 张单格")) }
                        }
                    }
                    Rectangle().frame(height: 1)
                    PickupBarcode(number: number)
                }
            }
            .font(HalfType.mono(12)).padding(.horizontal, compact ? 9 : 16)
            .padding(.vertical, compact ? 3 : 15)
            .padding(.bottom, compact ? 10 : 42)
            .foregroundStyle(Color(hex: 0x312e28))
            .background(LabPaper(kraft: false, seed: seed))
            .overlay { ReceiptSurface(compact: compact, seed: seed) }
            .compositingGroup()
            .clipShape(ReceiptEdge(compact: compact, seed: seed))
            .overlay(ReceiptEdge(compact: compact, seed: seed).stroke(.white.opacity(0.8), lineWidth: 0.65))
            .shadow(color: .black.opacity(0.24), radius: compact ? 2 : 6, x: 2, y: 4)
            .shadow(color: .black.opacity(0.34), radius: 3, x: 1, y: 2)
            .rotationEffect(.degrees(compact ? -0.45 : -0.5 - Double(seed % 12) / 10))
            .padding(.horizontal, compact ? 19 : 28)
            .offset(y: lifted ? 0 : 68)
            LabPocket(ink: roll.labelInk, express: roll.expressSeconds != nil, compact: compact, seed: seed)
                .padding(.top, compact ? -10 : -41)
        }
        .padding(.top, compact ? 4 : 9)
        .foregroundStyle(Color(hex: 0x382817))
        .background {
            LabPaper(kraft: true, seed: seed ^ 31)
                .overlay(LinearGradient(colors: [.black.opacity(0.28), .black.opacity(0.04), .black.opacity(0.34)],
                                        startPoint: .top, endPoint: .bottom))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay {
                    RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.23), lineWidth: 0.8)
                }
                .padding(.top, compact ? 10 : 34)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.45), radius: 1.5, x: 1, y: 2)
        .shadow(color: .black.opacity(0.36), radius: compact ? 3 : 9, x: 3, y: 6)
        // Keep the physical receipt at print scale. Controls outside it follow Dynamic Type.
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .combine)
        .environment(\.pickupScreen, compact || screen)
        .environment(\.colorScheme, .light)
    }
    private var divider: some View {
        GeometryReader { geo in
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: geo.size.width, y: 0))
            }.stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }.frame(height: 1).opacity(0.55)
    }

    private func receiptRow(_ title: String, @ViewBuilder value: () -> some View) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).opacity(0.72)
                Spacer()
                value()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).opacity(0.72)
                value()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

}

extension Roll {
    var pickupSeed: UInt64 { id.paperSeed }
}

extension UUID {
    var paperSeed: UInt64 {
        uuidString.utf8.reduce(UInt64(135)) { ($0 &* 257) &+ UInt64($1) }
    }
}

private struct PickupBarcode: View {
    let number: String
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let cache = NSCache<NSString, UIImage>()

    private var bars: UIImage? {
        let key = number as NSString
        if let cached = Self.cache.object(forKey: key) { return cached }
        guard let filter = CIFilter(name: "CICode128BarcodeGenerator"),
              let bytes = number.data(using: .ascii) else { return nil }
        filter.setValue(bytes, forKey: "inputMessage")
        filter.setValue(10, forKey: "inputQuietSpace")
        guard let output = filter.outputImage,
              let cg = Self.context.createCGImage(output, from: output.extent) else { return nil }
        let image = UIImage(cgImage: cg)
        Self.cache.countLimit = 24
        Self.cache.setObject(image, forKey: key)
        return image
    }

    var body: some View {
        VStack(spacing: 2) {
            if let bars {
                Image(uiImage: bars).resizable().interpolation(.none)
                    .frame(width: 184, height: 23).blendMode(.multiply).opacity(0.86)
            }
            Text(verbatim: number).font(HalfType.mono(9)).tracking(2)
        }.accessibilityHidden(true)
    }
}

struct PickupCard: View {
    let roll: Roll
    let photos: [UIImage]
    var lifted = true
    var open = true
    var screen = false
    var animated = false
    var quick = false

    var body: some View {
        VStack(spacing: -28) {
            if !photos.isEmpty {
                HStack(spacing: photos.count == 2 ? -13 : -14) {
                    ForEach(photos.indices, id: \.self) { index in
                        printView(index)
                    }
                }
                .accessibilityHidden(true)
            }
            PickupBag(roll: roll, screen: screen, lifted: lifted)
        }
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func printWidth(_ count: Int) -> CGFloat {
        count == 1 ? 114 : count == 2 ? 104 : 96
    }

    // Two 4pt borders, less the overlap with the bag.
    static func extraHeight(_ count: Int) -> CGFloat {
        count == 0 ? 0 : printWidth(count) * 4 / 3 + 8 - 28
    }

    private func printView(_ index: Int) -> some View {
        let count = photos.count
        let side = Double(index) - Double(count - 1) / 2
        let seed = (roll.pickupSeed >> (index * 8)) & 255
        let angle = side * (count == 2 ? 16 : 10) + Double(seed % 5) - 3
        let width = Self.printWidth(count)
        let height: CGFloat = width * 4 / 3
        let rise = CGFloat(abs(side) * 10) + CGFloat(seed % 5)
        return Image(uiImage: photos[index]).resizable().scaledToFit()
            .frame(width: width, height: height)
            .overlay(LinearGradient(colors: [.white.opacity(0.13), .clear, .clear],
                                    startPoint: .topLeading, endPoint: .bottomTrailing))
            .padding(4).background(Color(hex: 0xfffdf6))
            .background(Color(hex: 0xbfb6a3).offset(x: 0.45, y: 0.85))
            .overlay(Rectangle().strokeBorder(.white.opacity(0.75), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.44), radius: 1, x: 1, y: 1)
            .shadow(color: .black.opacity(0.42), radius: 5, x: 2, y: 4)
            .rotation3DEffect(.degrees(open ? -1.4 : 0), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.35)
            .rotationEffect(.degrees(open ? angle : 0))
            .offset(x: open ? 0 : -side * 26, y: open ? rise : 205)
            .zIndex(count == 3 && index == 1 ? 2 : 0)
            .animation(animated ? .easeOut(duration: open ? (quick ? 0.20 : 0.36) : 0.17)
                .delay(open ? Double(index) * (quick ? 0.025 : 0.065) : 0) : nil, value: open)
    }
}
