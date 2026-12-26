import AVFoundation
import SwiftUI

struct ViewfinderView: View {
    var session: CameraSession
    var hasFilm: Bool
    var hint: String
    var grid = false
    var mxReference: UIImage?
    var monochrome = false
    var showEmpty = true
    var trimPreview = false
    var trail: CGFloat
    @Binding var curtain: CGFloat
    var allowTapFocus: Bool = true
    var cameraDenied: Bool = false
    var panelCovered = false
    var onEmptyTap: (() -> Void)? = nil
    var onPermissionTap: (() -> Void)? = nil
    @State private var focusTap: FocusTap?
    @State private var preview = PreviewReference()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if trimPreview {
                    SampleFinder(zoom: 1).saturation(monochrome ? 0 : 1)
                } else {
                    #if targetEnvironment(simulator)
                    SampleFinder(zoom: session.currentZoom).saturation(monochrome ? 0 : 1)
                    #else
                    PreviewLayerView(session: session, smear: trail, reference: preview)
                        .id(ObjectIdentifier(session))
                    if monochrome {
                        Color.gray.blendMode(.saturation).allowsHitTesting(false)
                    }
                    if hasFilm && !cameraDenied {
                        PreviewReturnShield(session: session, covered: panelCovered)
                    }
                    #endif
                }
                if let mxReference {
                    Image(uiImage: mxReference)
                        .resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped().saturation(monochrome ? 0 : 1).opacity(0.24)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if grid {
                    Path { path in
                        for f: CGFloat in [1.0 / 3, 2.0 / 3] {
                            path.move(to: CGPoint(x: f * geo.size.width, y: 0))
                            path.addLine(to: CGPoint(x: f * geo.size.width, y: geo.size.height))
                            path.move(to: CGPoint(x: 0, y: f * geo.size.height))
                            path.addLine(to: CGPoint(x: geo.size.width, y: f * geo.size.height))
                        }
                    }.stroke(.white.opacity(mxReference == nil ? 0.56 : 0.32), lineWidth: 0.7)
                        .shadow(color: .black.opacity(0.55), radius: 0.6).allowsHitTesting(false)
                }
                RadialGradient(
                    colors: [
                        Color.clear,
                        Color.clear,
                        Color.black.opacity(0.16)
                    ],
                    center: .center,
                    startRadius: min(geo.size.width, geo.size.height) * 0.62,
                    endRadius: min(geo.size.width, geo.size.height) * 0.98
                )
                .allowsHitTesting(false)
                Rectangle()
                    .strokeBorder(Color.black.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
                FinderCurtain(amount: $curtain)
                if !session.hasCamera, trail > 0.001 {
                    let barW = geo.size.width * 0.55
                    Rectangle()
                        .fill(Color.black)
                        .frame(width: barW, height: geo.size.height)
                        .offset(x: -geo.size.width / 2 - barW / 2 + trail * (geo.size.width + barW))
                        .allowsHitTesting(false)
                }
                if !hasFilm {
                    FinderGlass()
                }
                if cameraDenied {
                    Color.black.opacity(0.88)
                        .allowsHitTesting(false)
                    Text(L("打开相机权限"))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(white: 0.12))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(white: 0.78), Color(white: 0.52), Color(white: 0.64)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        )
                } else if !hasFilm && showEmpty {
                    EmptyFinderPrompt()
                }
                if hasFilm {
                    FocusReticle(session: session, tap: $focusTap)
                }
                if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(MarkII.lightGold)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 9).padding(.horizontal, 13)
                        .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 5))
                        .padding(.horizontal, session.macroControlVisible ? 54 : 15)
                        .padding(.bottom, session.macroControlVisible ? 98 : 68)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(cameraDenied ? L("打开相机权限") : (hasFilm ? L("取景对焦") : L("装卷")))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if cameraDenied { onPermissionTap?() }
                else if !hasFilm { onEmptyTap?() }
                else if allowTapFocus {
                    let center = CGPoint(x: 0.5, y: 0.5)
                    session.focus(at: center, indicator: center)
                    Haptics.shared.focus()
                }
            }
            .gesture(
                SpatialTapGesture().onEnded { event in
                    if cameraDenied {
                        onPermissionTap?()
                        return
                    }
                    if !hasFilm {
                        onEmptyTap?()
                        return
                    }
                    guard allowTapFocus else { return }
                    if event.location.y > geo.size.height - 48 { return }
                    let nx = min(1, max(0, event.location.x / geo.size.width))
                    let ny = min(1, max(0, event.location.y / geo.size.height))
                    let point = CGPoint(x: nx, y: ny)
                    InteractionMonitor.shared.begin(.focus)
                    focusTap = FocusTap(point: point)
                    let devicePoint = preview.layer?.captureDevicePointConverted(fromLayerPoint: event.location) ?? point
                    session.focus(at: devicePoint, indicator: point)
                    Haptics.shared.focus()
                }
            )
        }
    }
}

// Fixed-size blades keep the preview and overlays out of shutter layout.
private struct EmptyFinderPrompt: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    var body: some View {
        Text(L("装入胶卷"))
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(MarkII.silver.opacity(0.65))
            .opacity(visible || reduceMotion ? 1 : 0)
            .allowsHitTesting(false)
            .task {
                guard !reduceMotion else { return }
                // Let the closed back settle before revealing the prompt.
                do { try await Task.sleep(for: .milliseconds(300)) }
                catch { return }
                withAnimation(.easeOut(duration: 0.24)) { visible = true }
            }
    }
}

