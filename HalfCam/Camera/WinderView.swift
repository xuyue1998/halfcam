import OSLog
import SwiftUI
import UIKit

// Only the crank observes this transient travel, never the entire camera.
@Observable final class FilmLink {
    // Only crossing zero changes the camera's feedback and release gates.
    private(set) var rewinding = false
    var rewindProgress: CGFloat = 0 {
        didSet {
            if (oldValue == 0) != (rewindProgress == 0) { rewinding = rewindProgress != 0 }
        }
    }
    var travel: CGFloat = 0
    var touching = false
    var reversals = 0
    var returns = 0
}

/// The advance lever has a return spring. The rewind spool only coasts.
struct FilmDialMotion {
    let rewind: Bool
    var angle: CGFloat = 0
    var speed: CGFloat = 0
    var returning = false
    var tension: CGFloat = 0.5

    // Direct manipulation stays one-to-one. Only free travel and feedback
    // reflect the changing take-up radius, stop and release of the leader.
    // Integrate an increasing turn per frame as the supply spool empties.
    // A completed stroke and the beginning of the next one share an angle.
    static func supplyDegrees(frames: Int, capacity: Int, travel: CGFloat) -> Double {
        let n = Double(frames) + Double(travel)
        return -(n * 88 + 36 * n * n / Double(max(1, capacity)))
    }

    static let leaderRelease: CGFloat = 0.87

    func releasedLeader(since before: CGFloat) -> Bool {
        let point = limit * Self.leaderRelease
        return rewind && before < point && angle >= point
    }

    var load: CGFloat {
        let p = min(1, max(0, angle / limit))
        if rewind {
            let taut = min(1, p / 0.07)
            let released = min(1, max(0, (p - Self.leaderRelease + 0.025) / 0.05))
            return (0.48 + 0.35 * taut - 0.20 * p) * (1 - 0.92 * released)
        }
        let stop = max(0, (p - 0.82) / 0.18)
        return min(1, 0.14 + tension * 0.46 + p * 0.12 + stop * stop * 0.36)
    }
    // The pawl sees teeth passing a fixed point, opposite the wheel's rotation.
    func pawlLoad(at crossing: Int, wear: [CGFloat]) -> CGFloat {
        guard !rewind, wear.count == 18 else { return load }
        let index = (18 - crossing % 18) % 18
        return load * (1 - 0.18 * wear[index])
    }

    // Normalised impact at the end stop. Capture before disabling the recognizer,
    // which clears velocity. A slow turn still has the tension of the spring.
    var impact: CGFloat { min(1, max(0, speed / 18)) }

    func crossing(from before: CGFloat, teeth: Int) -> Int? {
        guard angle > before, angle < limit, !returning, teeth > 0 else { return nil }
        let pitch = limit / CGFloat(teeth)
        let index = Int(angle / pitch)
        guard index > Int(before / pitch), index < teeth else { return nil }
        // At high speed the last click would mask the stop. Keep a single catch.
        guard limit - angle >= speed * 0.032 else { return nil }
        return index
    }

    var limit: CGFloat { rewind ? .pi * 2 : CGFloat(AppConst.advanceRadians) }

    mutating func brake() {
        speed = 0
        returning = false
    }

    mutating func drag(_ delta: CGFloat, dt: CGFloat) {
        guard abs(delta) < .pi * 0.65 else { speed = 0; return }
        if delta > 0.0004 {
            angle = min(limit, angle + delta)
            // Filter finger tremor using elapsed time, independently of touch sampling rate.
            let interval = max(1 / 240, dt)
            let measured = min(48, delta / interval)
            let blend = speed <= 0 ? 1 : 1 - exp(-interval / 0.019)
            speed += (measured - speed) * blend
        } else if delta < -0.0004 {
            speed *= exp(-max(0, dt) / 0.022)
        }
    }

    mutating func release(paused: Bool) {
        if paused || speed < (rewind ? 0.4 : 1.4) { speed = 0 }
        returning = !rewind && angle > 0 && speed == 0
    }

