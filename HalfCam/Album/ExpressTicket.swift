import SwiftUI
import UIKit

/// The same moving front drives the paper, sound and haptics. Crossing several
/// holes in a single display frame produces one stronger impulse, never a queue.
struct TicketPull {
    static let holes = 20
    static let threshold = 0.94
    private(set) var progress = 0.0
    private var highWater = 0
    private var lastImpulse = -Double.infinity

    static func front(_ progress: Double) -> Double {
        let n = Double(holes) * min(1, max(0, (progress - 0.065) / 0.935))
        let phase = n - floor(n)
        let a = min(1, max(0, (phase - 0.22) / 0.58))
        return (floor(n) + 0.29 * phase + 0.71 * a * a * (3 - 2 * a)) / Double(holes)
    }

    mutating func move(_ distance: Double, now: Double) -> Float? {
        progress = min(1, max(0, distance))
        let hole = min(Self.holes - 1, Int(Self.front(progress) * Double(Self.holes)))
        guard hole > highWater else { return nil }
        let count = hole - highWater
        highWater = hole
        let interval = now - lastImpulse
        guard interval >= 0.033 else { return nil }
        lastImpulse = now
        let speed = min(1, 0.05 * Double(count) / max(interval, 0.033))
        return Float(0.22 + speed * 0.48 + progress * 0.30)
    }
}

private enum LabPrint {
    static let ink = Color(hex: 0x1c2b43)
    static let red = Color(hex: 0x8b281e)
    static let pen = Color(hex: 0x193873)
    static func face(_ text: String) -> String {
        let preferred = L10n.shared.locale.identifier.contains("Hant") ? "HCLabTC-Bold" : "HCLabSC-Bold"
        return HalfType.covers(text, face: preferred) ? preferred : "Georgia-Bold"
    }

    static func serial(_ balance: Int) -> String {
        // Decorative counter only. Both halves bear the same number. The
        // actual order ID is the one printed on the existing pickup bag.
        String(format: "%05d", 10000 + (max(0, balance) % 90000))
    }

    static func number(_ roll: Roll) -> String { String(roll.id.uuidString.prefix(8)) }
}

private struct CounterDesk<Content: View, Actions: View>: View {
    let title: String
    let subtitle: String
    let cancel: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        GeometryReader { geo in
            let short = geo.size.height < 610
            let width = min(460, max(1, geo.size.width - 34), max(230, geo.size.height * 0.54))
            VStack(spacing: short ? 6 : 16) {
                ScrollView {
                    VStack(spacing: short ? 10 : 20) {
                        Text(verbatim: "HALF CAM").font(.custom("Baskerville-Bold", size: 13))
                            .tracking(3).foregroundStyle(Color(hex: 0xdaccb4))
                            .accessibilityHidden(true)
                        Text(title).font(.custom(LabPrint.face(title), size: short ? 21 : 25))
                            .tracking(1).fixedSize(horizontal: false, vertical: true)
                        Text(subtitle).font(.subheadline.weight(.medium)).foregroundStyle(MarkII.lightGold)
                            .fixedSize(horizontal: false, vertical: true)
                        content.frame(width: width)
                    }
                    .padding(.vertical, short ? 6 : 18)
                    .frame(maxWidth: .infinity, minHeight: max(0, geo.size.height - (short ? 120 : 152)))
                }
                .scrollBounceBehavior(.basedOnSize)
                actions.frame(maxWidth: min(width, 350))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            RadialGradient(colors: [Color(hex: 0x443830), Color(hex: 0x211d1a), Color(hex: 0x110f0e)],
                           center: UnitPoint(x: 0.28, y: 0.33), startRadius: 0, endRadius: 560)
                .overlay { Image(uiImage: MarkII.leather).resizable(resizingMode: .tile).opacity(0.12).blendMode(.overlay) }
                .ignoresSafeArea()
        }
        .buttonStyle(.plain).multilineTextAlignment(.center)
        .foregroundStyle(MarkII.paper).accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, cancel)
        .onKeyPress(.escape) { cancel(); return .handled }
    }
}

