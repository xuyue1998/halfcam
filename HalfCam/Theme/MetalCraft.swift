import CoreMotion
import Observation
import SwiftUI

struct SteelBezel: View {
    var height: CGFloat = 64

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [Color(white: 0.30), Color(white: 0.16), Color(white: 0.11)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            var rng = SeededRandom(0x57EE1)
            var y: CGFloat = 1
            while y < size.height - 4 {
                let a = 0.04 + rng.unit() * 0.07
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(line, with: .color(Color.white.opacity(a)), lineWidth: 0.6)
                y += 1.15 + rng.unit() * 0.7
            }
            ctx.fill(
                Path(CGRect(x: 0, y: 0, width: size.width, height: 18)),
                with: .linearGradient(
                    Gradient(colors: [Color.white.opacity(0.16), Color.clear]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: 18)
                )
            )
            ctx.fill(
                Path(CGRect(x: 0, y: size.height - 3, width: size.width, height: 3)),
                with: .color(.black.opacity(0.55))
            )
        }
        .frame(height: height)
        .metalHighlight(Rectangle().inset(by: 1), lineWidth: 2, opacity: 0.22)
        .allowsHitTesting(false)
    }
}

struct BrassPlate<Content: View>: View {
    var compact: Bool = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .font(HalfType.mono(compact ? 10 : 11, weight: .bold))
            .foregroundStyle(Color(white: 0.12))
            .padding(.horizontal, compact ? 7 : 8)
            .padding(.vertical, compact ? 4 : 5)
            .background(
                RoundedRectangle(cornerRadius: HalfRadius.latch, style: .continuous)
                    .fill(HalfChrome.brassFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: HalfRadius.latch, style: .continuous)
                            .stroke(Color.white.opacity(0.28), lineWidth: 0.6)
                    )
                    .metalHighlight(RoundedRectangle(cornerRadius: HalfRadius.latch), opacity: 0.36)
            )
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

@MainActor
@Observable
final class MetalLight {
    private let motion = CMMotionManager()
    @ObservationIgnored private var trackingID = 0
    private(set) var tilt: CGPoint?
    private(set) var tiltMotion = 0.0

    // Boost the glass only while moving, even if the phone settles at an angle.
    static func nextTiltMotion(current: Double, speed: Double) -> Double {
        let target = min(1, max(0, (speed - 0.035) / 0.22))
        let next = current + (target - current) * (target > current ? 0.48 : 0.08)
        return next < 0.01 ? 0 : next
    }

    func trackTilt() async {
        guard motion.isDeviceMotionAvailable, !Task.isCancelled else { return }
        trackingID += 1
        let id = trackingID
        let interval = 1.0 / 24
        motion.deviceMotionUpdateInterval = interval
        if !motion.isDeviceMotionActive {
            motion.startDeviceMotionUpdates()
        }
        defer {
            if trackingID == id {
                motion.stopDeviceMotionUpdates()
                tilt = nil
                tiltMotion = 0
            }
        }

        var reference: CMAcceleration?
        var filtered = CGPoint.zero
        while !Task.isCancelled, trackingID == id {
            if let sample = motion.deviceMotion {
                let gravity = sample.gravity
                let rate = sample.rotationRate
                let intensity = Self.nextTiltMotion(current: tiltMotion, speed: hypot(rate.x, rate.y))
                if intensity != tiltMotion { tiltMotion = intensity }
                let neutral = reference ?? gravity
                reference = neutral
                let x = min(1, max(-1, (gravity.x - neutral.x) / 0.24))
                let y = min(1, max(-1, (neutral.z - gravity.z) / 0.24))
                filtered.x += (x - filtered.x) * 0.24
                filtered.y += (y - filtered.y) * 0.24
                if let tilt {
                    if abs(tilt.x - filtered.x) + abs(tilt.y - filtered.y) >= 0.025 {
                        self.tilt = filtered
                    }
                } else {
                    tilt = filtered
                }
            }
            do {
                try await Task.sleep(for: .seconds(interval))
            } catch {
                break
            }
        }
    }
}

private struct MetalLightKey: EnvironmentKey {
    static let defaultValue: MetalLight? = nil
}