    mutating func step(_ dt: CGFloat) {
        if returning {
            // Analytic underdamped return, avoiding frame-rate-dependent spring steps.
            let damping: CGFloat = 3.6
            let omega = sqrt(28 - damping * damping)
            let decay = exp(-damping * dt)
            let c = cos(omega * dt), s = sin(omega * dt) / omega
            let position = angle
            angle = decay * (position * c + (speed + damping * position) * s)
            speed = decay * (speed * c - (28 * position + damping * speed) * s)
            if angle <= 0.002 { angle = 0; brake() }
        } else if speed > 0 {
            // Short substeps keep the last fraction of a turn stable on a dropped frame.
            let steps = max(1, Int(ceil(dt * 120)))
            let step = dt / CGFloat(steps)
            for _ in 0..<steps {
                let resistance = rewind ? 0.94 + 2.05 * load : 2.86 + 1.31 * load
                let decay = exp(-resistance * step)
                angle = min(limit, angle + speed * (1 - decay) / resistance)
                speed *= decay
                if angle == limit { break }
            }
            if speed <= (rewind ? 0.4 : 0.01) { release(paused: true) }
        }
    }
}

// Angles are local to the disc. The raised side of each slot and the
// exposed alloy on its outer bevel share a radial edge and a contact history.
struct WinderTooth {
    let groove: CGFloat
    let pitch: CGFloat

    init(index: Int, teeth: Int) {
        pitch = 2 * .pi / CGFloat(teeth)
        groove = CGFloat(index) * pitch - .pi / 2
    }

    // The pad bridges adjacent ridges. Split a single dose continuously across
    // the seam at twelve o'clock; a change of grip must not double the total.
    static func rub(at angle: CGFloat, travel: CGFloat, radius: CGFloat, into bins: inout [CGFloat]) {
        guard bins.count == 18, travel > 0 else { return }
        let phase = (angle + .pi / 2) * 9 / .pi
        let lower = floor(phase)
        let index = (Int(lower) % 18 + 18) % 18
        let fraction = phase - lower
        // A fingertip on the hub barely brushes the milled edge.
        let t = min(1, max(0, (radius - 0.45) / 0.36))
        let weight = travel * (0.10 + 0.90 * t * t * (3 - 2 * t))
        bins[index] += weight * (1 - fraction)
        bins[(index + 1) % 18] += weight * fraction
    }

    // Leave the recessed side of the previous slot and the dark cut untouched.
    func contact(_ amount: CGFloat) -> ClosedRange<CGFloat> {
        let edge = groove - 0.008
        let span = (pitch - 0.082) * min(1, max(0, amount))
        return (edge - span)...edge
    }
}

struct WinderView: UIViewRepresentable {
    var enabled: Bool
    var finish: FinishWear? = nil
    var renderScale: CGFloat = 1
    var rewindProgress: Binding<CGFloat>? = nil
    var linkToCrank: FilmLink?
    var tension: CGFloat = 0.5
    @Environment(\.metalLight) private var light
    var onAdvanced: (Int?, [Int], CGFloat) -> Void

    func makeUIView(context: Context) -> WinderKnob {
        let view = WinderKnob(rewindProgress: rewindProgress)
        view.linkToCrank = linkToCrank
        view.tension = tension
        view.renderScale = renderScale
        view.finish = finish
        view.onAdvanced = onAdvanced
        view.isKnobEnabled = enabled
        return view
    }

    func updateUIView(_ uiView: WinderKnob, context: Context) {
        if rewindProgress == nil { uiView.setLighting(light?.tilt) }
        uiView.linkToCrank = linkToCrank
        uiView.tension = tension
        uiView.renderScale = renderScale
        uiView.finish = finish
        uiView.rewindProgress = rewindProgress
        uiView.onAdvanced = onAdvanced
        uiView.isKnobEnabled = enabled
    }
}

final class WinderKnob: UIView {
    weak var linkToCrank: FilmLink?
    var onAdvanced: ((Int?, [Int], CGFloat) -> Void)?
    var tension: CGFloat {
        get { motion.tension }
        set { motion.tension = newValue }
    }
    private var contactTravel = [CGFloat](repeating: 0, count: 18)
    private var startingSector: Int?
    var isKnobEnabled = true {
        didSet {
            guard oldValue != isKnobEnabled else { return }
            if !isKnobEnabled {
                stopMotion()
                motion.angle = 0
                applyAngle()
            }
            pin.backgroundColor = (isKnobEnabled ? UIColor(red: 0.72, green: 0.12, blue: 0.14, alpha: 1)
                                                : UIColor(white: 0.47, alpha: 1)).cgColor
        }
    }