struct TicketSlip: View {
    let event: FeedbackCenter.Event
    let dismiss: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var issued = false

    var body: some View {
        let balance = model.skipTickets
        CounterDesk(title: String(event.text.prefix { $0 != "\n" }),
                    subtitle: L("可用加急券 \(balance) 张"), cancel: dismiss) {
            VStack(spacing: 24) {
                ZStack {
                    ForEach((0..<3).reversed(), id: \.self) { i in
                        PaperTicket(serial: LabPrint.serial(balance - i))
                            .rotationEffect(.degrees(issued || reduced ? Double(i - 1) * 1.4 : 0))
                            .offset(x: CGFloat(i - 1) * 4, y: issued || reduced ? CGFloat(1 - i) * 38 : 108)
                            .opacity(issued || reduced ? 1 : 0)
                            .animation(reduced ? nil : .spring(duration: 0.52, bounce: 0.14)
                                .delay(Double(2 - i) * 0.105), value: issued)
                    }
                }
                .padding(.vertical, 58).accessibilityHidden(true)
                Text(L("每张可跳过一卷的等待。购券后手动使用，显影仍需片刻。"))
                    .font(.subheadline).foregroundStyle(MarkII.silver).fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            Button { Haptics.shared.latch(); dismiss() } label: { MarkAction(L("收好")) }
                .accessibilityIdentifier("tickets.received").padding(.bottom, 18)
        }
        .onAppear { issued = true }
    }
}

// The notches and perforation follow the 256 / 352 split of the paper ticket.
struct ExpressTicketIcon: View {
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 22

    var body: some View {
        let w = min(29, width)
        Path { path in
            path.move(to: CGPoint(x: 2, y: 0))
            path.addLine(to: CGPoint(x: 14.5, y: 0))
            path.addQuadCurve(to: CGPoint(x: 17.5, y: 0), control: CGPoint(x: 16, y: 3))
            path.addLine(to: CGPoint(x: 20, y: 0))
            path.addQuadCurve(to: CGPoint(x: 22, y: 2), control: CGPoint(x: 22, y: 0))
            path.addLine(to: CGPoint(x: 22, y: 11))
            path.addQuadCurve(to: CGPoint(x: 20, y: 13), control: CGPoint(x: 22, y: 13))
            path.addLine(to: CGPoint(x: 17.5, y: 13))
            path.addQuadCurve(to: CGPoint(x: 14.5, y: 13), control: CGPoint(x: 16, y: 10))
            path.addLine(to: CGPoint(x: 2, y: 13))
            path.addQuadCurve(to: CGPoint(x: 0, y: 11), control: CGPoint(x: 0, y: 13))
            path.addLine(to: CGPoint(x: 0, y: 2))
            path.addQuadCurve(to: CGPoint(x: 2, y: 0), control: .zero)
            path.closeSubpath()
            for y: CGFloat in [3.25, 6.0, 8.75] {
                path.move(to: CGPoint(x: 16, y: y))
                path.addLine(to: CGPoint(x: 16, y: y + 1))
            }
        }
        .stroke(style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
        .frame(width: 22, height: 13)
        .scaleEffect(w / 22)
        .frame(width: w + 2, height: w * 13 / 22 + 2)
        .accessibilityHidden(true)
    }
}

struct ExpressTicketActionLabel: View {
    let title: String
    var detail: String?
    var busy = false

    var body: some View {
        HStack(spacing: 9) {
            ExpressTicketIcon()
            Text(title).font(.subheadline.bold()).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let detail {
                Text(detail).font(.footnote.monospacedDigit()).multilineTextAlignment(.trailing)
            }
            if busy { ProgressView().controlSize(.small).tint(MarkII.ink) }
            else { Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true) }
        }
        .foregroundStyle(MarkII.ink)
        .padding(.horizontal, 13).padding(.vertical, 8)
        .frame(minHeight: 48)
        .background(MarkII.paper, in: RoundedRectangle(cornerRadius: 7))
    }
}

// Artwork is printed once in a 352 × 142 point coordinate space. The moving
// stub and stationary receipt share a single die cut and fibre pattern.
private struct TicketStock {
    let print: UIImage
    let seed: UInt64

