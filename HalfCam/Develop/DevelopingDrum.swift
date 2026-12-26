import SwiftUI

/// Top view of the developing tank. All positions are relative to its diameter.
struct DevelopingDrum: View {
    let film: FilmRecipe
    let count: Int
    let time: Double
    let stage: Int
    let reduced: Bool

    private var t: Double {
        reduced ? [0.76, 2.65, 3.72, 4.71, 5.20, 5.20][min(5, stage)] : time
    }
    private var bath: Color {
        let colors: [Int]
        switch film.process {
        case .c41: colors = [0xbd6218, 0x902c17, 0x849b98]
        case .e6: colors = [0xae782c, 0x37616b, 0xae4825]
        case .cine: colors = [0xb89039, 0x366575, 0x829797]
        case .bw: colors = [0x967433, 0x67332b, 0x8a9491]
        }
        return Color(hex: colors[t < 3.06 ? 0 : (t < 4.15 ? 1 : 2)])
    }
    private var liquid: Double {
        curve([(1.58, 0), (2.38, 0.86), (2.82, 0.83), (3.08, 0.29), (3.53, 0.88),
               (3.9, 0.82), (4.17, 0.35), (4.58, 0.93), (4.80, 0.87), (5.2, 0)])
    }
    private var angle: Double {
        curve([(0.57, -140), (1.26, 0), (2.95, 85), (4.03, 25), (5.12, 120)])
    }

    private func curve(_ points: [(Double, Double)]) -> Double {
        guard let first = points.first, t > first.0 else { return points.first?.1 ?? 0 }
        for (a, b) in zip(points, points.dropFirst()) where t <= b.0 {
            let f = (t - a.0) / (b.0 - a.0)
            return a.1 + (b.1 - a.1) * f * f * (3 - 2 * f)
        }
        return points.last?.1 ?? 0
    }

    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            let lock = curve([(1.05, 0), (1.31, 1)])
            let lid = curve([(1.30, -32), (1.56, 2), (1.65, 0)])
            ZStack {
                Rim(d: d).shadow(color: .black.opacity(0.93), radius: d * 0.06, y: d * 0.045)
                well(d * 0.723)
                if lock > 0 {
                    Circle().strokeBorder(MarkII.chrome, lineWidth: d * 0.019)
                        .frame(width: d * 0.774)
                        .rotationEffect(.degrees(lid))
                        .scaleEffect(1 + (1 - lock) * 0.25).opacity(lock)
                    hub(d * 0.213)
                        .rotationEffect(.degrees(lid * 2.8))
                        .scaleEffect(1 + (1 - lock) * 0.6).opacity(lock)
                }
                if t < 1.24 {
                    infeed(d)
                }
                Text(verbatim: film.process.label)
                    .font(.system(size: d * 0.035, weight: .bold, design: .monospaced))
                    .foregroundStyle(MarkII.ink)
                    .frame(width: d * 0.178, height: d * 0.084)
                    .background(MarkII.brass, in: RoundedRectangle(cornerRadius: 2))
                    .shadow(color: .black, radius: 2, y: 2)
                    .offset(x: d * 0.425, y: d * 0.176)
            }.frame(width: d, height: d)
        }
    }

    private func infeed(_ d: CGFloat) -> some View {
        let feed = curve([(0.47, 0), (1.03, 1)])
        let y = curve([(0, -0.45), (0.53, -0.055), (0.96, -0.05), (1.24, 0.22)])
        return ZStack {
            Rectangle().fill(Color(hex: 0x6a371a))
                .frame(width: d * 0.095, height: d * 0.20 * feed)
                .overlay {
                    HStack {
                        ForEach(0..<2, id: \.self) { i in
                            if i == 1 { Spacer() }
                            VStack(spacing: d * 0.01) {
                                ForEach(0..<7, id: \.self) { _ in
                                    Rectangle().fill(MarkII.paper.opacity(0.7))
                                        .frame(width: d * 0.01, height: d * 0.009)
                                }
                            }
                        }
                    }.padding(.horizontal, d * 0.006)
                }.clipped().offset(y: d * 0.20)
            Cassette(film: film, height: d * 0.38)
                .shadow(color: .black, radius: d * 0.03, y: d * 0.018)
        }
        .offset(y: d * y)
        .opacity(curve([(0, 0), (0.53, 1), (0.96, 1), (1.24, 0)]))
    }

    private func well(_ d: CGFloat) -> some View {
        let alpha = curve([(1.05, 0), (1.36, 0.86)])
        return ZStack {
            Circle().fill(RadialGradient(colors: [Color(hex: 0x352016), .black],
                                         center: .center, startRadius: 0, endRadius: max(1, d / 2)))
            Spool()
                .rotationEffect(.degrees(angle))
                .opacity(curve([(0.3, 0.08), (0.57, 0.16), (1.26, 1)]))
            if liquid > 0 {
                Solution(level: liquid, tint: bath, time: t)
            }
            ForEach(0..<6, id: \.self) { i in
                Capsule().fill(LinearGradient(colors: [Color(white: 0.28), Color(white: 0.05), .black],
                                               startPoint: .leading, endPoint: .trailing))
                    .frame(width: d * 0.034, height: d * 0.52)
                    .offset(y: d * 0.25).rotationEffect(.degrees(Double(i * 60) + angle))
                    .shadow(color: .black, radius: 1, y: 1).opacity(alpha)
            }
            Circle().fill(LinearGradient(stops: [
                .init(color: .white.opacity(0.16), location: 0.07),
                .init(color: .white.opacity(0.06), location: 0.43),
                .init(color: .clear, location: 0.44),
                .init(color: .black.opacity(0.28), location: 0.92)
            ], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().strokeBorder(.black.opacity(0.5), lineWidth: d * 0.025)
        }
        .frame(width: d, height: d).clipShape(Circle())
    }

    private func hub(_ d: CGFloat) -> some View {
        ZStack {
            Circle().fill(MarkII.chrome)
            Circle().fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.035)],
                                          startPoint: .top, endPoint: .bottom)).padding(d / 16)
            Capsule().fill(MarkII.steel).frame(width: d * 0.41, height: d * 0.057)
        }
        .frame(width: d, height: d)
        .shadow(color: .black.opacity(0.85), radius: 4, y: 4)
    }
}