    var finish: FinishWear? {
        didSet {
            if finish != oldValue { redrawFinish = true; setNeedsLayout() }
        }
    }
    // A magnified inspection needs more samples, never a per-frame redraw.
    var renderScale: CGFloat = 1 {
        didSet {
            if renderScale != oldValue { redrawFinish = true; setNeedsLayout() }
        }
    }
    private var toothWear: [CGFloat] = []
    private var redrawFinish = false
    private let disc = CALayer()
    private let pin = CALayer()
    private let reflection = CAGradientLayer()
    private let facets = CAShapeLayer()
    private var lastTilt: CGPoint?

    func setLighting(_ tilt: CGPoint?) {
        guard !motion.rewind, lastTilt != tilt else { return }
        lastTilt = tilt
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let angle = WorkshopLight.angle(tilt ?? .zero)
        reflection.endPoint = CGPoint(x: 0.5 + cos(angle) * 0.5, y: 0.5 + sin(angle) * 0.5)
        reflection.opacity = tilt == nil ? 0 : 1
        CATransaction.commit()
    }
    private let flash = CALayer()
    var rewindProgress: Binding<CGFloat>?
    private var motion: FilmDialMotion
    private var link: CADisplayLink?
    private var reverseTravel: CGFloat = 0
    private var lastMovement: TimeInterval = 0
    private var lastPoint: CGPoint?
    private var lastStamp: TimeInterval = 0
    private var teeth: Int { motion.rewind ? 12 : 18 }

