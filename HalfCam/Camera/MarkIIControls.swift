import SwiftUI

enum LabSignal: Equatable {
    case empty, pending, washing(Double), ready

    static func resolve(_ rolls: [Roll], now: Date) -> Self {
        var pending = false
        var earliest: (Date, Roll)?
        for roll in rolls {
            switch roll.state {
            case .canDevelop: pending = true
            case .developing: return .ready
            case .waiting:
                guard let at = roll.developReadyAt, at > now else { return .ready }
                if at < (earliest?.0 ?? .distantFuture) { earliest = (at, roll) }
            default: continue
            }
        }
        if let (at, roll) = earliest {
            let duration = AppConst.waitDuration(capacity: roll.capacity, seed: roll.rollSeed, tutorial: roll.isTutorial)
            return .washing(min(1, max(0, 1 - at.timeIntervalSince(now) / duration)))
        }
        return pending ? .pending : .empty
    }

    var description: String {
        switch self {
        case .empty: L("没有待冲洗的胶卷")
        case .pending: L("待送洗")
        case .washing: L("冲洗中")
        case .ready: L("可取件")
        }
    }
}

/// The little label inside the cassette is the only status light. Both symbols
/// use a 24-point grid, the same end caps, stroke weight and optical centre.
struct ReadoutSymbol: View {
    enum Kind { case lab(LabSignal), album(empty: Bool) }
    let kind: Kind

    private var empty: Bool {
        switch kind {
        case .lab(let state): state == .empty
        case .album(let empty): empty
        }
    }

    var body: some View {
        Canvas { context, _ in
            let ink = GraphicsContext.Shading.color(empty ? Color(hex: 0x97948b) : MarkII.silver)
            let stroke = StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
            func line(_ coordinates: [(CGFloat, CGFloat)]) -> Path {
                var path = Path()
                path.addLines(coordinates.map { CGPoint(x: $0.0, y: $0.1) })
                return path
            }
            switch kind {
            case .album:
                var edge = Path()
                edge.move(to: CGPoint(x: 6, y: 3))
                edge.addLine(to: CGPoint(x: 19, y: 3))
                edge.addQuadCurve(to: CGPoint(x: 21, y: 5), control: CGPoint(x: 21, y: 3))
                edge.addLine(to: CGPoint(x: 21, y: 18))
                edge.addRoundedRect(in: CGRect(x: 2.5, y: 6.5, width: 15, height: 14),
                                    cornerSize: CGSize(width: 1.5, height: 1.5))
                context.stroke(edge, with: ink, style: stroke)
                context.fill(line([(3,17), (7,13), (10,16), (14,11), (17,15), (17,20), (3,20)]), with: ink)
                context.fill(Path(ellipseIn: CGRect(x: 6, y: 9, width: 3, height: 3)), with: ink)
            case .lab(let signal):
                for path in [line([(6,5), (6,2.5), (10,2.5), (10,5)]),
                             line([(2,5), (14,5)]), line([(2,20), (14,20)]),
                             line([(3,5), (3,20)]), line([(13,5), (13,20)]),
                             line([(13,7), (22,7), (22,18), (13,18)])] {
                    context.stroke(path, with: ink, style: stroke)
                }
                for x in [15.0,18.5] {
                    for y in [9.0,14.4] {
                        context.fill(Path(CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: ink)
                    }
                }
                let label = CGRect(x: 3.85, y: 9, width: 8.3, height: 7)
                switch signal {
                case .empty: break
                case .pending: context.stroke(line([(5.8,12.5), (10.2,12.5)]), with: ink, style: stroke)
                case .washing(let progress):
                    context.fill(Path(label), with: .color(Color(hex: 0x645544)))
                    let h = label.height * progress
                    context.fill(Path(CGRect(x: label.minX, y: label.maxY - h, width: label.width, height: h)),
                                 with: .color(MarkII.gold))
                case .ready: context.fill(Path(label), with: .color(MarkII.gold))
                }
            }
        }
        .frame(width: 24, height: 24)
        .shadow(color: .black, radius: 1, y: 1)
        .frame(width: 40, height: 40)
        .background(ReadoutBezel())
        .frame(width: 46, height: 44)
        .contentShape(Rectangle())
    }
}

struct ReadoutBezel: View {
    var led = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        shape.fill(LinearGradient(colors: led ? [Color(hex: 0x391f1c), Color(hex: 0x210c0a), Color(hex: 0x190706)] :
                                                [Color(hex: 0x242423), Color(hex: 0x151514)],
                                  startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(.black.opacity(0.6), lineWidth: 3).blur(radius: 1.5).clipShape(shape))
            .overlay(shape.strokeBorder(Color(hex: 0x62615c), lineWidth: 1))
            .background(shape.stroke(.black.opacity(0.95), lineWidth: 3))
            .shadow(color: .black, radius: 1, y: 1)
            .shadow(color: .white.opacity(0.18), radius: 1, y: 2)
    }
}

private struct HalfFrameLens: View {
    let on: Bool
    let compact: Bool
    var body: some View {
        let lens = Rectangle()
        ZStack {
            lens.fill(
                LinearGradient(
                    colors: on
                        ? [Color(hex: 0x9c4f13), Color(hex: 0xffad3c), Color(hex: 0xe48020)]
                        : [Color(hex: 0x171412), Color(hex: 0x332c24), Color(hex: 0x453a2b)],
                    startPoint: .top, endPoint: .bottom))
            if on {
                lens.fill(
                    RadialGradient(
                        colors: [Color(hex: 0xffdf91), Color(hex: 0xffc560).opacity(0.85), .clear],
                        center: UnitPoint(x: 0.51, y: 0.52), startRadius: 0.85, endRadius: compact ? 4.65 : 5.4))
            }
            lens.strokeBorder(
                LinearGradient(
                    colors: [.black.opacity(0.6), .clear, .white.opacity(0.16)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.63)
            lens.inset(by: 0.54).strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(on ? 0.42 : 0.24), .clear, .black.opacity(0.29)], startPoint: .top,
                    endPoint: .bottom), lineWidth: 0.36)
            lens.fill(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.24), location: 0),
                        .init(color: .white.opacity(0.05), location: 0.29),
                        .init(color: .clear, location: 0.36),
                    ],
                    startPoint: .topLeading, endPoint: UnitPoint(x: 0.39, y: 1))
            ).padding(0.8)
        }
        .compositingGroup()
        .shadow(color: on ? Color(hex: 0xff8f16).opacity(0.55) : .clear, radius: compact ? 0.94 : 1.24)
    }
}