extension EnvironmentValues {
    var metalLight: MetalLight? {
        get { self[MetalLightKey.self] }
        set { self[MetalLightKey.self] = newValue }
    }
}

extension View {
    func metalHighlight<Outline: Shape>(
        _ outline: Outline, lineWidth: CGFloat = 1.5, opacity: Double = 0.42
    ) -> some View {
        overlay {
            MetalHighlight(outline: outline, lineWidth: lineWidth, opacity: opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

enum WorkshopLight {
    static func angle(_ tilt: CGPoint) -> CGFloat {
        (55 + tilt.x * 68 + tilt.y * 42) * .pi / 180
    }
}

private struct MetalHighlight<Outline: Shape>: View {
    @Environment(\.metalLight) private var light
    let outline: Outline
    let lineWidth: CGFloat
    let opacity: Double

    var body: some View {
        if let tilt = light?.tilt {
            let angle = Angle.radians(WorkshopLight.angle(tilt))
            let highlight = Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: 0.34),
                .init(color: .white.opacity(opacity * 0.38), location: 0.43),
                .init(color: .white.opacity(opacity), location: 0.50),
                .init(color: .white.opacity(opacity * 0.38), location: 0.57),
                .init(color: .clear, location: 0.66),
                .init(color: .clear, location: 1)
            ])
            Canvas { context, size in
                context.stroke(
                    outline.path(in: CGRect(origin: .zero, size: size)),
                    with: .conicGradient(
                        highlight,
                        center: CGPoint(x: size.width / 2, y: size.height / 2),
                        angle: angle
                    ),
                    lineWidth: lineWidth
                )
            }
        }
    }
}

// These layers only shade the camera housing. The finder centre remains transparent.
struct SurfaceReflection: View {
    enum Material { case brushed, lacquer, glass }
    let material: Material
    var finish: FinishWear? = nil
    @Environment(\.metalLight) private var light

    var body: some View {
        let tilt = light?.tilt ?? .zero
        let a = WorkshopLight.angle(tilt)
        let direction = UnitPoint(x: 0.5 - cos(a) * 0.49, y: 0.5 - sin(a) * 0.49)
        Group {
            switch material {
            case .glass:
                let edge = RoundedRectangle(cornerRadius: 2)
                edge.strokeBorder(.black.opacity(0.32), lineWidth: 2.1)
                edge.strokeBorder(LinearGradient(colors: [Color(hex: 0x88ddd9).opacity(0.39), .clear,
                                                         Color(hex: 0xb6a4f1).opacity(0.21)],
                                                 startPoint: direction,
                                                 endPoint: UnitPoint(x: 1 - direction.x, y: 1 - direction.y)), lineWidth: 1)
                edge.inset(by: 2).strokeBorder(.white.opacity(0.078), lineWidth: 0.5)
            case .brushed:
                let phase = CGFloat((finish?.seed ?? 0) % 79) / 790
                let y = 0.28 + phase + tilt.y * 0.34 + tilt.x * 0.13
                let oil = finish?.oil ?? 0
                let thumb = finish?.thumb ?? 0
                RadialGradient(colors: [Color(hex: 0x3b2e22).opacity(oil * 0.16), .clear],
                               center: UnitPoint(x: 0.5 + 0.32 * thumb, y: 0.99), startRadius: 2, endRadius: 26)
                LinearGradient(colors: [.clear, .white.opacity(0.044), .white.opacity(0.12), .clear],
                               startPoint: UnitPoint(x: 0.47, y: y - 0.36),
                               endPoint: UnitPoint(x: 0.53, y: y + 0.36))
                    .mask(Image(uiImage: MarkII.brush).resizable(resizingMode: .tile).contrast(2).luminanceToAlpha())
            case .lacquer:
                let level = finish?.level ?? 0
                let oil = finish?.oil ?? 0
                Circle().fill(RadialGradient(colors: [.white.opacity(0.23 - 0.09 * level + 0.06 * oil), .clear],
                                             center: UnitPoint(x: 0.5 - 0.25 * cos(a), y: 0.5 - 0.25 * sin(a)),
                                             startRadius: 0, endRadius: 9 + 9 * level))
                Circle().inset(by: 1.5)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.33), .clear, .black.opacity(0.23)],
                                                 startPoint: direction, endPoint: .center), lineWidth: 0.8)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