    init(serial: String, roll: Roll?) {
        seed = roll?.pickupSeed ?? UInt64(serial) ?? 1
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        print = UIGraphicsImageRenderer(size: CGSize(width: 352, height: 142), format: format).image { renderer in
            let ctx = renderer.cgContext
            let navy = UIColor(LabPrint.ink), red = UIColor(LabPrint.red)
            func rule(_ x: CGFloat, _ y: CGFloat, _ end: CGFloat, _ weight: CGFloat = 0.55, _ color: UIColor? = nil) {
                ctx.setStrokeColor((color ?? navy).cgColor)
                ctx.setLineWidth(weight)
                ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: end, y: y)); ctx.strokePath()
            }
            func label(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ width: CGFloat,
                       _ spacing: CGFloat = 0, _ face: String? = nil, _ color: UIColor? = nil) {
                let font = UIFont(name: face ?? LabPrint.face(string), size: size) ?? .boldSystemFont(ofSize: size)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .kern: spacing, .foregroundColor: color ?? navy]
                let dimensions = string.size(withAttributes: attrs)
                let scale = min(1, width / max(1, dimensions.width))
                ctx.saveGState()
                ctx.translateBy(x: x, y: y)
                ctx.scaleBy(x: scale, y: scale)
                string.draw(at: CGPoint(x: -dimensions.width / 2, y: -dimensions.height / 2), withAttributes: attrs)
                ctx.restoreGState()
            }
            func stock(_ x: CGFloat, _ width: CGFloat, _ a: Int, _ b: Int) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: x, y: 0, width: width, height: 142))
                let colors = [UIColor(Color(hex: a)).cgColor, UIColor(Color(hex: b)).cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                    ctx.drawLinearGradient(gradient, start: CGPoint(x: x, y: 0),
                                           end: CGPoint(x: x + width, y: 142), options: [])
                }
                ctx.restoreGState()
            }
            stock(0, 256, 0xfff3dd, 0xe6cfb2)
            stock(256, 96, 0xedbdaa, 0xdf9e90)
            ctx.setStrokeColor(red.withAlphaComponent(0.18).cgColor)
            ctx.setLineWidth(0.27)
            for index in 0..<52 {
                ctx.move(to: CGPoint(x: 256, y: Double(index) * 2.8))
                for i in 0...48 {
                    let y = Double(index) * 2.8 + 1.38 * sin(Double(index) * 0.16 + Double(i) * 0.62)
                    ctx.addLine(to: CGPoint(x: 256 + CGFloat(i * 2), y: y))
                }
                ctx.strokePath()
            }
            var rng = SeededRandom(887)
            for color in [UIColor.brown.withAlphaComponent(0.1), UIColor.white.withAlphaComponent(0.21)] {
                ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(0.33)
                for _ in 0..<6800 {
                    let x = rng.unit() * 352, y = rng.unit() * 142
                    ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x + rng.unit() * 1.4, y: y - 0.4))
                }
                ctx.strokePath()
            }
            rule(0, 0.35, 352, 0.7, .white.withAlphaComponent(0.65))
            label("HALF CAM", 57, 16, 13.2, 88, 1, "Baskerville-Bold")
            label("No.", 183, 16, 10.8, 21, 0, "Baskerville-Bold", red)
            label(serial, 220, 16, 16, 46, 1.3, "DINCondensed-Bold", red)
            rule(13, 28, 243, 1.2); rule(13, 30.5, 243)
            label(L("胶卷冲洗加急券"), 128, 56, 22.5, 221, 2.1)
            label("EXPRESS FILM SERVICE", 128, 79, 8.2, 210, 1.8, "Baskerville-Bold")
            rule(14, 94, 242)
            label(L("送洗单号"), 34, 108, 9.5, 42)
            rule(57, 115, 109)
            label(L("日期"), 124, 108, 10, 24)
            rule(138, 115, 184)
            label(L("顾客联"), 218, 130, 9, 60, 0.6)
            label(L("店存联"), 304, 22, 12, 79, 2, nil, red)
            rule(273, 38, 335, 0.6, red)
            label(L("壹卷"), 304, 66, 23, 76, 1.6, nil, red)
            label("ONE ROLL", 304, 88, 7.5, 75, 1.2, "Baskerville-Bold", red)
            rule(273, 102, 335, 0.6, red)
            label("№ " + serial, 304, 121, 13.5, 72, 1.35, "DINCondensed-Bold", red)
            ctx.setFillColor(UIColor.clear.cgColor)
            ctx.setBlendMode(.clear)
            for i in 0...20 {
                let r: CGFloat = i == 0 || i == 20 ? 4.2 : 1.05
                ctx.fillEllipse(in: CGRect(x: 256 - r, y: CGFloat(i) * 7.1 - r, width: 2*r, height: 2*r))
            }
        }
    }
}