struct CounterCover: View {
    @Environment(\.metalLight) private var light
    var body: some View {
        let edge = RoundedRectangle(cornerRadius: 3)
        let tilt = light?.tilt ?? .zero
        let reflectionX = 0.28 + tilt.x * 0.14
        ZStack {
            edge.strokeBorder(
                LinearGradient(
                    colors: [.black.opacity(0.86), .black.opacity(0.11), .clear], startPoint: .top, endPoint: .bottom),
                lineWidth: 3.2
            ).blur(radius: 1.25)
            edge.fill(
                LinearGradient(
                    stops: [
                        .init(color: Color(hex: 0xe5efff).opacity(0.12), location: 0),
                        .init(color: .white.opacity(0.041), location: 0.31),
                        .init(color: .white.opacity(0.02), location: 0.37),
                        .init(color: .clear, location: 0.395), .init(color: .clear, location: 0.91),
                        .init(color: .white.opacity(0.028), location: 1),
                    ],
                    startPoint: UnitPoint(x: tilt.x * 0.1, y: tilt.y * 0.14), endPoint: UnitPoint(x: reflectionX, y: 1))
            )
            edge.strokeBorder(
                LinearGradient(
                    colors: [.black.opacity(0.92), .black.opacity(0.4), Color(hex: 0xffc4a5).opacity(0.25)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 0.72)
            edge.inset(by: 0.8).strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.17), .clear, .clear], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 0.38)
        }
        .clipShape(edge).padding(1.1)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct HalfWindows: View {
    var active: Int?
    var compact: Bool

    var body: some View {
        HStack(spacing: compact ? 2 : 3) {
            ForEach(0..<2) { index in
                HalfFrameLens(on: active == index, compact: compact)
                    .frame(width: compact ? 6 : 8, height: compact ? 10 : 11)
            }
        }
        .padding(2)
        .background(Color(hex: 0x090908), in: RoundedRectangle(cornerRadius: 2))
        .background {
            if !compact {
                RoundedRectangle(cornerRadius: 2).inset(by: -0.55)
                    .stroke(
                        LinearGradient(
                            colors: [.black, .black.opacity(0.5), .white.opacity(0.21)], startPoint: .topLeading,
                            endPoint: .bottomTrailing), lineWidth: 0.8
                    )
                    .shadow(color: .black, radius: 0.7, y: 0.55)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 2).strokeBorder(
                LinearGradient(
                    colors: [.black, .black.opacity(0.22), .white.opacity(compact ? 0.09 : 0.21)], startPoint: .top,
                    endPoint: .bottom), lineWidth: 0.64)
        }
        .shadow(color: .white.opacity(compact ? 0.06 : 0.14), radius: 0.5, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct Crank: View {
    let finish: FinishWear
    let active: Bool
    @Binding var progress: CGFloat
    var complete: () -> Void
    var filmLink: FilmLink?
    var frames = 0
    var capacity = 1
    var armed = false
    var automaticTurn: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var handleAngle: Double {
        if active { return -42 }
        guard !reduceMotion, let filmLink else { return 0 }
        let degrees = FilmDialMotion.supplyDegrees(frames: frames, capacity: capacity, travel: filmLink.travel)
        // Keep the unfolding animation within half a turn of the open position.
        return (degrees + 42).remainder(dividingBy: 360) - 42
    }

    var body: some View {
        ZStack {
            Circle().fill(MarkII.chrome).frame(width: 44)
            Circle().fill(RadialGradient(colors: [Color(white: 0.43), Color(white: 0.13), Color(white: 0.06)],
                                         center: .topLeading, startRadius: 0, endRadius: 49))
                .frame(width: 40)
                .overlay(Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1.4))
                .overlay { ContactWear(part: .crank, finish: finish).equatable() }
            ZStack {
                Capsule().fill(MarkII.steel).frame(width: 8, height: active ? 30 : 24)
                    .overlay { ContactWear(part: .handle, finish: finish).equatable() }
                    .metalHighlight(Capsule(), lineWidth: 1, opacity: finish.level * 0.54)
                    .offset(y: active ? -12 : 0)
                Circle().fill(MarkII.chrome).frame(width: active ? 13 : 10)
                    .overlay(Circle().strokeBorder(.white.opacity(0.35)))
                    .offset(y: active ? 0 : 10)
                Circle().fill(MarkII.chrome).frame(width: 8)
                    .offset(y: active ? -24 : 0).opacity(active ? 1 : 0)
            }
            .frame(width: 54, height: 54)
            .rotationEffect(.degrees(handleAngle))
            .animation(reduceMotion ? nil : .spring(duration: active ? 0.37 : 0.26, bounce: active ? 0.23 : 0.12), value: active)
            // Follow the finger directly. Folding must never animate a reverse revolution.
            .rotationEffect(.degrees(active ? Double(progress) * 360 : automaticTurn))
            .shadow(color: .black, radius: 1.4, y: 2)
            if active {
                Circle().stroke(MarkII.lightGold.opacity(0.23), lineWidth: 3).frame(width: 54)
                Circle().trim(from: 0, to: progress)
                    .stroke(MarkII.lightGold, style: .init(lineWidth: 2.6, lineCap: .round))
                    .rotationEffect(.degrees(-90)).frame(width: 54)
            }
        }
        .frame(width: 60, height: 60)
        .shadow(color: .black, radius: 2, y: 2)
        .contentShape(Circle())
        .overlay {
            if active {
                WinderView(enabled: true, rewindProgress: $progress, onAdvanced: { _, _, _ in complete() })
                    .id(armed)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct ModeLever: View {
    let finish: FinishWear
    var manual: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(["A", "M"], id: \.self) { letter in
                let selected = (letter == "M") == manual
                Text(letter).font(HalfType.mono(12, weight: .bold))
                    .foregroundStyle(selected ? MarkII.ink : MarkII.muted)
                    .frame(width: 32, height: 32)
            }
        }
        .frame(width: 76, height: CameraLayout.leverFaceHeight)
        .background {
            Circle().fill(LinearGradient(colors: [Color(hex: 0xedede9), Color(hex: 0x878783)],
                                          startPoint: .top, endPoint: .bottom))
                .frame(width: 26, height: 26).shadow(color: .black, radius: 2, y: 2)
                .overlay { ContactWear(part: .lever, finish: finish).equatable() }
                // Inherit the row change animation so the knob stays centered in the track.
                .offset(x: manual ? 17 : -17)
        }
        .background {
            Capsule().fill(Color(hex: 0x141413))
                .shadow(color: .black, radius: 1, y: 1)
                .overlay(Capsule().strokeBorder(Color(hex: 0x66665f)))
                .overlay { ContactWear(part: .track, finish: finish).equatable() }
        }
        .frame(width: 86, height: 44).contentShape(Rectangle())
    }
}

struct MXReferenceTip: View {
    let manual: Bool
    let raw: Bool

    private func referenceTip(inset: CGFloat) -> some View {
        Text(L("轻点 MX 2/2，查看首曝参考"))
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, inset).padding(.vertical, 5)
            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
    }

    var body: some View {
        // Leave room for the MX button and any indicators on the opposite corner.
        let reserve: CGFloat = (manual ? 28 : 0) + (raw ? 60 : 0)
        ViewThatFits(in: .horizontal) {
            referenceTip(inset: 9).fixedSize().padding(.leading, 95).padding(.trailing, reserve + 8).padding(.top, 9)
            referenceTip(inset: 6).padding(.horizontal, 6).padding(.top, 40)
        }
    }
}

private struct MXDiscoveryLamp: View {
    let visible: Bool
    @State private var pulsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle().fill(Color(hex: 0xffba48))
            .frame(width: 5, height: 5)
            .shadow(color: .orange, radius: 3).shadow(color: .orange, radius: 5)
            .opacity(visible ? (dim ? 0.45 : 1) : 0)
            .offset(x: 10).allowsHitTesting(false).accessibilityHidden(true)
            .task(id: visible && !reduceMotion) {
                dim = false
                guard visible, !reduceMotion, !pulsed else { return }
                pulsed = true
                for _ in 0..<2 {
                    withAnimation(.easeInOut(duration: 0.65)) { dim = true }
                    try? await Task.sleep(for: .milliseconds(650))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.65)) { dim = false }
                    try? await Task.sleep(for: .milliseconds(650))
                    guard !Task.isCancelled else { return }
                }
            }
    }
}

struct MXKey: View {
    let finish: FinishWear
    let active: Bool
    let faceOffset: CGFloat?
    var showLamp = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.on.square")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? MarkII.lightGold : MarkII.paper)
            Text(verbatim: "MX").font(HalfType.mono(12, weight: .bold))
                .foregroundStyle(active ? MarkII.lightGold : MarkII.silver)
        }
        .frame(width: 66, height: CameraLayout.keyFaceHeight)
        .background {
            RoundedRectangle(cornerRadius: 3).fill(HalfChrome.steelFill)
                .overlay(RoundedRectangle(cornerRadius: 3).fill(.black.opacity(active ? 0.24 : 0)))
        }
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(active ? 0.1 : 0.2)))
        .overlay { ContactWear(part: .key, finish: finish).equatable() }
        .shadow(color: .black, radius: active ? 0.5 : 1.5, y: active ? -1 : 2)
        .overlay(alignment: .trailing) {
            MXDiscoveryLamp(visible: showLamp)
        }
        .offset(y: (faceOffset ?? 0) + (active ? 1 : 0))
        .animation(Haptics.reduceMotion ? nil : .spring(response: 0.13, dampingFraction: 0.83), value: active)
        .frame(width: 86, height: 44).contentShape(Rectangle())
    }
}

struct BackLatch: View {
    let finish: FinishWear
    let empty: Bool
    let dim: Bool
    let tier: MembershipTier

    var body: some View {
        HStack(spacing: 6) {
            Capsule().fill(tier == .free ? HalfChrome.latchFill : MarkII.brass)
                .frame(width: 19, height: 8)
                .overlay { ContactWear(part: .latch, finish: finish).equatable() }
                .shadow(color: .black, radius: 1, y: 1)
                .rotationEffect(.degrees(empty ? -28 : 0))
                .animation(Haptics.reduceMotion ? nil : .spring(response: 0.23, dampingFraction: 0.69), value: empty)
            Text(empty ? L("装卷") : L("卸卷")).font(.system(size: 11, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(MarkII.paper)
        }
        .opacity(dim ? 0.70 : 1)
        .padding(.horizontal, 6).frame(minWidth: 66, minHeight: CameraLayout.keyFaceHeight).fixedSize(horizontal: true, vertical: false)
        .background(HalfChrome.steelFill, in: RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.2)))
        .shadow(color: .black, radius: 1.5, y: 2)
        .frame(width: 86, height: 44)
        .contentShape(Rectangle())
    }
}


private struct ManualPlate: View {
    // A fixed tile keeps the fine finish stationary while a dial is dragged.
    private static let satin: UIImage = {
        let side = 240
        var rng = SeededRandom(71)
        let pixels = (0..<(side * side)).map { _ in UInt8(rng.unit() * 125) }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: [], provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else { return MarkII.brush }
        return UIImage(cgImage: image, scale: 3, orientation: .up)
    }()