// Allow the session queue to invalidate old readiness, then wait at most
// 600 ms for a live preview. A permission change or interruption cannot
// leave the finder covered indefinitely.
@MainActor func waitForFinder(_ ready: () -> Bool) async -> Bool {
    do {
        try await Task.sleep(for: .milliseconds(65))
        for _ in 0..<24 {
            if ready() { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        return !Task.isCancelled
    } catch { return false }
}

// The preview layer can retain its last frame across stopRunning(). Keep it
// behind the finder until the resumed stream has reapplied its controls.
private struct PreviewReturnShield: View {
    let session: CameraSession
    let covered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pending = false

    var body: some View {
        Color.black
            .opacity(pending && !covered ? 1 : 0)
            .allowsHitTesting(false).accessibilityHidden(true)
            .task(id: covered) {
                if covered {
                    pending = true
                    return
                }
                guard pending, await waitForFinder({ session.previewing && session.controlsReady }) else { return }
                withAnimation(reduced ? nil : .easeOut(duration: 0.16)) { pending = false }
            }
    }
}

private struct FinderCurtain: View {
    @Binding var amount: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.black.scaleEffect(x: 1, y: amount, anchor: .top)
            Color.black.scaleEffect(x: 1, y: amount, anchor: .bottom)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct FocusTap: Identifiable {
    let id = UUID()
    let point: CGPoint
}

private struct FocusReticle: View {
    let session: CameraSession
    @Binding var tap: FocusTap?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var scale: CGFloat = 1
    @State private var opacity: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            if let point = tap?.point ?? session.focusIndicator {
                let settled = session.settledFocusPoint == point
                Rectangle()
                    .stroke((settled ? MarkII.lightGold : Color.white).opacity(0.85 * (tap == nil ? 1 : opacity)),
                            lineWidth: settled ? 1.2 : 0.8)
                    .frame(width: 28, height: 28)
                    .scaleEffect(reduced || tap == nil ? 1 : scale)
                    .position(x: point.x * geo.size.width, y: point.y * geo.size.height)
            }
        }
        .allowsHitTesting(false)
        .task(id: tap?.id) {
            guard let id = tap?.id else { return }
            opacity = 1
            scale = reduced ? 1 : 1.15
            do {
                try await Task.sleep(for: .milliseconds(16))
                withAnimation(reduced ? nil : .easeOut(duration: 0.12)) { scale = 1 }
                try await Task.sleep(for: .milliseconds(720))
                withAnimation(reduced ? nil : HalfMotion.optical) { opacity = 0 }
                try await Task.sleep(for: .milliseconds(230))
                if tap?.id == id { tap = nil }
            } catch { return }
        }
    }
}

final class PreviewReference {
    weak var layer: AVCaptureVideoPreviewLayer?
}

struct PreviewLayerView: UIViewRepresentable {
    var session: CameraSession
    var smear: CGFloat = 0
    let reference: PreviewReference

    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.preview.videoGravity = .resizeAspectFill
        v.onRotation = { [weak session] in session?.setInterfaceRotation($0) }
        v.smear = smear
        reference.layer = v.preview
        context.coordinator.observation = v.preview.observe(\.isPreviewing, options: [.new]) { [weak session, weak reference] layer, _ in
            DispatchQueue.main.async { [weak layer] in
                guard let layer, reference?.layer === layer, let session else { return }
                let live = layer.isPreviewing
                guard session.previewing != live else { return }
                session.previewing = live
                if live { PerformanceTrace.event("CameraPreviewLive", id: PerformanceTrace.makeID()) }
            }
        }
        session.attachPreviewLayer(v.preview)
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        if abs(uiView.smear - smear) > 0.0005 {
            uiView.smear = smear
        }
    }

    static func dismantleUIView(_ uiView: PreviewUIView, coordinator: Coordinator) {
        coordinator.observation = nil
        coordinator.session.detachPreviewLayer(uiView.preview)
    }

    final class Coordinator {
        let session: CameraSession
        var observation: NSKeyValueObservation?

        init(session: CameraSession) {
            self.session = session
        }
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private let bar = UIView()
    var onRotation: ((CGFloat) -> Void)?
    private var lastAngle: CGFloat?
    var smear: CGFloat = 0 {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        bar.backgroundColor = .black
        bar.isUserInteractionEnabled = false
        addSubview(bar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let scene = window?.windowScene {
            let orientation: UIInterfaceOrientation
            if #available(iOS 26.0, *) { orientation = scene.effectiveGeometry.interfaceOrientation }
            else { orientation = scene.interfaceOrientation }
            let angle: CGFloat
            switch orientation {
            case .landscapeRight: angle = 0
            case .landscapeLeft: angle = 180
            case .portraitUpsideDown: angle = 270
            default: angle = 90
            }
            if angle != lastAngle { lastAngle = angle; onRotation?(angle) }
        }
        let w = bounds.width * 0.55
        let x = -w + smear * (bounds.width + w)
        bar.frame = CGRect(x: x, y: 0, width: w, height: bounds.height)
        bar.isHidden = smear < 0.001
    }
}

/// Only for the non-interactive membership preview and simulator.
private struct SampleFinder: View {
    let zoom: CGFloat
    private static let image = UIImage(named: "samples/kodak_portra_400/01.jpg")

    var body: some View {
        GeometryReader { geo in
            if let image = Self.image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(max(1, zoom))
                    .clipped()
            } else {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}