    init(rewindProgress: Binding<CGFloat>?) {
        self.rewindProgress = rewindProgress
        motion = FilmDialMotion(rewind: rewindProgress != nil, angle: (rewindProgress?.wrappedValue ?? 0) * 2 * .pi)
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isExclusiveTouch = true
        guard !motion.rewind else { return }
        disc.contentsGravity = .resize
        disc.magnificationFilter = .linear
        disc.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.addSublayer(disc)
        // The mask rotates with the teeth, the room reflection stays in world space.
        reflection.type = .conic
        reflection.startPoint = CGPoint(x: 0.5, y: 0.5)
        reflection.colors = [0, 0.11, 0.68, 0.12, 0, 0.23, 0].map { UIColor(white: 1, alpha: $0).cgColor }
        reflection.locations = [0, 0.43, 0.50, 0.57, 0.66, 0.93, 1]
        reflection.opacity = 0
        reflection.mask = facets
        layer.addSublayer(reflection)
        pin.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        pin.cornerRadius = 6
        pin.backgroundColor = UIColor(red: 0.72, green: 0.12, blue: 0.14, alpha: 1).cgColor
        pin.borderColor = UIColor.black.withAlphaComponent(0.8).cgColor
        pin.borderWidth = 0.8
        disc.addSublayer(pin)
        flash.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        flash.backgroundColor = UIColor.white.cgColor
        flash.opacity = 0
        layer.addSublayer(flash)
        isMultipleTouchEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !motion.rewind else { return }
        let side = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let previousWidth = disc.bounds.width
        disc.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        disc.position = center
        disc.cornerRadius = side / 2
        disc.masksToBounds = true
        reflection.bounds = disc.bounds
        reflection.position = center
        facets.bounds = disc.bounds
        facets.position = CGPoint(x: side / 2, y: side / 2)
        if side > 0, redrawFinish || disc.contents == nil || abs(previousWidth - side) > 0.5 {
            let redraw = PerformanceTrace.begin("WheelSurfaceRedraw")
            defer { PerformanceTrace.end("WheelSurfaceRedraw", redraw) }
            toothWear = (0..<teeth).map { index in
                let groove = WinderTooth(index: index, teeth: teeth).groove
                return CGFloat(finish?.abrasion(at: groove) ?? 0)
            }
            let mask = CGMutablePath()
            let scale = traitCollection.displayScale * renderScale
            disc.contents = Self.makeDisc(size: side * scale, teeth: teeth, finish: finish, wear: toothWear, mask: mask)?.cgImage
            let radius = side / 2 - 1 / scale
            var transform = CGAffineTransform(translationX: side / 2, y: side / 2).scaledBy(x: radius, y: radius)
            facets.path = mask.copy(using: &transform)
            facets.contentsScale = scale
            redrawFinish = false
        }
        let pinS = max(10, side * 0.136)
        pin.bounds = CGRect(x: 0, y: 0, width: pinS, height: pinS)
        pin.cornerRadius = pinS / 2
        pin.position = CGPoint(x: side / 2, y: side * 0.19)
        flash.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        flash.position = center
        flash.cornerRadius = side / 2
        CATransaction.commit()
        applyAngle()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopMotion() }
    }

    private func stopMotion() {
        link?.invalidate()
        link = nil
        motion.brake()
        lastPoint = nil
        if motion.rewind { Soundboard.shared.fadeOut("rewind") }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isKnobEnabled else { return }
        stopMotion()
        InteractionMonitor.shared.begin(motion.rewind ? .rewind : .advance)
        linkToCrank?.touching = true
        reverseTravel = 0
        disc.removeAnimation(forKey: "catch")
        facets.removeAnimation(forKey: "catch")
        if motion.angle == 0 {
            contactTravel = [CGFloat](repeating: 0, count: 18)
            startingSector = nil
        }
        if let touch = touches.first { track(touch) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        // Integrate every sample for velocity, wear and the end stop. Multiple
        // layer commits within a single UIKit event cannot reach the display.
        let before = motion.angle
        for point in event?.coalescedTouches(for: touch) ?? [touch] {
            track(point)
            if motion.angle >= motion.limit { break }
        }
        if motion.angle > before { renderTurn(from: before) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let before = motion.angle
        if let touch = touches.first { track(touch) }
        if motion.angle > before { renderTurn(from: before) }
        release(paused: CACurrentMediaTime() - lastMovement > 0.08)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(paused: true)
    }

    private func release(paused: Bool) {
        linkToCrank?.touching = false
        lastPoint = nil
        guard isKnobEnabled else { return }
        motion.release(paused: paused)
        guard motion.returning || motion.speed > 0 else { stopMotion(); return }
        lastStamp = CACurrentMediaTime()
        let display = CADisplayLink(target: self, selector: #selector(step(_:)))
        display.followScreen(window?.windowScene?.screen)
        link = display
        display.add(to: .main, forMode: .common)
    }

    @objc private func step(_ display: CADisplayLink) {
        let now = max(lastStamp, display.targetTimestamp)
        let dt = min(0.05, now - lastStamp)
        lastStamp = now
        let before = motion.angle
        motion.step(dt)
        if !motion.rewind, before > 0, motion.angle == 0 { linkToCrank?.returns += 1 }
        renderTurn(from: before)
        if !motion.returning && motion.speed == 0 { stopMotion() }
    }

    private func track(_ touch: UITouch) {
        guard isKnobEnabled else { return }
        let point = touch.location(in: self)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = hypot(point.x - center.x, point.y - center.y)
        guard radius >= (motion.rewind ? 7 : 8), radius <= max(64, bounds.width * 0.92) else {
            lastPoint = nil
            motion.brake()
            return
        }

        let previous = lastPoint
        lastPoint = point
        let dt = touch.timestamp - lastStamp
        lastStamp = touch.timestamp
        guard let previous else { return }
        let delta = WinderKnobDelta.from(previous, to: point, center: center)
        let before = motion.angle
        if !motion.rewind, delta < 0, delta > -1, reverseTravel < 0.38 {
            reverseTravel -= delta
            if reverseTravel >= 0.38 { linkToCrank?.reversals += 1 }
        }
        motion.drag(delta, dt: dt)
        guard motion.angle > before else { return }
        if !motion.rewind {
            let angle = atan2(previous.y - center.y, previous.x - center.x) - before
            if startingSector == nil { startingSector = FinishWear.sector(angle) }
            let force = 0.8 + 0.2 * min(1, motion.speed / 15)
            let rim = max(1, min(bounds.width, bounds.height) / 2)
            WinderTooth.rub(at: angle, travel: (motion.angle - before) * force,
                            radius: radius / rim, into: &contactTravel)
        }
        lastMovement = touch.timestamp
    }

    private func renderTurn(from before: CGFloat) {
        InteractionMonitor.shared.extend(motion.rewind ? .rewind : .advance)
        let progress = motion.angle / motion.limit
        if motion.rewind {
            rewindProgress?.wrappedValue = progress
            if motion.releasedLeader(since: before), progress < 1 {
                Soundboard.shared.play("tick", rate: 0.84)
                Haptics.shared.cloth()
            }
            if progress < 1 {
                Soundboard.shared.followRewind(speed: max(1, motion.speed), load: motion.load)
            }
        } else {
            linkToCrank?.travel = progress
            applyAngle()
        }
        if progress < 1 {
            if let crossing = motion.crossing(from: before, teeth: teeth) {
                let load = motion.pawlLoad(at: crossing, wear: toothWear)
                Soundboard.shared.tooth(speed: motion.speed, load: load)
            }
            return
        }
        PerformanceTrace.event(motion.rewind ? "RewindStop" : "AdvanceStop", id: PerformanceTrace.makeID())
        let impact = motion.impact
        isKnobEnabled = false
        if !motion.rewind && !Haptics.reduceMotion {
            // The pin settles against the pawl after a full turn. No additional input.
            let settle = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            let recoil = 0.009 + 0.011 * motion.tension + 0.017 * impact
            settle.values = [0, -recoil, 0.19 * recoil, 0]
            settle.keyTimes = [0, 0.32, 0.69, 1]
            settle.duration = 0.104
            disc.add(settle, forKey: "catch")
            facets.add(settle, forKey: "catch")
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.026 + 0.046 * impact
            pulse.toValue = 0
            pulse.duration = 0.10
            flash.add(pulse, forKey: "advance")
        }
        let scale = 100 / max(motion.limit, contactTravel.reduce(0, +))
        onAdvanced?(startingSector, contactTravel.map { Int(($0 * scale).rounded()) }, impact)
    }

    private func applyAngle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disc.transform = CATransform3DMakeRotation(motion.angle, 0, 0, 1)
        facets.transform = disc.transform
        CATransaction.commit()
    }

    private static func makeDisc(size: CGFloat, teeth: Int, finish: FinishWear?, wear: [CGFloat], mask: CGMutablePath) -> UIImage? {
        let side = max(8, size)
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { ctx in
            let g = ctx.cgContext
            let r = side / 2 - 1
            let c = CGPoint(x: bounds.midX, y: bounds.midY)
            g.translateBy(x: c.x, y: c.y)
            // Render the bevels once. Only the backing layer rotates while winding.
            g.scaleBy(x: r, y: r)
            func circle(_ radius: CGFloat) -> CGRect {
                CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
            }
            func paintBevel(_ radius: CGFloat, _ values: [Int]) {
                let colors = values.map { UIColor(Color(hex: $0)).cgColor } as CFArray
                guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                                colors: colors, locations: nil) else { return }
                g.saveGState()
                g.addEllipse(in: circle(radius))
                g.clip()
                g.drawLinearGradient(gradient, start: CGPoint(x: -radius * 0.72, y: -radius * 0.69),
                                     end: CGPoint(x: radius * 0.72, y: radius * 0.69),
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                g.restoreGState()
            }
            paintBevel(1, [0xb2afa5, 0x514f4b, 0x131312, 0x74736e])
            paintBevel(0.96, [0x171715, 0x090907])
            paintBevel(0.91, [0x85847d, 0x555451, 0x302f2c, 0x181817])
            for i in 0..<teeth {
                let tooth = WinderTooth(index: i, teeth: teeth)
                g.saveGState()
                g.rotate(by: tooth.groove)
                for shade: CGFloat in [0.78, 0.08] {
                    g.setStrokeColor(UIColor(white: shade, alpha: 0.97).cgColor)
                    g.setLineWidth(0.027)
                    g.move(to: CGPoint(x: 0.63, y: 0))
                    g.addLine(to: CGPoint(x: 0.91, y: 0))
                    g.strokePath()
                    g.rotate(by: 0.032)
                }
                g.restoreGState()
            }
            // All wear is baked into the rotating disc, including the outer bevel.
            if let finish, finish.level > 0 {
                var pattern = SeededRandom(finish.seed)
                let palette = FinishPalette(finish.tier)
                let color = UIColor(palette.metal)
                let glint = UIColor(palette.glint)
                let contact = pattern.unit() * 0.84 - 0.42
                g.saveGState()
                g.setLineCap(.butt)
                func arc(_ range: ClosedRange<CGFloat>, radius: CGFloat, width: CGFloat,
                         tint: UIColor, alpha: CGFloat) {
                    guard alpha > 0, range.upperBound > range.lowerBound else { return }
                    g.setStrokeColor(tint.withAlphaComponent(alpha).cgColor)
                    g.setLineWidth(width)
                    g.addArc(center: .zero, radius: radius, startAngle: range.lowerBound,
                             endAngle: range.upperBound, clockwise: false)
                    g.strokePath()
                }
                for i in 0..<teeth {
                    // Keep the existing random stream assigned to the same tooth face.
                    let tooth = WinderTooth(index: (i + 1) % teeth, teeth: teeth)
                    let baseline = 0.28 + 0.72 * pow((cos(tooth.groove - contact) + 1) / 2, 2)
                    let pressure = finish.pressure(at: tooth.groove, fallback: baseline)
                    let intensity = wear[(i + 1) % teeth] * (0.64 + pattern.unit() * 0.36)
                    let polish = min(1, intensity * 1.35)
                    let exposure = max(0, (intensity - 0.16) / 0.84)
                    let shoulder = tooth.contact(0.18 + polish * 0.82)
                    let exposed = tooth.contact(exposure)
                    for (range, radius, width) in [(shoulder, 0.867, 0.031 * polish), (exposed, 0.98, 0.021 * exposure)] where width > 0 {
                        let facet = CGMutablePath()
                        facet.addArc(center: .zero, radius: radius, startAngle: range.lowerBound,
                                     endAngle: range.upperBound, clockwise: false)
                        mask.addPath(facet.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 1))
                    }
                    // Join the polished shoulder to the bevel across the narrow chamfer.
                    // A pair of tapered streaks leaves the root and neighbouring tooth dark.
                    if exposure > 0 {
                        let edge = exposed.upperBound
                        let span = edge - exposed.lowerBound
                        for band in 0..<5 {
                            let p = CGFloat(band) / 4
                            let tip = edge - span * 0.055 * p
                            let start = tip - span * (0.64 - 0.31 * p)
                            arc(start...tip, radius: 0.91 + p * 0.014, width: 0.016,
                                tint: band == 0 ? glint : color, alpha: exposure * (0.63 - 0.25 * p))
                        }
                        let bridge = CGMutablePath()
                        let direction = edge - span * 0.18
                        bridge.move(to: CGPoint(x: 0.90 * cos(direction), y: 0.90 * sin(direction)))
                        bridge.addLine(to: CGPoint(x: 0.98 * cos(direction), y: 0.98 * sin(direction)))
                        mask.addPath(bridge.copy(strokingWithWidth: min(span * 0.16, 0.012),
                                                 lineCap: .butt, lineJoin: .round, miterLimit: 1))
                    }
                    let oxide = finish.oxidation * (1 - pressure * 0.89) * (finish.tier == .free ? 0.17 : 0.72)
                    arc(shoulder, radius: 0.833, width: 0.029,
                        tint: UIColor(palette.oxide), alpha: oxide * polish)
                    // The protected floor holds removable residue. Keep the ridge bright.
                    arc(tooth.contact(0.88), radius: 0.787, width: 0.177,
                        tint: UIColor(white: 0.11, alpha: 1), alpha: 0.12 * finish.oil * pressure)
                    let dirt = finish.dust * (1 - 0.45 * pressure)
                    arc((tooth.groove + 0.018)...(tooth.groove + 0.043), radius: 0.71,
                        width: 0.056, tint: UIColor(white: 0.76, alpha: 1), alpha: dirt * 0.41)
                    arc(shoulder, radius: 0.864, width: 0.024 + 0.04 * polish,
                        tint: color, alpha: polish * 0.91)
                    arc(tooth.contact(polish * 0.64), radius: 0.893, width: 0.018,
                        tint: glint, alpha: polish * 0.89)
                    // A worn crest rolls into the recess. Pair a shortening shadow
                    // with a broad bevel and a smaller catchlight on the raised wall.
                    if exposure > 0 {
                        g.saveGState()
                        g.rotate(by: tooth.groove)
                        let roundness = exposure * exposure
                        let shoulder = CGRect(x: 0.792, y: -0.085, width: 0.12, height: 0.095)
                        let corner = CGFloat(0.044) * roundness
                        g.addPath(CGPath(roundedRect: shoulder, cornerWidth: corner, cornerHeight: corner, transform: nil))
                        g.clip()
                        if let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
                            UIColor.clear.cgColor, color.withAlphaComponent(0.58 * exposure).cgColor,
                            glint.withAlphaComponent(0.78 * exposure).cgColor,
                            UIColor.black.withAlphaComponent(0.64 * exposure).cgColor
                        ] as CFArray, locations: [0, 0.48, 0.76, 1]) {
                            g.drawLinearGradient(shade, start: CGPoint(x: 0.82, y: -0.074),
                                                end: CGPoint(x: 0.90, y: 0.012), options: [])
                        }
                        g.restoreGState()
                    }
                    // A narrow stroke follows the bright wall down the slot, never its floor.
                    g.saveGState()
                    g.rotate(by: tooth.groove - 0.009)
                    g.setStrokeColor(color.withAlphaComponent(0.94 * polish).cgColor)
                    g.setLineCap(.round)
                    g.setLineWidth(0.015 + 0.014 * polish)
                    g.move(to: CGPoint(x: 0.89 - 0.21 * polish, y: 0))
                    g.addLine(to: CGPoint(x: 0.899 - 0.013 * exposure, y: 0))
                    g.strokePath()
                    g.restoreGState()
                    for band in 0..<3 {
                        let radius = 0.745 + Double(band) * 0.039 + pattern.unit() * 0.024
                        let span = shoulder.upperBound - shoulder.lowerBound
                        let end = shoulder.upperBound - span * 0.32 * pattern.unit()
                        let start = end - span * (0.19 + 0.46 * pattern.unit())
                        arc(start...end, radius: radius, width: 0.009,
                            tint: band == 1 ? .black : color, alpha: 0.62 * intensity)
                    }
                    // The outer lip wears later. Its exposed area is always inside the polished footprint.
                    arc(exposed, radius: 0.978, width: 0.019 + exposure * 0.018,
                        tint: color, alpha: exposure)
                    arc(tooth.contact(exposure * 0.58), radius: 0.987, width: 0.009,
                        tint: glint, alpha: exposure * 0.86)
                }
                g.restoreGState()
            }
            paintBevel(0.63, [0x454440, 0x282723])
            paintBevel(0.51, [0x181816, 0x080807])
            paintBevel(0.465, [0xaaaaa3, 0x5d5c57, 0x2b2a28, 0x494945, 0x1c1c1a])
            // Circular turning marks belong to the blank, and survive refinishing.
            // Draw them into the cached disc once. They never run on display-link ticks.
            var lathe = SeededRandom((finish?.seed ?? 0) &+ 301)
            g.saveGState()
            var track: CGFloat = 0.177
            while track < 0.458 {
                let shade = lathe.unit() > 0.56 ? CGFloat(1) : 0
                let opacity = shade == 1 ? 0.032 + lathe.unit() * 0.06 : 0.12 + lathe.unit() * 0.11
                g.setStrokeColor(UIColor(white: shade, alpha: opacity).cgColor)
                g.setLineWidth(0.004 + lathe.unit() * 0.005)
                g.strokeEllipse(in: circle(track))
                track += 0.010 + lathe.unit() * 0.010
            }
            // The recessed hub receives scattered, short sleeks, never rim-sized chips.
            if let finish, finish.level > 0 {
                for _ in 0..<14 {
                    let start = lathe.unit() * 2 * CGFloat.pi
                    let radius = 0.19 + lathe.unit() * 0.24
                    let span = 0.04 + lathe.unit() * 0.26
                    let force = finish.abrasion(at: start)
                    g.setLineWidth(0.008)
                    g.setStrokeColor(UIColor(white: 0.88, alpha: 0.23 * force).cgColor)
                    g.addArc(center: .zero, radius: radius, startAngle: start, endAngle: start + span * force, clockwise: false)
                    g.strokePath()
                }
            }
            g.restoreGState()
            paintBevel(0.16, [0x11110f, 0x282724])
            paintBevel(0.128, [0xe3e2d9, 0xa5a39a, 0x7f7e79])
        }
    }
}