private struct TicketMesh: View, Animatable {
    let stock: TicketStock
    var progress: Double
    var drop: Double
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(progress, drop) }
        set { progress = newValue.first; drop = newValue.second }
    }

    var body: some View {
        Canvas { context, _ in
            guard let image = stock.print.cgImage else { return }
            context.withCGContext { g in
                g.translateBy(x: 10, y: 12)
                let front = 142 * TicketPull.front(progress)
                if front == 0 {
                    draw(g, image)
                    return
                }
                g.saveGState()
                g.clip(to: CGRect(x: 0, y: 0, width: 256, height: 142))
                draw(g, image)
                g.restoreGState()
                fibres(g, front: front, loose: false)
                guard drop < 1 else { return }
                g.saveGState()
                g.translateBy(x: 256 + 17 * drop, y: 110 * drop + 390 * drop * drop)
                g.rotate(by: drop * 0.28)
                bend(g, image, front)
                fibres(g, front: front, loose: true)
                g.restoreGState()
            }
        }
        .frame(width: 372, height: 166)
        .shadow(color: .black.opacity(0.42), radius: 3.8, x: 1, y: 4)
        .allowsHitTesting(false)
    }

    private func draw(_ g: CGContext, _ image: CGImage) {
        g.saveGState()
        g.translateBy(x: 0, y: 142)
        g.scaleBy(x: 1, y: -1)
        g.draw(image, in: CGRect(x: 0, y: 0, width: 352, height: 142))
        g.restoreGState()
    }

    private struct Vertex {
        let point: CGPoint
        let light: Double
    }

    // Wrap only the free portion around an oblique cylinder. At the advancing
    // perforation the sheet is still tangent to the unbroken lower section.
    private func project(_ u: Double, _ v: Double, _ front: Double) -> Vertex {
        let free = front / 142
        let lift = min(1, progress / 0.18)
        let tilt = 0.25 * lift * (1 - 0.72 * free)
        let roll = (0.41 + 0.36 * sin(.pi * free) + 0.35 * free) * lift * (1 - drop * 0.49)
        let d = max(0, front - v + tilt * u)
        let k = min(1, d / 42)
        let a = roll * k, radius = 42 / max(0.0001, roll), tail = max(0, d - 42)
        let curve = d - radius * sin(a) - tail * cos(a)
        var z = radius * (1 - cos(a)) + tail * sin(a)
        var x = u - curve * tilt * 0.52 + d * 0.218 * lift
        var y = v + curve
        let lip = min(front * 0.65, 11 + 11 * sin(.pi * free) + 7 * free)
        let fold = max(0, lip + 0.22 * u - v - 14 - 45 * drop) * lift
        let b = min(2.75, fold / 14)
        x -= 0.24 * (fold - 14 * sin(b))
        y += fold * cos(a) - 14 * (sin(a + b) - sin(a))
        z += 14 * (cos(a) - cos(a + b)) - fold * sin(a)
        x = x * (1 + z / 1900) - 6 * free * free * k
        y += u * 0.09 * k * lift + z * 0.094
        let light = 0.16 * sin(a * 3.15) - 0.18 * sin(k * .pi) - 0.19 * min(1, b)
        return Vertex(point: CGPoint(x: x, y: y), light: light)
    }

    private func bend(_ g: CGContext, _ image: CGImage, _ front: Double) {
        // Map small facets of the printed image onto the folded surface,
        // painting the underside last when the leading lip turns over.
        func facet(_ a: Vertex, _ b: Vertex, _ c: Vertex, _ u: CGFloat, _ v: CGFloat, _ sign: CGFloat) {
            let x = (b.point.x - a.point.x) / (sign * 12), y = (b.point.y - a.point.y) / (sign * 12)
            let r = (c.point.x - a.point.x) / (sign * 5), s = (c.point.y - a.point.y) / (sign * 5)
            let determinant = x*s - y*r
            guard abs(determinant) > 0.0001 else { return }
            g.saveGState()
            g.move(to: a.point); g.addLine(to: b.point); g.addLine(to: c.point); g.closePath()
            g.clip()
            if determinant < 0 {
                g.setFillColor(UIColor(red: 0.93, green: 0.83, blue: 0.7, alpha: 1).cgColor)
                g.fill(g.boundingBoxOfClipPath)
            } else {
                g.concatenate(CGAffineTransform(a: x, b: y, c: r, d: s,
                    tx: a.point.x - (256 + u)*x - v*r, ty: a.point.y - (256 + u)*y - v*s))
                draw(g, image)
            }
            let shade = (a.light + b.light + c.light) / 3
            g.setBlendMode(.sourceAtop)
            g.setFillColor(CGColor(gray: shade > 0 ? 1 : 0, alpha: abs(shade)))
            g.fill(g.boundingBoxOfClipPath)
            g.restoreGState()
        }
        g.saveGState()
        g.setShouldAntialias(false)
        let edge = min(142, ceil((front + 25) / 5) * 5 + 2)
        if edge < 142 {
            g.saveGState()
            g.clip(to: CGRect(x: 0, y: edge, width: 96, height: 142 - edge))
            g.translateBy(x: -256, y: 0)
            draw(g, image)
            g.restoreGState()
        }
        var lower = (0...8).map { project(Double($0 * 12), edge, front) }
        for v in stride(from: edge - 5, through: -3, by: -5) {
            let upper = (0...8).map { project(Double($0 * 12), v, front) }
            for i in 0..<8 {
                facet(upper[i], upper[i+1], lower[i], CGFloat(i * 12), v, 1)
                facet(lower[i+1], lower[i], upper[i+1], CGFloat((i+1) * 12), v+5, -1)
            }
            lower = upper
        }
        g.restoreGState()
    }

    private func fibres(_ g: CGContext, front: Double, loose: Bool) {
        var rng = SeededRandom(stock.seed)
        g.setLineCap(.round)
        for i in 0..<20 {
            let density = rng.unit(), bias = rng.unit() - 0.5
            for j in 0..<25 {
                let y = Double(i)*7.1 + 1.06 + Double(j)*0.205
                guard y < front else { return }
                let drift = bias * sin(Double(j) / 24 * .pi)
                let pulp = 0.38 + rng.unit() * 0.75 + drift
                let hair = rng.unit() < density * 0.43
                let length = pulp + (hair ? pow(rng.unit(), 3) * 2.5 : 0)
                let dy = (rng.unit() - 0.5) * length
                let other = project(0, y, front).point
                let base = loose ? other : CGPoint(x: 256, y: y)
                let sign: CGFloat = loose ? -1 : 1
                let spans = rng.unit() < 0.08 && hypot(other.x, other.y-y) < 2 + 8 * density
                g.setStrokeColor(CGColor(red: 1, green: 0.95, blue: 0.84, alpha: hair ? 0.95 : 0.78))
                g.setLineWidth(hair ? 0.23 : 0.35)
                g.move(to: CGPoint(x: base.x - sign * 0.5, y: base.y))
                g.addQuadCurve(to: CGPoint(x: base.x + sign * length, y: base.y + dy),
                               control: CGPoint(x: base.x + sign * length * 0.52, y: base.y - 0.21))
                if !loose && drop == 0 && spans {
                    g.addLine(to: CGPoint(x: 256 + other.x, y: other.y))
                }
                g.strokePath()
            }
        }
    }
}