    var body: some View {
        let edge = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            edge.fill(LinearGradient(colors: [Color(hex: 0x30302e), Color(hex: 0x1c1c1b), Color(hex: 0x151514)],
                                     startPoint: .top, endPoint: .bottom))
            Image(uiImage: MarkII.brush).resizable(resizingMode: .tile)
                .blendMode(.softLight).opacity(0.32).clipShape(edge)
            Image(uiImage: Self.satin).resizable(resizingMode: .tile).opacity(0.065).clipShape(edge)
            edge.fill(LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .white.opacity(0.052), location: 0.17),
                .init(color: .clear, location: 0.42), .init(color: .black.opacity(0.2), location: 0.83),
                .init(color: .clear, location: 1)
            ], startPoint: .topLeading, endPoint: UnitPoint(x: 1, y: 0.32)))
            edge.strokeBorder(LinearGradient(colors: [0.66, 0.28, 0.08, 0.25].map { Color(white: $0) },
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.57)
            edge.inset(by: 0.64).strokeBorder(LinearGradient(colors: [.white.opacity(0.12), .clear, .black.opacity(0.85)],
                                                             startPoint: .top, endPoint: .bottom), lineWidth: 0.82)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.92), radius: 1.2, y: 1.3)
        .background {
            edge.inset(by: -2).stroke(LinearGradient(colors: [.black.opacity(0.76), .black.opacity(0.4),
                                                             Color(hex: 0x796f60).opacity(0.33)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
                .blur(radius: 0.5)
            edge.inset(by: -1).fill(Color(white: 0.016)).shadow(color: .black, radius: 1.1, y: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ManualStrip: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Dial?
    let height: CGFloat
    var hint: (String) -> Void

    private enum Dial: CaseIterable {
        case iso, speed, aperture, focus, ev

        var pointsPerStep: CGFloat {
            switch self {
            case .iso: 18
            case .speed: 15
            case .aperture: 13
            case .focus: 1.6
            case .ev: 22.0 / 3
            }
        }

        var name: String {
            switch self {
            case .iso: "ISO"
            case .speed: L("快门")
            case .aperture: L("光圈")
            case .focus: L("对焦")
            case .ev: "EV"
            }
        }
    }

    var body: some View {
        Group {
            if let editing { editor(editing) }
            else {
                HStack(spacing: 0) {
                    ForEach(Dial.allCases.filter { $0 != .aperture || model.camera.hasVariableAperture }, id: \.self) { dial in
                        let fixed = dial == .aperture && model.camera.apertureStops.isEmpty
                        MarkDial(title: dial.name, value: value(dial), index: index(dial),
                                 fixed: fixed, pointsPerStep: dial.pointsPerStep,
                                 height: height, accessibilityStep: dial == .focus ? 5 : 1, engraved: true,
                                 tap: {
                            if fixed { Haptics.shared.empty(); hint(L("当前镜头不可调光圈")) }
                            else if dial == .ev { reset(dial) }
                            else { Haptics.shared.chrome(); editing = dial }
                        }, adjust: { select(dial, index: $0) })
                        if dial != .ev {
                            Rectangle().fill(.black.opacity(0.78)).frame(width: 0.5, height: 24)
                                .shadow(color: .white.opacity(0.24), radius: 0, x: 0.48, y: 0.25)
                                .frame(width: 1).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .frame(height: height)
        .background { ManualPlate() }
        .onChange(of: model.camera.apertureStops) { _, stops in
            if editing == .aperture && stops.isEmpty { editing = nil }
        }
    }

    private var isos: [Int] {
        var values = ISOStop.allCases.map(\.rawValue)
        if let iso = model.currentRoll?.iso, iso > 0, !values.contains(iso) { values.append(iso) }
        return values.sorted()
    }

    private func labels(_ dial: Dial) -> [String] {
        switch dial {
        case .iso: isos.map(String.init)
        case .speed: ShutterSpeed.allCases.map { $0 == .s1 ? "1s" : "1/" + $0.title }
        case .aperture: model.camera.apertureStops.map { "ƒ/" + $0.formatted(.number.precision(.fractionLength(0...2))) }
        case .focus, .ev: []
        }
    }

    private func index(_ dial: Dial) -> Int {
        switch dial {
        case .iso: isos.firstIndex(of: model.isoValue) ?? 0
        case .speed: ShutterSpeed.allCases.firstIndex(of: model.shutter) ?? 0
        case .aperture: model.camera.apertureStops.firstIndex(of: model.aperture ?? model.camera.currentAperture ?? 0) ?? 0
        case .focus: Int((model.focusLens * 100).rounded())
        case .ev: Int((model.ev * 3).rounded())
        }
    }

    private func automatic(_ dial: Dial) -> Bool {
        switch dial {
        case .iso: model.isoAuto
        case .speed: model.shutterAuto
        case .aperture: model.aperture == nil
        case .focus: model.focusAuto
        case .ev: false
        }
    }

    private func value(_ dial: Dial) -> String {
        if dial == .aperture && model.camera.apertureStops.isEmpty { return "—" }
        if automatic(dial) { return L("自动") }
        if dial == .ev { return String(format: "%+.1f", model.ev) }
        if dial == .focus { return model.focusDistanceLabel }
        let stops = labels(dial)
        return stops.indices.contains(index(dial)) ? stops[index(dial)] : "—"
    }

    private func select(_ dial: Dial, index next: Int) {
        let i: Int
        switch dial {
        case .ev: i = min(6, max(-6, next))
        case .focus: i = min(100, max(0, next))
        default:
            let count = labels(dial).count
            guard count > 0 else { return }
            i = min(count - 1, max(0, next))
        }
        guard automatic(dial) || index(dial) != i else { return }
        let feel: Haptics.DialFeel
        switch dial {
        case .iso: model.setISO(isos[i]); feel = .iso
        case .speed: model.setShutter(ShutterSpeed.allCases[i]); feel = .shutter
        case .aperture: model.setAperture(model.camera.apertureStops[i]); feel = .aperture
        case .focus: focus(Float(i) / 100); return
        case .ev: model.setEV(Float(i) / 3); feel = .standard
        }
        Soundboard.shared.play("dial")
        Haptics.shared.dialStep(feel, zero: dial == .ev && i == 0)
    }

    private func focus(_ value: Float) {
        let crossed = HapticSteps.focusBand(value) != HapticSteps.focusBand(model.focusLens)
        if model.focusAuto || crossed { Haptics.shared.dialStep(.focus) }
        model.setFocusLens(value)
    }

    private func reset(_ dial: Dial) {
        switch dial {
        case .iso: model.setISOAuto()
        case .speed: model.setShutterAuto()
        case .aperture: model.setAperture(nil)
        case .focus: model.setFocusAuto()
        case .ev: model.setEV(0)
        }
        Soundboard.shared.play("lever")
        Haptics.shared.detent(zero: true)
        editing = nil
    }

    private func editor(_ dial: Dial) -> some View {
        HStack(spacing: 0) {
            Text(dial.name).font(HalfType.mono(11, weight: .semibold))
                .foregroundStyle(MarkII.silver).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: dial == .aperture ? 46 : 54)
            Button { reset(dial) } label: {
                Text("A").font(HalfType.mono(14, weight: .bold))
                    .foregroundStyle(automatic(dial) ? MarkII.ink : MarkII.paper)
                    .frame(width: 29, height: 29)
                    .background(automatic(dial) ? MarkII.paper : .black.opacity(0.55), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(L("恢复自动"))
            if dial == .focus {
                Slider(value: Binding(get: { model.focusLens }, set: focus), in: 0...1)
                    .tint(MarkII.gold).accessibilityLabel(L("对焦距离"))
                Text(value(dial)).font(HalfType.mono(11)).foregroundStyle(MarkII.paper)
                    .frame(width: 62).lineLimit(1).minimumScaleFactor(0.75)
            } else {
                let stops = labels(dial)
                let maxPitch: CGFloat = dial == .iso ? 46 : 54
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(stops.indices, id: \.self) { i in
                                let selected = !automatic(dial) && index(dial) == i
                                Button {
                                    if selected { Haptics.shared.chrome() } else { select(dial, index: i) }
                                    editing = nil
                                } label: {
                                    ManualStop(label: stops[i], selected: selected)
                                        .containerRelativeFrame(.horizontal) { width, _ in
                                            min(maxPitch, max(44, width / 5))
                                        }
                                        .frame(height: 44).contentShape(Rectangle())
                                }.accessibilityAddTraits(selected ? .isSelected : []).id(i)
                            }
                        }.scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, 6, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned)
                    .mask {
                        HStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 18)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 18)
                        }
                    }
                    .onAppear { proxy.scrollTo(index(dial), anchor: .center) }
                }
            }
            Button { Haptics.shared.chrome(); editing = nil } label: {
                Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(MarkII.lightGold).frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(L("收起刻度"))
        }
        .buttonStyle(ManualKeyStyle())
        .padding(.leading, 5)
    }
}

private struct ManualStop: View {
    let label: String
    let selected: Bool

    var body: some View {
        Text(label).font(HalfType.mono(12, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.72)
            .foregroundStyle(selected ? MarkII.lightGold : MarkII.paper.opacity(0.88))
            .shadow(color: .black, radius: 0.5, y: -0.5)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 38)
            .visualEffect { content, geometry in
                // Fade a clipped number as a unit so 1600 doesn't read as 160.
                let x = geometry.frame(in: .scrollView(axis: .horizontal)).midX
                let width = geometry.bounds(of: .scrollView(axis: .horizontal))?.width ?? .infinity
                let clearance = min(x, width - x)
                return content.opacity(min(1, max(0.32, clearance / 23)))
            }
            .overlay(alignment: .top) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(-1...1, id: \.self) { tick in
                        let main = tick == 0
                        Rectangle()
                            .fill(main && selected ? MarkII.lightGold : MarkII.silver.opacity(main ? 0.65 : 0.34))
                            .frame(width: main && selected ? 1.6 : 0.8, height: main ? (selected ? 7 : 4) : 2)
                            .frame(maxWidth: .infinity)
                    }
                }
                .shadow(color: .black, radius: 0.4, y: -0.5)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .bottom) {
                if selected {
                    Image(systemName: "arrowtriangle.up.fill").font(.system(size: 6))
                        .foregroundStyle(MarkII.lightGold).accessibilityHidden(true)
                }
            }
    }
}

private struct ManualPress: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pressed: Bool

    func body(content: Content) -> some View {
        content
            .brightness(pressed ? -0.065 : 0)
            .offset(y: pressed && !reduceMotion ? 0.85 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: pressed ? 0.045 : 0.09), value: pressed)
    }
}

private struct ManualKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ManualPress(pressed: configuration.isPressed))
    }
}