enum WinderKnobDelta {
    static func from(_ a: CGPoint, to b: CGPoint, center c: CGPoint) -> CGFloat {
        let v1x = a.x - c.x
        let v1y = a.y - c.y
        let v2x = b.x - c.x
        let v2y = b.y - c.y
        return atan2(v1x * v2y - v1y * v2x, v1x * v2x + v1y * v2y)
    }
}

struct ShutterHitView: UIViewRepresentable {
    var allowEV: Bool
    var onDown: (Int) -> Void
    var onPress: (OSSignpostID) -> Void
    var onRelease: () -> Void
    var onEVChanged: (CGFloat) -> Void
    var onEVEnded: () -> Void
    var canResetEV: () -> Bool
    var onResetEV: () -> Void

    func makeUIView(context: Context) -> ShutterHit {
        let view = ShutterHit()
        view.allowEV = allowEV
        view.onDown = onDown
        view.onPress = onPress
        view.onRelease = onRelease
        view.onEVChanged = onEVChanged
        view.onEVEnded = onEVEnded
        view.canResetEV = canResetEV
        view.onResetEV = onResetEV
        return view
    }

    func updateUIView(_ uiView: ShutterHit, context: Context) {
        uiView.allowEV = allowEV
        uiView.onDown = onDown
        uiView.onPress = onPress
        uiView.onRelease = onRelease
        uiView.onEVChanged = onEVChanged
        uiView.onEVEnded = onEVEnded
        uiView.canResetEV = canResetEV
        uiView.onResetEV = onResetEV
    }
}