private struct PaperTicket: View {
    let serial: String
    var roll: Roll?
    var progress = 0.0
    var drop = 0.0
    var stamped = false
    @State private var stock: TicketStock?
    @State private var written = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.width / 352
            ZStack(alignment: .topLeading) {
                if let stock {
                    TicketMesh(stock: stock, progress: progress, drop: drop).offset(x: -10, y: -12)
                }
                if let roll {
                    HStack(spacing: 25) {
                        Text(verbatim: LabPrint.number(roll)).frame(width: 53)
                        Text(roll.rewindAt ?? roll.loadedAt, format: .dateTime.month(.twoDigits).day(.twoDigits))
                            .frame(width: 47)
                    }
                    .font(.custom("BradleyHandITCTT-Bold", fixedSize: 14))
                    .foregroundStyle(LabPrint.pen).lineLimit(1).minimumScaleFactor(0.62)
                    .mask(alignment: .leading) { Rectangle().scaleEffect(x: written || reduced ? 1 : 0, anchor: .leading) }
                    .offset(x: 56, y: 99)
                    ExpressStamp().scaleEffect(stamped ? 0.77 : 1.18).opacity(stamped ? 1 : 0)
                        .blendMode(.multiply).offset(x: 177, y: 82)
                }
            }
            .frame(width: 352, height: 142, alignment: .topLeading)
            .offset(x: 38 * drop - 6 * progress * (1 - drop), y: 6 * drop)
            .rotationEffect(.degrees(-1.7 * drop))
            .scaleEffect(scale, anchor: .topLeading)
        }
        .aspectRatio(352.0/142, contentMode: .fit)
        .onAppear {
            if stock == nil { stock = TicketStock(serial: serial, roll: roll) }
            withAnimation(reduced ? nil : .easeInOut(duration: 0.54).delay(0.16)) { written = true }
        }
    }
}