struct MarkDial: View {
    let title: String
    let value: String
    let index: Int
    let fixed: Bool
    let pointsPerStep: CGFloat
    let height: CGFloat
    let accessibilityStep: Int
    var engraved = false
    let tap: () -> Void
    let adjust: (Int) -> Void
    @State private var origin: Int?
    @GestureState private var tracking = false

    var body: some View {
        VStack(spacing: height > 46 ? 4 : 3) {
            Text(title).font(.system(size: 11))
                .foregroundStyle(tracking ? MarkII.lightGold : (engraved ? Color(hex: 0xb0aea7) : MarkII.silver))
            Text(value).font(HalfType.mono(15, weight: .semibold))
                .foregroundStyle(origin == nil ? MarkII.paper : MarkII.lightGold)
        }
        .shadow(color: engraved ? .black.opacity(0.93) : .clear, radius: 0.35, y: -0.42)
        .modifier(ManualPress(pressed: engraved && !fixed && tracking && origin == nil))
        .lineLimit(1).minimumScaleFactor(0.72)
        .frame(maxWidth: .infinity, minHeight: height)
        .opacity(fixed ? 0.55 : 1)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($tracking) { _, state, _ in state = true }
            .onChanged { input in
                let y = input.translation.height
                guard !fixed, abs(y) >= 6 || origin != nil else { return }
                if origin == nil {
                    guard abs(y) >= abs(input.translation.width) else { return }
                    origin = index
                }
                adjust((origin ?? index) - Int((y / pointsPerStep).rounded()))
            }.onEnded { input in
                if origin == nil && abs(input.translation.height) < 6 && abs(input.translation.width) < 10 { tap() }
                origin = nil
            })
        .onChange(of: tracking) { _, on in if !on { origin = nil } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap() }
        .accessibilityAdjustableAction { direction in
            guard !fixed else { return }
            adjust(index + (direction == .increment ? 1 : -1) * accessibilityStep)
        }
    }
}


/// Position from the available safe area. The A and M readouts reserve the
/// same space, so changing exposure never changes the framing of a shot.
struct CameraLayout {
    static let leverGap: CGFloat = 6
    static let leverFaceHeight: CGFloat = 34
    static let keyFaceHeight: CGFloat = 28

    static func stripHeight(_ height: CGFloat) -> CGFloat {
        min(50, max(44, 44 + (height - 91) * 0.4))
    }

    var compactPhone: Bool { !layout.outer && !layout.split }
    var keyInset: CGFloat {
        (meter.width - grip.width) / 2 - (grip.width / 2 - 44) * (gripScale - 1)
    }

    // On a portrait phone in auto mode the A/M lever is centered on the exposure row above the grip.
    // Bisect the visible edges without moving any of the 44 pt touch targets.
    var mxFaceOffset: CGFloat? {
        guard compactPhone else { return nil }
        let leverBottom = (Self.leverFaceHeight - Self.stripHeight(meter.height)) / 2
        let latchTop = grip.height - 22 - Self.keyFaceHeight / 2
        return (leverBottom + latchTop) / 2 - 22
    }

    // Only the compact phone layout has to share a row with the meter.
    static let keyColumnHeight: CGFloat = 3 * 44 + 2 * leverGap
    var fixedLever: Bool { layout.outer || grip.height >= Self.keyColumnHeight }

    var gripScale: CGFloat {
        layout.split && grip.width >= 346 && grip.height >= Self.keyColumnHeight * 1.10 ? 1.10 : 1
    }

    // Align the 60 pt knobs with the centers of the scaled 88 pt grip controls.
    var topBarWidth: CGFloat {
        if layout.outer { return min(344, deck.width - 28) } // Vertical grip rail.
        let span = (grip.width - 88) * gripScale
        return max(270, span + 60) // Two knobs, 146 pt plate and two 2 pt gaps.
    }
    static let stopWidth: CGFloat = 47
    static let lensInset: CGFloat = 6
    static let macroTarget: CGFloat = 44

    static func macroLift(width: CGFloat, stops: Int) -> CGFloat {
        // Reserve the same margin opposite the flower to keep zoom centered.
        let side = (width - CGFloat(stops) * stopWidth) / 2 - lensInset
        let clearance = macroTarget + 4
        return side >= clearance ? 0 : clearance
    }

    let topPlate: CGRect
    var deck: CGRect
    var finder: CGRect
    var meter: CGRect
    var grip: CGRect
    var signature: CGRect?
    let layout: MarkLayout

    init(_ geo: GeometryProxy) {
        let size = geo.size
        let w = max(1, size.width), h = max(1, size.height)
        layout = MarkLayout(geo)
        let short = h <= 690 && !layout.split
        let bar = MarkLayout.header
        // The lever stack is taller than the wheels. Keep their bottom edge 10 pt up.
        // Keep the 3:4 finder and its 9 pt rim clear of the controls in short windows.
        let compactFoot = min(10 - Self.leverGap / 2, max(1, h - bar - 91 - 94 - 160 * 4 / 3 - 18))
        let foot: CGFloat = layout.outer ? 0 : (layout.split ? 10 : compactFoot)
        let side: CGFloat = layout.outer ? 96 : 0
        let controls = w - side - 32
        let center = (w - side) / 2
        deck = CGRect(x: 0, y: 0, width: w - side, height: bar)
        let gripH: CGFloat = 88 + Self.leverGap
        let gripY = h - foot - (side == 0 ? gripH : 0)
        grip = side > 0 ? CGRect(x: w - side, y: 0, width: side, height: h)
                        : CGRect(x: center - controls / 2, y: gripY, width: controls, height: gripH)
        meter = CGRect(x: center - controls / 2, y: gripY - 91, width: controls, height: 91)
        var area = CGRect(x: 0, y: deck.maxY, width: w - side, height: max(1, meter.minY - deck.maxY))
        var inset: CGFloat = short ? min(16.5, max(9, (area.height - 160 * 4 / 3) / 2)) : 18
        var limit = w - side - 42
        if layout.wide {
            let mid = layout.compactSpread ? layout.midX : w * 0.54
            let width = w - mid
            let top = min(112, max(68, h * (layout.compactSpread ? 0.19 : 0.16)))
            let bottom = layout.compactSpread ? max(foot, min(40, (h - 430) * 0.22)) : foot
            let panel = min(width - 48, 438)
            deck = CGRect(x: mid, y: 0, width: width, height: top)
            let right = mid + (width - panel) / 2
            let gap = h - top - bottom
            let meterH = max(92, min(156, gap * 0.32))
            let height = max(94, min(182, gap * 0.39))
            let y = h - bottom - height
            grip = CGRect(x: right, y: y, width: panel, height: height)
            meter = CGRect(x: right, y: y - meterH, width: panel, height: meterH)
            if meter.minY - top >= 76 {
                signature = CGRect(x: mid, y: top, width: width, height: meter.minY - top)
            }
            area = CGRect(x: 0, y: 0, width: mid, height: h)
            inset = layout.compactSpread ? 22 : 16
            limit = mid - 52
        } else if layout.tall {
            // Ease out of the centered desk layout. Reserve both 44 pt rows,
            // their gap and the full grip before allocating space to the finder.
            let blend = min(1, max(0, (w - 720) / 80))
            let minimum = foot + 66 + 90 + gripH
            let target = h - max(minimum, min(415, h * 0.346))
            let mid = min(h - minimum, layout.midY + (target - layout.midY) * blend)
            let height = h - mid - foot
            let top = max(66, min(104, height * 0.245))
            let panel = min(w - 72, 410 + 78 * blend)
            deck = CGRect(x: 0, y: mid, width: w, height: top)
            let y = mid + top + max(90, (height - top) * 0.47)
            meter = CGRect(x: (w - panel) / 2, y: mid + top, width: panel, height: y - mid - top)
            grip = CGRect(x: meter.minX, y: y, width: panel, height: h - foot - y)
            area = CGRect(x: 0, y: 0, width: w, height: mid)
            inset = 20
            limit = min(w - 62, 360 + 300 * blend)
        }
        let top = layout.tall ? deck.minY : -geo.safeAreaInsets.top
        // The split camera centers its controls in a variable-height deck.
        // Extend the metal through the deck, including any top safe area.
        let plateHeight = layout.split ? deck.maxY - top : MarkLayout.capHeight
        topPlate = CGRect(x: deck.minX, y: top, width: deck.width, height: plateHeight)
        let width = max(1, min(limit, (area.height - 2 * inset) * 0.75))
        finder = CGRect(x: area.midX - width / 2, y: area.midY - width * 2 / 3,
                        width: width, height: width * 4 / 3)

        // Reuse spare leather below the finder without moving its edges or the shutter.
        if !layout.split {
            let extra = min(16, max(0, meter.minY - finder.maxY - 18))
            let readoutWidth = min(w - side - 24, max(controls, min(368, width - 24)))
            meter = CGRect(x: center - readoutWidth / 2, y: meter.minY - extra,
                           width: readoutWidth, height: meter.height + extra)
        }
    }
}