enum ShutterGesture {
    static func adjustsExposure(dx: CGFloat, dy: CGFloat) -> Bool {
        abs(dy) >= 16 && abs(dy) >= abs(dx) * 1.6
    }
}

final class ShutterHit: UIView {
    var allowEV = true
    var onDown: ((Int) -> Void)?
    var onPress: ((OSSignpostID) -> Void)?
    var onRelease: (() -> Void)?
    var onEVChanged: ((CGFloat) -> Void)?
    var onEVEnded: (() -> Void)?
    var canResetEV: (() -> Bool)?
    var onResetEV: (() -> Void)?
    private var lastTap: TimeInterval?
    private var touchTrace: OSSignpostID?
    private var draggingEV = false
    private var cancelled = false
    private var start: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isExclusiveTouch = true
        isMultipleTouchEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard touchTrace == nil, let touch = touches.first else { return }
        draggingEV = false
        cancelled = false
        start = touch.location(in: self)
        let trace = PerformanceTrace.makeID()
        touchTrace = trace
        PerformanceTrace.event("ShutterTouchDown", id: trace)
        InteractionMonitor.shared.begin(.shutter)
        let fraction = start.x / max(1, bounds.width)
        let height = start.y / max(1, bounds.height)
        let column = fraction < 0.37 ? 0 : fraction > 0.63 ? 2 : 1
        let row = height < 0.37 ? 0 : height > 0.63 ? 2 : 1
        onDown?(row * 3 + column)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard touchTrace != nil, let touch = touches.first else { return }
        let p = touch.location(in: self)
        let dy = p.y - start.y
        let dx = p.x - start.x
        guard !cancelled else { return }
        if !draggingEV, allowEV, ShutterGesture.adjustsExposure(dx: dx, dy: dy) {
            draggingEV = true
        }
        if draggingEV {
            onEVChanged?(dy - (dy > 0 ? 12 : -12))
        } else if !bounds.contains(p) || abs(dx) > 32 {
            cancelled = true
            onRelease?()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        let touch = touches.first
        let inside = touch.map { bounds.contains($0.location(in: self)) } ?? false
        finish(tapAt: inside && !cancelled ? touch?.timestamp : nil)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        finish(tapAt: nil)
    }

    private func finish(tapAt: TimeInterval?) {
        guard let trace = touchTrace else { return }
        touchTrace = nil
        let wasDragging = draggingEV
        draggingEV = false
        if wasDragging {
            lastTap = nil
            onEVEnded?()
        } else if let tapAt {
            if let lastTap, tapAt >= lastTap, tapAt - lastTap < 0.28, canResetEV?() == true {
                self.lastTap = nil
                onResetEV?()
            } else {
                lastTap = tapAt
                PerformanceTrace.event("ShutterTouchUp", id: trace)
                onPress?(trace)
            }
        } else {
            lastTap = nil
        }
        onRelease?()
    }
}