private struct OrderBag: View {
    let roll: Roll

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Rectangle().fill(.black.opacity(0.21)).frame(height: 1).padding(.top, 14)
                HStack {
                    Text(verbatim: "HALF CAM").font(.custom("Baskerville-Bold", fixedSize: 13))
                    Spacer()
                    Text(L("冲洗袋")).font(.custom(LabPrint.face(L("冲洗袋")), fixedSize: 15)).tracking(1)
                    Spacer()
                    Text(verbatim: "№ " + LabPrint.number(roll)).foregroundStyle(LabPrint.pen)
                        .font(.custom("BradleyHandITCTT-Bold", fixedSize: 13))
                }.frame(height: 39)
                VStack(spacing: 0) {
                    row(L("胶卷"), roll.stockRecipe.name)
                    rule
                    row(L("规格"), L("半格胶片") + "    " + L("\(roll.shotCount) 格") + "    " + roll.stockRecipe.process.label)
                    ForEach(0..<5, id: \.self) { _ in rule; Color.clear.frame(height: 27) }
                }
                .overlay(Rectangle().strokeBorder(LabPrint.ink, lineWidth: 0.65))
                .overlay(alignment: .leading) { LabPrint.ink.frame(width: 0.65).offset(x: 61) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .foregroundStyle(LabPrint.ink)
            .frame(width: 346, height: 265)
            .background(LabPaper(kraft: true, seed: roll.pickupSeed))
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .shadow(color: .black.opacity(0.58), radius: 6, y: 5)
            .scaleEffect(geo.size.width / 346, anchor: .topLeading)
        }
        .aspectRatio(346.0/265, contentMode: .fit)
        .rotationEffect(.degrees(0.7))
    }

    private var rule: some View { LabPrint.ink.frame(height: 0.65) }
    private func row(_ name: String, _ value: String) -> some View {
        HStack(spacing: 13) {
            Text(name).font(.custom(LabPrint.face(name), fixedSize: 11)).frame(width: 61)
            Text(value).font(HalfType.tape(value, size: 13)).foregroundStyle(LabPrint.pen)
            Spacer(minLength: 8)
        }
        .lineLimit(1).minimumScaleFactor(0.58).frame(height: 27)
    }
}