extension View {
    func placed(in rect: CGRect) -> some View {
        frame(width: max(0, rect.width), height: max(0, rect.height))
            .position(x: rect.midX, y: rect.midY)
    }
}

// Translators can move the emphasis with the action in each language.
func lessonText(_ caption: String) -> Text {
    var result = AttributedString()
    for (index, part) in caption.components(separatedBy: "**").enumerated() {
        var run = AttributedString(part)
        if !index.isMultiple(of: 2) {
            run.foregroundColor = MarkII.lightGold
            run.inlinePresentationIntent = .stronglyEmphasized
        }
        result.append(run)
    }
    return Text(result)
}

struct FilmLesson: View {

    let step: Int
    let heading: String
    let title: String
    let action: TutorialHole?
    let link: FilmLink
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        prompt
            .id(action)
            .transition(reduced ? .identity : .opacity.combined(with: .offset(y: -5)))
            .allowsHitTesting(false)
            .animation(reduced ? nil : HalfMotion.optical, value: action)
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text(verbatim: "0\(step) / 06").font(HalfType.mono(11)).foregroundStyle(MarkII.lightGold)
                Text(heading).font(.subheadline.bold()).foregroundStyle(MarkII.paper)
                Spacer(minLength: 0)
                if action == .wind || action == .rewind {
                    DialWitness(link: link, rewind: action == .rewind, reduced: reduced)
                }
            }
            if title != heading {
                lessonText(title).font(.footnote).foregroundStyle(MarkII.paper).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("guide.caption")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.13)))
        .padding(10).frame(maxWidth: 440, maxHeight: .infinity, alignment: .top)
    }
}

