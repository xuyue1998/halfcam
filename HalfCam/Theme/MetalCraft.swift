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
            }
        }

        var reference: CMAcceleration?
        var filtered = CGPoint.zero
        while !Task.isCancelled, trackingID == id {
            if let gravity = motion.deviceMotion?.gravity {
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

private struct MetalHighlight<Outline: Shape>: View {
    @Environment(\.metalLight) private var light
    let outline: Outline
    let lineWidth: CGFloat
    let opacity: Double

    var body: some View {
        if let tilt = light?.tilt {
            let angle = Angle.degrees(55 + Double(tilt.x) * 68 + Double(tilt.y) * 42)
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