struct ExpressOrder: View {
    let roll: Roll
    let balance: Int
    let confirm: () -> AppModel.ExpressResult
    let collect: () -> Void
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var pull = TicketPull()
    @State private var automatic = false
    @State private var submitted = false
    @State private var notice: String?
    @State private var expired = false
    @State private var drop = 0.0
    @State private var stamped = false
    @State private var entered = false
    @GestureState private var dragging = false

    private var spent: Bool { roll.expressSeconds != nil }
    private var available: Bool { !spent && notice == nil && !submitted && balance > 0 && phase == .active }

    var body: some View {
        CounterDesk(title: spent ? L("本卷已加急") : (notice == nil ? L("确认加急") : L("胶卷冲洗加急券")),
                    subtitle: roll.albumTitle + "  /  " + L("\(roll.shotCount) 格"), cancel: close) {
            VStack(spacing: 20) {
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .bottom) {
                        OrderBag(roll: roll).frame(width: w * 0.97)
                        PaperTicket(serial: LabPrint.serial(balance + (spent ? 1 : 0)), roll: roll,
                                    progress: spent ? 1 : (reduced ? 0 : pull.progress),
                                    drop: drop, stamped: stamped)
                            .frame(width: w)
                            .offset(y: entered || reduced ? 0 : 42)
                            .opacity(entered || reduced ? 1 : 0)
                            .padding(.bottom, w * 0.03)
                    }
                    .frame(width: w, height: geo.size.height)
                    .accessibilityHidden(true)
                    .overlay(alignment: .bottomTrailing) {
                        if available && !automatic {
                            Color.clear.frame(width: w * 0.32, height: w * 0.47)
                                .contentShape(Rectangle())
                                .highPriorityGesture(tearGesture(distance: min(120, w * 0.34)))
                                .accessibilityHidden(true)
                        }
                    }
                }
                .aspectRatio(346.0/265, contentMode: .fit)
                .padding(.vertical, 18)
                if let notice {
                    Text(notice).font(.headline).foregroundStyle(MarkII.lightGold)
                        .frame(minHeight: 54).accessibilityIdentifier("lab.ticketNotice")
                } else if let seconds = roll.expressSeconds {
                    VStack(spacing: 9) {
                        Text(L("已节省") + " " + savedDuration(seconds)).font(.title3.bold())
                        Text(L("加急成功 · 余 \(balance) 张")).font(.subheadline).foregroundStyle(MarkII.lightGold)
                    }
                    .opacity(stamped ? 1 : 0)
                } else {
                    VStack(spacing: 9) {
                        Text(L("向下撕开店存联")).font(.headline)
                        TimelineView(.periodic(from: .now, by: 1)) { time in
                            let left = max(0, (roll.developReadyAt ?? time.date).timeIntervalSince(time.date))
                            HStack(spacing: 14) {
                                Text(L("可节省时间") + " " + waitClock(left))
                                Text(verbatim: "\(balance) → \(max(0, balance - 1))")
                                    .accessibilityLabel(L("加急券") + " \(balance) → \(max(0, balance - 1))")
                            }.font(.subheadline.monospacedDigit()).foregroundStyle(MarkII.lightGold)
                        }
                    }
                    .opacity(submitted ? 0 : 1)
                }
            }
        } actions: {
            if notice != nil && !expired {
                Button(action: close) { MarkAction(L("好")) }
                    .accessibilityIdentifier("confirm.cancel")
            } else if spent || expired {
                VStack(spacing: 4) {
                    Button { Haptics.shared.latch(); collect() } label: { MarkAction(L("取件显影")) }
                        .accessibilityIdentifier("lab.collect")
                    Button(action: close) { Text(L("稍后取件")).frame(minHeight: 44) }
                        .accessibilityIdentifier("lab.later")
                }.disabled(spent && !stamped)
            } else {
                VStack(spacing: 4) {
                    Button {
                        guard available, !automatic, !dragging else { return }
                        if reduced { submit() } else { automatic = true }
                    } label: { MarkAction(L("确认加急")) }
                        .accessibilityHint(L("使用 1 张加急券，即可提前取件。显影仍需片刻。"))
                        .disabled(!available || automatic || dragging).accessibilityIdentifier("confirm.accept")
                    Button(action: close) { Text(L("取消")).frame(minHeight: 44) }
                        .keyboardShortcut(.cancelAction).accessibilityIdentifier("confirm.cancel")
                }
            }
        }
        .blocksFeedback()
        .onAppear {
            Soundboard.shared.prepareTicket()
            withAnimation(reduced ? nil : HalfMotion.paper) { entered = true }
        }
        .onChange(of: dragging) { _, active in
            if !active && !submitted && !automatic { resetPull() }
        }
        .onChange(of: phase) { _, value in
            if value != .active { automatic = false; resetPull() }
        }
        .onChange(of: balance) { _, value in
            if value < 1 && !spent { automatic = false; resetPull() }
        }
        .task(id: roll.developReadyAt) {
            guard !spent, let deadline = roll.developReadyAt else { return }
            while deadline > Date() {
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
            }
            guard !Task.isCancelled, !submitted, notice == nil else { return }
            showNotice(L("已到取件时间，未扣券"), expired: true)
        }
        .task(id: automatic) {
            guard automatic else { return }
            let start = CACurrentMediaTime()
            while !Task.isCancelled && automatic && available {
                let fraction = min(1, (CACurrentMediaTime() - start) / 0.88)
                move(fraction * (0.54 + 0.46 * fraction * (3 - 2 * fraction)))
                if fraction >= 1 { submit(); return }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
        .task(id: spent) {
            guard let seconds = roll.expressSeconds else { return }
            // Only the committed model state may detach the stub or strike the seal.
            Haptics.shared.tearThrough()
            Soundboard.shared.play("ticketSnap")
            withAnimation(reduced ? nil : .easeIn(duration: 0.37)) { drop = 1 }
            do { try await Task.sleep(for: .milliseconds(reduced ? 230 : 475)) } catch { return }
            withAnimation(reduced ? nil : .spring(duration: 0.17, bounce: 0.28)) { stamped = true }
            guard phase == .active else { return }
            Haptics.shared.stampTicket()
            Soundboard.shared.play("stamp", strength: 1.6)
            UIAccessibility.post(notification: .announcement,
                argument: L("加急成功 · 余 \(balance) 张") + " · " + L("已节省") + " " + savedDuration(seconds))
        }
    }

    private func tearGesture(distance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($dragging) { _, value, _ in value = true }
            .onChanged { value in
                guard available, !automatic else { return }
                move(value.translation.height / distance)
            }
            .onEnded { value in
                guard available, !automatic else { return }
                if value.translation.height / distance >= TicketPull.threshold { submit() }
                else { resetPull() }
            }
    }

    private func move(_ position: Double) {
        if let intensity = pull.move(position, now: CACurrentMediaTime()) {
            Haptics.shared.paperFibre(intensity)
            Soundboard.shared.play("perforation", rate: 0.91 + 0.23 * intensity, strength: 0.62 + intensity * 0.5)
        }
    }

    private func resetPull() {
        withAnimation(reduced ? nil : .easeOut(duration: 0.23)) { pull = TicketPull() }
    }

    private func submit() {
        guard available else { return }
        submitted = true
        automatic = false
        switch confirm() {
        case .applied: break
        case .expired: showNotice(L("已到取件时间，未扣券"), expired: true)
        case .unavailable: showNotice(L("暂时无法加急，未扣券"))
        case .saveFailed: showNotice(L("保存失败，未扣券"))
        }
    }

    private func showNotice(_ message: String, expired: Bool = false) {
        submitted = false
        automatic = false
        self.expired = expired
        notice = message
        resetPull()
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func close() {
        guard !submitted || stamped else { return }
        automatic = false
        cancel()
    }
}