// Read only the actual shaft displacement. A partial stroke springs back with the wheel.
private struct DialWitness: View {
    let link: FilmLink
    let rewind: Bool
    let reduced: Bool
    var body: some View {
        let travel = min(1, max(0, rewind ? link.rewindProgress : link.travel))
        ZStack {
            Circle().stroke(.white.opacity(0.22), lineWidth: 1.5)
            Circle().trim(from: 0, to: travel)
                .stroke(MarkII.lightGold, style: .init(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .bold))
                .rotationEffect(.degrees(reduced ? 0 : Double(travel) * 360))
                .foregroundStyle(MarkII.lightGold)
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

// The live camera owns the transport. The shelf supplies only the cassette.
struct RollInsertion {
    enum Phase {
        case ready, released, open, insert, thread, caught, seated, locked

        var waitingForCassette: Bool { self == .ready || self == .released || self == .open }
        var latched: Bool { self == .ready || self == .locked }
        var closed: Bool { latched || self == .released || self == .seated }
    }

    static let shelfFade = 0.15

    let film: FilmRecipe
    var name: String? = nil
    var ink: [Data] = []
    var seed: UInt64 = 0
    var phase = Phase.ready

    @MainActor static func play(_ insertion: Binding<RollInsertion?>, reduced: Bool,
                                cassette: RollInsertion, active: () -> Bool) async -> Bool {
        func valid() -> Bool { !Task.isCancelled && active() }
        guard valid() else { return false }
        guard !reduced else { return true }

        // Wait for rendered contact, including on a busy first launch.
        func move(_ next: Phase, _ animation: Animation) async -> Bool {
            guard valid() else { return false }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                withAnimation(animation, completionCriteria: .removed) {
                    insertion.wrappedValue?.phase = next
                } completion: { done.resume() }
            }
            return valid()
        }

        insertion.wrappedValue = cassette
        await Soundboard.shared.prepareInsertion()
        do {
            try await Task.sleep(for: .seconds(shelfFade))
            guard valid() else { return false }
            Soundboard.shared.play("unlatch")
            Haptics.shared.latch()
            guard await move(.released, .easeOut(duration: 0.055)),
                  await move(.open, .timingCurve(0.22, 0.56, 0.38, 1, duration: 0.25)) else { return false }
            guard await move(.insert, .timingCurve(0.32, 0.05, 0.40, 1, duration: 0.46)) else { return false }
            Soundboard.shared.play("cassetteSeat")
            Haptics.shared.cassetteSeat()
            try await Task.sleep(for: .milliseconds(65))
            guard valid() else { return false }
            Soundboard.shared.play("leaderDraw")
            guard await move(.thread, .easeInOut(duration: 0.51)) else {
                Soundboard.shared.stop("leaderDraw")
                return false
            }
            Soundboard.shared.play("takeUp")
            Haptics.shared.leaderCatch()
            guard await move(.caught, .easeInOut(duration: 0.30)) else { return false }
            try await Task.sleep(for: .milliseconds(100))
            guard await move(.seated, .timingCurve(0.41, 0.02, 0.71, 0.70, duration: 0.46)) else { return false }
            Soundboard.shared.play("doorLock")
            Haptics.shared.closeFilmBack()
            guard await move(.locked, .easeOut(duration: 0.055)) else { return false }
            try await Task.sleep(for: .milliseconds(85))
            return valid()
        } catch { return false }
    }
}

// Material coordinates stay attached to the emulsion, including the holes and edge print.
private struct LoadingLeader: View, Animatable {
    var feed: CGFloat
    var animatableData: CGFloat {
        get { feed }
        set { feed = newValue }
    }

    var body: some View {
        Canvas { context, _ in
            let length = 195 + feed
            guard length > 0 else { return }
            let slack = min(1, max(0, (39 - feed) / 52))
            let curl = min(1, max(0, (-feed - 13) / 45))
            // The free tip curls towards the viewer. Once captured both ends are
            // pinned and the remaining bow flattens during the last tooth of travel.
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                let t = min(1, max(0, (x + feed) / min(length, 182)))
                let bow = sin(.pi * t) * slack * min(10, length * 0.07)
                let lift = bow + 12 * curl * t * t * t
                return CGPoint(x: x + feed, y: y + 16 - lift * (0.94 - y / 210))
            }
            var path = Path()
            path.move(to: point(-52, 0))
            for x in stride(from: 3, to: 157, by: 3) { path.addLine(to: point(CGFloat(x), 0)) }
            path.addCurve(to: point(179, 29), control1: point(172, 0), control2: point(164, 29))
            path.addLine(to: point(190, 29))
            path.addQuadCurve(to: point(195, 34), control: point(195, 29))
            path.addLine(to: point(195, 83))
            path.addQuadCurve(to: point(190, 88), control: point(195, 88))
            for x in stride(from: 189, through: -54, by: -3) { path.addLine(to: point(CGFloat(x), 88)) }
            path.closeSubpath()
            for i in -4..<15 {
                let x = 8.5 + CGFloat(i) * 13
                for y in [CGFloat(9.5), 78.5] where y > 10 || i < 12 {
                    let center = point(x, y)
                    var hole = Path(roundedRect: CGRect(x: -2.5, y: -3.5, width: 5, height: 7), cornerRadius: 1.25)
                    let slope = (point(x + 2, y).y - point(x - 2, y).y) / 4
                    hole = hole.applying(CGAffineTransform(a: 1, b: slope, c: 0, d: 1, tx: center.x, ty: center.y))
                    path.addPath(hole)
                }
            }
            let area = Path(CGRect(x: 0, y: 0, width: 197, height: 120))
            context.clip(to: area)
            context.clip(to: path, style: FillStyle(eoFill: true))
            context.fill(area, with: .linearGradient(Gradient(colors: [
                Color(hex: 0x492115), Color(hex: 0x854423), Color(hex: 0x562418), Color(hex: 0x9c4f28)
            ]), startPoint: CGPoint(x: 0, y: 10), endPoint: CGPoint(x: length, y: 32)))
            let peak = length * (0.42 + 0.32 * curl)
            context.fill(area, with: .linearGradient(Gradient(colors: [
                .clear, .white.opacity(0.08 + 0.16 * slack), .clear
            ]), startPoint: CGPoint(x: peak - 37, y: 50), endPoint: CGPoint(x: peak + 37, y: 60)))
            context.stroke(path, with: .color(Color(hex: 0xffc486).opacity(0.6)), lineWidth: 0.8)
            for (index, label) in ["0", "▶", "135", "0A", "▶"].enumerated() {
                let text = Text(verbatim: label).font(.system(size: 4, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(hex: 0xffbf68).opacity(0.74))
                context.draw(text, at: point(47 + 24 * CGFloat(index), 3))
            }
        }
        .frame(width: 197, height: 120)
        .mask {
            LinearGradient(stops: [.init(color: .white, location: 0.95), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .shadow(color: .black.opacity(0.85), radius: feed >= 39 ? 1 : 3, y: 3)
        .offset(x: 26)
    }
}

// The closed door and the live finder share the same unlit glass.
struct FinderGlass: View {
    @Environment(\.metalLight) private var light
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let tilt = light?.tilt ?? .zero
        let motion = light?.tiltMotion ?? 0
        let reflection = UnitPoint(x: 0.48 - tilt.x * 0.32, y: -0.14 - tilt.y * 0.20)
        let edge = RoundedRectangle(cornerRadius: 2)
        ZStack {
            LinearGradient(colors: [Color(hex: 0x090b0d), Color(hex: 0x030405)],
                           startPoint: .top, endPoint: .bottom)
            EllipticalGradient(stops: [
                .init(color: .white.opacity(0.038), location: 0),
                .init(color: .white.opacity(0.018), location: 0.48),
                .init(color: .white.opacity(0), location: 1)
            ], center: reflection, endRadiusFraction: 0.92)
            if motion > 0 {
                // A broad reflection spans both edges. Tilt shifts its plane, motion controls the fade.
                let x = 0.46 - 0.25 * tilt.x - 0.12 * tilt.y
                let slope = 0.21 + 0.055 * tilt.y - 0.035 * tilt.x
                LinearGradient(stops: [
                    .init(color: .white.opacity(0), location: 0),
                    .init(color: .white.opacity(0.024), location: 0.18),
                    .init(color: .white.opacity(0.092), location: 0.39),
                    .init(color: .white.opacity(0.105), location: 0.46),
                    .init(color: .white.opacity(0.084), location: 0.55),
                    .init(color: .white.opacity(0.016), location: 0.83),
                    .init(color: .white.opacity(0), location: 1)
                ], startPoint: UnitPoint(x: x - 0.54, y: 0.5 - slope),
                   endPoint: UnitPoint(x: x + 0.54, y: 0.5 + slope))
                .opacity(motion)
            }
            edge.strokeBorder(.black.opacity(0.85), lineWidth: 3).blur(radius: 2)
            edge.strokeBorder(LinearGradient(colors: [.white.opacity(0.025), .white.opacity(0.12)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 0.6)
        }
        .clipShape(edge)
        .animation(reduced || light == nil ? nil : HalfMotion.optical, value: light != nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Both faces pivot about the same pin. Project the thickness separately so
// the latch edge still has a visible profile when the door is edge-on.
private struct ChamberDoor: ViewModifier, Animatable {
    var angle: Double
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let tilt = sin(angle * .pi / 180)
        let depth = 1 / (1 - tilt * 0.19)
        let edge = 150 - 300 * cos(angle * .pi / 180) * depth
        ZStack {
            Group {
                if angle > 90 {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.13))
                        RoundedRectangle(cornerRadius: 5).fill(.black).padding(6)
                        RoundedRectangle(cornerRadius: 4).fill(MarkII.steel)
                            .frame(width: 142, height: 86).brightness(-0.60)
                    }
                } else {
                    content.brightness(-0.13 * tilt)
                }
            }
            .frame(width: 300, height: 400)
            .rotation3DEffect(.degrees(angle), axis: (0, 1, 0), anchor: .trailing, perspective: 0.19)
            RoundedRectangle(cornerRadius: 2)
                .fill(LinearGradient(colors: [Color(white: 0.52), Color(white: 0.18), .black],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: 6 * tilt, height: 372 * depth)
                .offset(x: edge + 2 * tilt)
        }
        .shadow(color: .black.opacity(0.88), radius: 1 + 9 * tilt, x: -1 - 16 * tilt, y: 2 + tilt * 3)
    }
}

// The roll has already left the library's camera slot. Keep only a visual
// snapshot until the back locks, even when the empty roll was deleted.
struct RollRemoval {
    enum Stage {
        case ready, winding, released, open, lifted, out, closing, locked

        var door: RollInsertion.Phase {
            switch self {
            case .ready, .winding, .locked: .locked
            case .released, .closing: .seated
            case .open, .lifted, .out: .insert
            }
        }

        var empty: Bool { self == .out || self == .closing || self == .locked }
    }

    let roll: Roll
    var stage = Stage.ready
    var automatic: Bool { roll.shotCount > 0 && !roll.canRewind }
    var turn: Double { automatic && stage != .ready ? 360 : 0 }
}

// A 35 mm strip crosses the exposure gate and catches the right-hand take-up spool.
struct FilmChamber: View {
    @Environment(AppModel.self) private var model
    let phase: RollInsertion.Phase
    let film: FilmRecipe
    let name: String?
    let ink: [Data]
    let seed: UInt64
    var removal: RollRemoval.Stage? = nil
    private var lifted: Bool { removal == .lifted || removal?.empty == true }
    private var away: Bool { phase.waitingForCassette || lifted }
    private var cassetteY: CGFloat {
        if phase.waitingForCassette || removal?.empty == true { return -288 }
        if lifted { return -23 }
        return 0
    }
    private var closed: Bool { phase.closed }
    private var caught: Bool { removal == nil && (phase == .caught || phase == .seated || phase == .locked) }
    // First engage at x=109.5. Four pitches wind the tapered section
    // behind the drum and leave a full-width strip across both rails.
    private var feed: CGFloat { caught ? 39 : phase == .thread ? -13 : -195 }
    private let steel = LinearGradient(colors: [.black, Color(white: 0.42), Color(white: 0.18), .black],
                                       startPoint: .leading, endPoint: .trailing)

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / 300, proxy.size.height / 400)
            ZStack {
                MarkSurface(material: .metal).brightness(-0.085)
                if let plate = UIImage(named: "MarkII/FilmTransport.webp") {
                    Image(uiImage: plate).resizable().interpolation(.high)
                        .frame(width: 300, height: 400)
                }
                VStack(spacing: 7) {
                    Text(film.name).font(.custom("Georgia-Bold", fixedSize: 16))
                        .lineLimit(1).minimumScaleFactor(0.65)
                    Text(verbatim: "ISO " + String(film.iso)).font(HalfType.mono(10))
                        .foregroundStyle(MarkII.lightGold)
                }.frame(width: 240).foregroundStyle(MarkII.paper).offset(y: 152)
                    .opacity(phase.waitingForCassette || removal?.empty == true ? 0 : 1)
                ZStack {
                    spool
                    LoadingLeader(feed: feed)
                    // Crop the shelf artwork at the felt lip. Its baked-in
                    // leader must never protrude behind the moving strip.
                    Cassette(film: film, height: 114)
                        .labeledCassette(name: name, ink: ink, seed: seed)
                        .frame(width: 66, alignment: .leading).clipped()
                        .overlay(alignment: .trailing) {
                            Capsule().fill(steel).frame(width: 3, height: 89)
                        }
                        .rotationEffect(.degrees(away ? -9 : 0))
                        .scaleEffect(away ? 1.12 : 1)
                        .shadow(color: .black.opacity(0.90), radius: away ? 11 : 2, y: 4)
                        .offset(x: away ? -91 : -104.5, y: cassetteY)
                    spoolLip
                    ForEach([-1, 1], id: \.self) { side in
                        hinge.offset(x: 145, y: CGFloat(side) * 116)
                    }
                    back.modifier(ChamberDoor(angle: closed ? 0 : 93))
                }
            }
            .frame(width: 300, height: 400).clipped().scaleEffect(scale)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
    }

    private var hinge: some View {
        VStack(spacing: 1) {
            ForEach(0..<3) { index in
                RoundedRectangle(cornerRadius: 1).fill(steel)
                    .frame(width: 7, height: index == 1 ? 48 : 22)
                    .overlay(alignment: .top) { Color.white.opacity(0.35).frame(height: 0.6) }
            }
        }
        .shadow(color: .black, radius: 1, x: -1, y: 1)
    }

    private var back: some View {
        FinderGlass()
            .overlay {
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.055), .white.opacity(0)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 196, height: 530)
                    .rotationEffect(.degrees(23))
                    .offset(x: closed ? -350 : 350)
            }
            .overlay(alignment: .leading) {
                Capsule().fill(HalfChrome.memberLatch(model.tier))
                    .frame(width: 5, height: 32)
                    .offset(x: phase.latched ? -6 : 1, y: phase.latched ? 5 : -5)
            }
            .clipped()
            .compositingGroup()
    }

    private var spool: some View {
        RoundedRectangle(cornerRadius: 4).fill(steel)
            .frame(width: 39, height: 104)
            .overlay {
                HStack(spacing: 7) {
                    ForEach(0..<15) { _ in Capsule().fill(.black.opacity(0.7)).frame(width: 2, height: 91) }
                }.fixedSize().offset(x: caught ? 26 : -26)
            }.clipped()
            .offset(x: 115)
    }

    private var spoolLip: some View {
        // The hooked tooth disappears around the far side with the film.
        ZStack {
            Capsule().fill(steel).frame(width: 5, height: 91)
                .shadow(color: .black, radius: 1, x: -1)
                .offset(x: 1)
            RoundedRectangle(cornerRadius: 1).fill(MarkII.chrome)
                .frame(width: 3.5, height: 5)
                .shadow(color: .black, radius: 1, y: 1)
                .offset(x: -4.5, y: 34.5)
        }
        .offset(x: caught ? 46.5 : -5.5)
        .frame(width: 24, height: 96).clipped()
        .offset(x: 115)
    }
}

// One set of alloy colours for the top plate, contact surfaces and rotating wheel.
// The polished face is warmer than the recessed cut on both brass finishes.
struct FinishPalette {
    let metal: Color
    let glint: Color
    let recess: Color
    let oxide: Color

    init(_ tier: MembershipTier) {
        switch tier {
        case .free:
            metal = Color(hex: 0xb5bec5)
            glint = Color(hex: 0xeff6fa)
            recess = Color(hex: 0x444b50)
            oxide = Color(hex: 0x889196)
        case .yearly:
            metal = Color(hex: 0xc28b49)
            glint = Color(hex: 0xffdfa0)
            recess = Color(hex: 0x58351b)
            oxide = Color(hex: 0x514731)
        case .lifetime:
            metal = Color(hex: 0xd5a354)
            glint = Color(hex: 0xffe3a5)
            recess = Color(hex: 0x422a18)
            oxide = Color(hex: 0x8e622d)
        }
    }
}

// Surface treatments are clipped to the hardware. They never receive input
// or cover the viewfinder image, legends, counters or exposure indicators.
struct ContactWear: View, Equatable {
    enum Part: UInt64 { case grip = 1, finder, rim, shutter, crank, lever, key, latch, track, screw, handle }
    let part: Part
    let finish: FinishWear
    var inspectionScale: CGFloat? = nil
    var grip: CGRect? = nil
    var controlScale: CGFloat = 1

    fileprivate struct Patch {
        let center: CGPoint
        let radius: CGFloat
        let collar: CGPoint
        let roll: CGFloat
        let bias: Double
    }

    fileprivate func patches(_ size: CGSize) -> [Patch] {
        let rect = grip ?? CGRect(origin: .zero, size: size)
        let scale = inspectionScale ?? controlScale
        let offset = (88 + 39) * scale / 2
        let centers = inspectionScale != nil ? [rect.midX - offset, rect.midX + offset]
            : [rect.midX, rect.midX + (rect.width / 2 - 44) * scale]
        let radius = inspectionScale != nil ? 83 * scale : min(84 * scale, rect.width * 0.25)
        guard radius > 0 else { return [] }
        return centers.enumerated().map { index, x in
            let bias = index == 0 ? finish.thumb : finish.windingSide
            let point = CGPoint(x: x + bias * radius * 0.31, y: rect.midY)
            return Patch(center: point, radius: radius * (1 - 0.11 * abs(bias)),
                         collar: CGPoint(x: x, y: rect.midY), roll: scale * (index == 0 ? 41 : 44), bias: bias)
        }
    }

    var body: some View {
        Canvas { context, size in
            let level = finish.level
            guard level > 0 else { return }
            let w = size.width, h = size.height
            let mid = CGPoint(x: w / 2, y: h / 2)
            let r = min(w,h) / 2
            let area = CGRect(origin: .zero, size: size)
            let alloy = FinishPalette(finish.tier)
            let metal = alloy.metal, glint = alloy.glint
            var rng = SeededRandom(finish.seed &+ part.rawValue)
            func arc(_ radius: CGFloat, _ start: Double, _ span: Double) -> Path {
                var p = Path()
                p.addArc(center: mid, radius: radius, startAngle: .degrees(start),
                         endAngle: .degrees(start + span), clockwise: false)
                return p
            }
            switch part {
            case .grip:
                // Smooth the high points of the leather around the finger rests.
                let amount = max(0, (level - 0.13) / 0.87)
                guard amount > 0 else { return }
                for patch in patches(size) {
                    let center = patch.center, radius = patch.radius
                    let collar = patch.collar, roll = patch.roll
                    context.fill(Path(area), with: .radialGradient(Gradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.44 * amount), location: 0.27),
                        .init(color: Color(hex: 0xe2c695).opacity(0.11 * amount), location: 0.45),
                        .init(color: .clear, location: 1)
                    ]), center: collar, startRadius: roll * 0.94, endRadius: roll * 1.19))
                    context.fill(Path(area), with: .radialGradient(Gradient(colors: [
                        Color(hex: 0x24211e).opacity(amount * 0.64),
                        Color(hex: 0x37332e).opacity(amount * 0.36),
                        Color(hex: 0x37332e).opacity(amount * 0.10),
                        Color(hex: 0x37332e).opacity(0)
                    ]), center: center, startRadius: radius * 0.32, endRadius: radius))
                    // Preserve valleys and flatten the crests of the same tiled grain.
                    // Use the full leather bounds so neither the tile nor the gloss shifts at a grip edge.
                    var grain = context
                    grain.opacity = amount * 0.095
                    grain.blendMode = .screen
                    grain.clipToLayer { layer in
                        layer.fill(Path(area), with: .radialGradient(Gradient(colors: [.white, .clear]),
                                   center: center, startRadius: radius * 0.42, endRadius: radius))
                    }
                    grain.fill(Path(area), with: .tiledImage(Image(uiImage: MarkII.leather)))
                }
            case .track:
                for i in 0..<8 {
                    let y = i < 4 ? 3 + rng.unit() * 3 : h - 6 + rng.unit() * 3
                    let x = 14 + rng.unit() * 18
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x + (12 + rng.unit() * 20) * level, y: y))
                    context.stroke(p, with: .color(alloy.recess.opacity(level * 0.46)), lineWidth: 0.7)
                    context.stroke(p.offsetBy(dx: 0, dy: 0.48), with: .color(glint.opacity(level * 0.42)), lineWidth: 0.38)
                }
            case .screw:
                context.stroke(arc(r - 0.55, -80, 134), with: .color(glint.opacity(level * 0.66)), lineWidth: 0.65)
                context.stroke(arc(r - 0.45, 91, 77), with: .color(metal.opacity(level)), lineWidth: 0.6)
            case .handle:
                context.fill(Path(roundedRect: area.insetBy(dx: 0.8, dy: 1), cornerRadius: 3),
                             with: .linearGradient(Gradient(colors: [.clear, metal.opacity(level * 0.72), .clear]),
                                                    startPoint: .zero, endPoint: mid))
            case .finder:
                for i in 0..<14 {
                    let x = 12 + rng.unit() * max(0, w - 48)
                    let y = i.isMultiple(of: 2) ? 1.8 : h - 2
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x + (1 + rng.unit() * 7) * level, y: y + rng.unit() - 0.5))
                    context.stroke(p, with: .color(glint.opacity(0.5 * level)), lineWidth: 0.45)
                }
                let amount = max(0, level - 0.24)
                let rim = Path(roundedRect: area.insetBy(dx: 1.6, dy: 1.6), cornerRadius: HalfRadius.finder - 1.6)
                for point in [CGPoint.zero, CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)] {
                    let end = 15 + rng.unit() * 31
                    context.stroke(rim, with: .radialGradient(Gradient(colors: [metal.opacity(amount), .clear]),
                                   center: point, startRadius: 3, endRadius: end), lineWidth: 1.8)
                }
            case .shutter:
                let face = Path(ellipseIn: area)
                let fade = max(0, (level - 0.19) / 0.81)
                context.fill(face, with: .radialGradient(Gradient(colors: [
                    Color(hex: 0xf0a17e).opacity(fade * 0.27), Color(hex: 0x852f22).opacity(fade * 0.14)
                ]), center: mid, startRadius: r * 0.23, endRadius: r))
                context.fill(face, with: .radialGradient(Gradient(colors: [
                    Color(hex: 0xffcfa1).opacity(0.23 * level), .clear
                ]), center: CGPoint(x: w * 0.44, y: h * 0.39), startRadius: 3, endRadius: r * 0.84))
                context.clip(to: face)
                var polish = context
                polish.translateBy(x: mid.x - 3 + rng.unit() * 6 + finish.thumb * r * 0.25,
                                   y: mid.y - finish.drag * r * 0.29 + finish.vertical * r * 0.26)
                // Separate local highlights preserve more than one frequent contact point.
                let total = Double(max(32, finish.pressureGrid.reduce(0, +)))
                for (cell, hits) in finish.pressureGrid.enumerated() where hits > 0 {
                    let point = CGPoint(x: mid.x + CGFloat(cell % 3 - 1) * r * 0.49,
                                        y: mid.y + CGFloat(cell / 3 - 1) * r * 0.49)
                    let strength = 0.095 * finish.lacquerWear(cell: cell) + 0.13 * finish.oil * Double(hits) / total
                    context.fill(face, with: .radialGradient(Gradient(colors: [Color(hex: 0xffdebf).opacity(strength), .clear]),
                                                           center: point, startRadius: 0, endRadius: r * 0.78))
                }
                polish.scaleBy(x: 0.63, y: 0.76 + abs(finish.drag) * 0.43)
                let oval = CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)
                polish.fill(Path(ellipseIn: oval), with: .radialGradient(
                    Gradient(colors: [Color(hex: 0xffe2c3).opacity(level * (0.13 + abs(finish.drag) * 0.23)), .clear]),
                    center: .zero, startRadius: 1, endRadius: r))
                // These cuts stay in button coordinates when the user's grip changes.
                // Keep a separate seed so new marks cannot shift previous ones.
                var scars = SeededRandom(finish.seed &+ 779)
                for cell in 0..<9 {
                    let origin = CGPoint(x: mid.x + CGFloat(cell % 3 - 1) * r * 0.49,
                                         y: mid.y + CGFloat(cell / 3 - 1) * r * 0.49)
                    let abrasion = finish.lacquerWear(cell: cell)
                    for _ in 0..<4 {
                        let x = origin.x + (scars.unit() - 0.5) * r * 0.63
                        let y = origin.y + (scars.unit() - 0.5) * r * 0.57
                        let skew = (scars.unit() - 0.5) * 1.3
                        let onset = scars.unit() * 0.64
                        let strength = max(0, (abrasion - onset) / (1 - onset))
                        guard strength > 0 else { continue }
                        var mark = Path()
                        mark.move(to: CGPoint(x: x, y: y))
                        mark.addLine(to: CGPoint(x: x + skew, y: y + strength * 2.8))
                        context.stroke(mark, with: .color(.black.opacity(0.16 * strength)), lineWidth: 0.48)
                        context.stroke(mark.offsetBy(dx: 0.39, dy: 0),
                                       with: .color(.white.opacity(0.22 * strength)), lineWidth: 0.34)
                    }
                }
                let bias = finish.slideWear
                let lacquer = Color(hex: 0xffd4ad)
                for _ in 0..<12 {
                    let x = mid.x + (rng.unit() - 0.5) * r * 0.59
                    let y = mid.y + (rng.unit() - 0.5) * r * 1.11
                    let span = (1.2 + rng.unit() * 5) * level
                    var scratch = Path()
                    scratch.move(to: CGPoint(x: x, y: y))
                    scratch.addLine(to: CGPoint(x: x + 0.5, y: y + span))
                    context.stroke(scratch, with: .color(lacquer.opacity(bias * 0.18)), lineWidth: 0.43)
                }
                context.stroke(arc(r - 1, 99, 46 * level), with: .color(lacquer.opacity(0.42 * level)), lineWidth: 0.8)
                // Stable chips reveal the dark primer first and a thin alloy edge later.
                if level > 0.39 {
                    var chips = SeededRandom(finish.seed &+ 401)
                    for i in 0..<18 {
                        let angle = (i.isMultiple(of: 2) ? 81.0 : 259.0) + chips.unit() * 78 - 39
                        let onset = 0.39 + 0.49 * chips.unit()
                        let radians = angle * .pi / 180
                        let column = cos(radians) < -0.28 ? 0 : cos(radians) > 0.28 ? 2 : 1
                        let cell = (sin(radians) > 0 ? 6 : 0) + column
                        let local = finish.lacquerWear(cell: cell)
                        let loss = min(1, 0.91 * level + 0.13 * local + 0.06 * finish.slideWear)
                        let depth = max(0, (loss - onset) / (1 - onset))
                        let width = 0.48 + chips.unit() * 1.04
                        let span = (1.2 + 7.5 * chips.unit()) * depth
                        guard depth > 0 else { continue }
                        context.stroke(arc(r - 0.94, angle, span), with: .color(alloy.recess.opacity(depth * 0.88)),
                                       lineWidth: width * depth + 0.34)
                        context.stroke(arc(r - 0.66, angle, span * 0.82), with: .color(metal.opacity(depth)),
                                       lineWidth: width * depth)
                        context.stroke(arc(r - 0.43, angle, span * 0.51), with: .color(glint.opacity(depth)), lineWidth: 0.39)
                    }
                }
            case .rim, .lever, .crank:
                if part == .rim && finish.dust > 0 {
                    var dirt = SeededRandom(finish.seed &+ 781)
                    for _ in 0..<48 {
                        let angle = dirt.unit() * 360
                        let shade = dirt.unit() * 0.50 + 0.22
                        context.stroke(arc(r - 4.8 - dirt.unit() * 0.47, angle, 0.42 + dirt.unit() * 1.7),
                                       with: .color(Color(hex: 0xcbbfa9).opacity(shade * finish.dust)), lineWidth: 0.68)
                    }
                }
                if part == .crank {
                    for j in 0..<6 {
                        context.stroke(arc(6.3 + Double(j) * 0.57, rng.unit() * 360, level * 110),
                                       with: .color(metal.opacity(level * 0.48)), lineWidth: 0.38)
                    }
                }
                if part == .rim {
                    for _ in 0..<11 {
                        let angle = rng.unit() * 360
                        let radius = r - 1 - rng.unit() * 3.2
                        let span = level * (1 + rng.unit() * 5)
                        context.stroke(arc(radius, angle, span), with: .color(.black.opacity(0.56 * level)), lineWidth: 0.86)
                        context.stroke(arc(radius - 0.55, angle, span), with: .color(glint.opacity(level)), lineWidth: 0.48)
                    }
                }
                for i in 0..<16 {
                    let start = rng.unit() * 360
                    let depth = rng.unit() * (part == .rim ? 4.0 : 1.4)
                    let span = (9 + 38 * rng.unit()) * level
                    let facet = 0.56 + 0.40 * cos((start + 122) * .pi / 180)
                    let stroke = arc(r - 0.65 - depth, start, span)
                    context.stroke(stroke, with: .color((i % 3 == 0 ? glint : metal).opacity(level * facet)),
                                   lineWidth: i % 4 == 0 ? 1.05 : 0.45)
                }
            case .key, .latch:
                if part == .key {
                    context.fill(Path(roundedRect: area, cornerRadius: 3), with: .radialGradient(
                        Gradient(colors: [glint.opacity(level * 0.14), .clear]),
                        center: mid, startRadius: 0, endRadius: r * 1.35))
                }
                let inset = area.insetBy(dx: 1, dy: 1)
                let path = Path(roundedRect: inset, cornerRadius: part == .key ? 2.0 : 3.0)
                context.stroke(path, with: .radialGradient(Gradient(colors: [glint.opacity(level * 0.88), metal.opacity(level * 0.58), .clear]),
                               center: CGPoint(x: w * 0.74, y: h), startRadius: 2, endRadius: w * 0.56), lineWidth: 1.3)
            }
        }
        .overlay {
            if part == .grip, finish.level > 0.13 { LeatherReflection(surface: self) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}


// Tilt changes only this soft reflection. The contact mask and the embossed
// texture remain registered to the housing, including in the inspection crop.
private struct LeatherReflection: View {
    let surface: ContactWear
    @Environment(\.metalLight) private var light

    var body: some View {
        let angle = WorkshopLight.angle(light?.tilt ?? .zero)
        let amount = (surface.finish.level - 0.13) / 0.87
        Canvas { context, size in
            for patch in surface.patches(size) {
                let r = patch.radius
                let travel = r * (0.32 + CGFloat(surface.finish.seed % 17) * 0.004)
                var sheen = context
                sheen.translateBy(x: patch.center.x - cos(angle) * travel,
                                  y: patch.center.y - sin(angle) * travel)
                sheen.rotate(by: .degrees(-24 + patch.bias * 21))
                sheen.scaleBy(x: 1, y: 0.59 - 0.13 * amount)
                let oval = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
                let tint = Color(hex: 0xe2d7bd)
                sheen.fill(Path(ellipseIn: oval), with: .radialGradient(Gradient(colors: [
                    tint.opacity(amount * 0.105), tint.opacity(amount * 0.056),
                    tint.opacity(amount * 0.012), tint.opacity(0)
                ]), center: .zero, startRadius: 0, endRadius: r))
            }
        }
    }
}