private struct Rim: View {
    let d: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(white: 0.35), Color(white: 0.06), .black],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().strokeBorder(MarkII.chrome, lineWidth: d * 0.012)
            Circle().strokeBorder(.black.opacity(0.8), lineWidth: d * 0.014).padding(d * 0.012)
            Canvas { context, size in
                let radius = size.width / 2
                context.translateBy(x: radius, y: radius)
                for tick in 0..<120 {
                    let long = tick.isMultiple(of: 5)
                    let length = d * (long ? 0.043 : 0.018)
                    let width = d * (long ? 0.006 : 0.003)
                    let rect = CGRect(x: -width / 2, y: -d * 0.459, width: width, height: length)
                    if tick < 55 || tick > 65 {
                        let color: Color = tick == 0 ? MarkII.gold : .white.opacity(long ? 0.66 : 0.38)
                        context.fill(Path(rect), with: .color(color))
                    }
                    context.rotate(by: .degrees(3))
                }
            }
            Circle().strokeBorder(.black, lineWidth: d * 0.049).padding(d * 0.099)
            Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1).padding(d * 0.097)
            Text(verbatim: "HALF CAM")
                .font(.system(size: d * 0.029, weight: .bold, design: .monospaced))
                .tracking(d * 0.005).foregroundStyle(MarkII.paper.opacity(0.8))
                .offset(y: d * 0.435)
        }
        .frame(width: d, height: d)
    }
}

private struct Spool: View {
    private static let spiral: Path = {
        var path = Path()
        for i in 0...600 {
            let a = Double(i) * .pi / 40
            let r = 18 + Double(i) * 0.119
            let point = CGPoint(x: 100 + r * cos(a), y: 100 + r * sin(a))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }()

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 200, y: size.height / 200)
            context.stroke(Self.spiral, with: .color(Color(hex: 0x261407)), lineWidth: 8)
            context.stroke(Self.spiral, with: .color(Color(hex: 0xbd8145)), lineWidth: 5)
            context.stroke(Self.spiral, with: .color(Color(hex: 0xffe1a6)),
                           style: StrokeStyle(lineWidth: 1.3, dash: [2, 3]))
        }
    }
}

private struct Solution: View {
    let level: Double
    let tint: Color
    let time: Double

    var body: some View {
        Canvas { context, size in
            let d = size.width
            let y = d * (1 - level)
            var liquid = Path()
            liquid.move(to: CGPoint(x: 0, y: y))
            for i in 0..<8 {
                let dy = sin(time * 9 + Double(i) * .pi) * 0.045
                liquid.addQuadCurve(to: CGPoint(x: (CGFloat(i) + 1) * d / 8, y: y),
                                    control: CGPoint(x: (CGFloat(i) + 0.5) * d / 8, y: y + dy * d))
            }
            liquid.addLine(to: CGPoint(x: d, y: d))
            liquid.addLine(to: CGPoint(x: 0, y: d))
            liquid.closeSubpath()
            context.clip(to: liquid)
            context.fill(liquid, with: .linearGradient(
                Gradient(colors: [tint.opacity(0.80), tint.opacity(0.51)]),
                startPoint: .init(x: 0, y: y), endPoint: .init(x: 0, y: d)))
            context.stroke(liquid, with: .color(.white.opacity(0.4)), lineWidth: 2)
            for i in 0..<18 {
                let period = 0.97 + Double(i * 149 % 840) / 1000
                let lift = ((time + Double(i * 317 % 1400) / 1000) / period).truncatingRemainder(dividingBy: 1)
                let x = d * Double(6 + i * 37 % 87) / 100
                let side = d * Double(2 + i % 5) / 205
                let circle = CGRect(x: x, y: d * (1 - lift), width: side, height: side)
                context.stroke(Path(ellipseIn: circle), with: .color(.white.opacity(0.45)), lineWidth: 0.7)
            }
        }
    }
}
