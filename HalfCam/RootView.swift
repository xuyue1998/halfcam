import SwiftUI

enum HalfMotion {
    static let mechanical = Animation.spring(response: 0.16, dampingFraction: 0.83)
    static let drawer = Animation.spring(response: 0.34, dampingFraction: 0.92)
    static let panelDuration = 0.32
    static let panel = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: panelDuration)
    static let heavyDrawer = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.36)
    static let restore = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let paper = Animation.smooth(duration: 0.32)
    static let transfer = Animation.easeInOut(duration: 0.52)
    static let optical = Animation.easeOut(duration: 0.20)

    static func close(_ velocity: CGFloat = 0) -> Animation {
        .easeOut(duration: max(0.14, 0.22 - Double(max(0, velocity)) / 16000))
    }

    static func pull(_ offset: GestureState<CGFloat>, close: @escaping (CGFloat) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating(offset) { value, y, transaction in
                transaction.animation = nil
                y = max(0, value.translation.height)
            }
            .onEnded { value in
                guard value.translation.height > 0,
                      value.translation.height > 80 || value.predictedEndTranslation.height > 140 else { return }
                Haptics.shared.latch()
                close(value.velocity.height)
            }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var metalLight = MetalLight()
    @Namespace private var printSpace
    @State private var movingPrint: Roll?

    var body: some View {
        let highlightsEnabled = scenePhase == .active && !reduceMotion && !lowPower
        let light: MetalLight? = highlightsEnabled ? metalLight : nil
        let darkroomRoll = model.showDarkroom ? model.rolls.first { $0.id == model.ritualRollId } : nil
        let paywallVisible = model.showPaywall && !model.presentingLoadRoll
        ZStack {
            CameraView()
                // A stereo print can open the store while its viewer stays mounted.
                // Only the frontmost surface should reserve space or suppress receipts.
                .transformPreference(FeedbackBlock.self) { if paywallVisible { $0 = false } }
                .transformPreference(FeedbackClearance.self) { if paywallVisible { $0 = 0 } }
                // The album already exists behind the moving print. Expose its
                // controls to VoiceOver only when they can also accept taps.
                .coveredByModal(darkroomRoll != nil || paywallVisible || movingPrint != nil)
                .ignoresSafeArea(.keyboard, edges: model.showAlbum || model.showSettings ? [] : .bottom)
                .environment(\.metalLight, darkroomRoll != nil || paywallVisible ? nil : light)
            if let darkroomRoll {
                DarkroomView(rollId: darkroomRoll.id, roll: darkroomRoll, handoff: { movingPrint = $0 })
                    .id(darkroomRoll.id)
                    .coveredByModal(paywallVisible)
                    .environment(model)
                    .environment(\.locale, model.language.locale)
                    .environment(\.metalLight, paywallVisible ? nil : light)
                    .transition(.opacity)
                    // Keep the outgoing print above the new viewer until its
                    // movement has finished, including the removal frame.
                    .zIndex(1)
            }
            // One opaque print follows the two layouts. Fading two copies
            // independently would darken the photograph and double its edges.
            if let movingPrint, !reduceMotion {
                FilmStrip(roll: movingPrint, frames: Array(movingPrint.frames.prefix(2)), kind: .display)
                    .matchedGeometryEffect(id: movingPrint.id, in: printSpace, isSource: false)
                    .allowsHitTesting(false).accessibilityHidden(true)
                    .transition(.identity).zIndex(1.5)
            }
            if paywallVisible {
                PaywallView()
                    .environment(model)
                    .environment(\.locale, model.language.locale)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .blocksFeedback(!paywallVisible && (darkroomRoll != nil || movingPrint != nil))
        .modifier(FeedbackHost())
        .onChange(of: model.isCapturing || model.pipelineRunning, initial: true) { _, busy in
            UsageAnalytics.shared.setBusy(busy)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .background { UsageAnalytics.shared.background() }
            if phase == .active { UsageAnalytics.shared.activate() }
        }
        .background { StoreFeedback() }
        .environment(\.metalLight, light)
        .environment(\.printSpace, movingPrint == nil || reduceMotion ? nil : printSpace)
        .onChange(of: model.showDarkroom) { _, active in
            if active || !model.showAlbum { movingPrint = nil }
        }
        .onChange(of: reduceMotion) { _, _ in movingPrint = nil }
        .onChange(of: model.tier, initial: true) { _, _ in model.syncSkipGrant() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .task(id: highlightsEnabled) {
            if highlightsEnabled {
                await metalLight.trackTilt()
            }
        }
        .preferredColorScheme(.dark)
        .animation(model.showAlbum ? HalfMotion.transfer : .easeOut(duration: 0.16),
                   value: model.showDarkroom)
        .animation(HalfMotion.optical, value: model.showPaywall)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .environment(\.locale, model.language.locale)
        .modifier(MarkWindow())
    }
}

struct CloseLatch: View {
    var title: String = L("合上")
    var action: () -> Void

    var body: some View {
        Button {
            Haptics.shared.chrome()
            action()
        } label: {
            HStack(spacing: 8) {
                Capsule()
                    .fill(HalfChrome.latchFill)
                    .frame(width: 18, height: 6)
                    .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 0.5))
                    .metalHighlight(Capsule(), lineWidth: 1)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MarkII.paper)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// Only the foreground presentation owns the timer. A new event always gets a
// new identity, even when its localized text hasn't changed.
@Observable
final class FeedbackCenter {
    enum Kind: Int {
        case album, darkbox, pendingPurchase, purchase, failure, storage, library
        var important: Bool { rawValue >= Kind.failure.rawValue }
        var requiresAcknowledgement: Bool { rawValue >= Kind.storage.rawValue }
    }

    struct RollReceipt: Equatable {
        let title: String
        let count: String
    }

    struct Event: Identifiable {
        var id = UUID()
        let kind: Kind
        let text: String
        let productID: String?
        let receipt: RollReceipt?
        var announcement: String {
            guard let receipt else { return text }
            return [receipt.title, receipt.count, text].joined(separator: "\n")
        }
        var announced = false

        // Store events can complete while an unrelated drawer or error is visible.
        var transient: Bool { !kind.important && productID == nil }
    }

    private(set) var pending: [Event] = []
    var current: Event? { pending.first }

    func dismissReceipts(for productID: String) {
        pending.removeAll { $0.kind == .purchase && $0.productID == productID }
    }

    func resolvePurchase(_ productID: String) {
        pending.removeAll { $0.kind == .pendingPurchase && $0.productID == productID }
    }

    func post(_ text: String, _ kind: Kind, productID: String? = nil, receipt: RollReceipt? = nil) {
        guard !text.isEmpty else { return }
        if let productID, kind != .pendingPurchase { resolvePurchase(productID) }
        let event = Event(kind: kind, text: text, productID: productID, receipt: receipt)
        if let index = pending.firstIndex(where: {
            $0.kind == kind && $0.text == text && $0.productID == productID && $0.receipt == receipt
        }) {
            // Refresh the timer without losing position or VoiceOver history.
            pending[index].id = event.id
            return
        }
        if event.transient && pending.contains(where: { !$0.transient }) { return }
        discardSuccess()
        let index = pending.firstIndex { $0.kind.rawValue < kind.rawValue } ?? pending.endIndex
        pending.insert(event, at: index)
    }

    func discardSuccess() {
        pending.removeAll { $0.transient }
    }

    func finish(_ id: UUID) {
        guard current?.id == id else { return }
        pending.removeFirst()
    }

    func shouldAnnounce(_ id: UUID) -> Bool {
        guard let current, current.id == id, !current.announced else { return false }
        pending[0].announced = true
        return true
    }
}

private struct FeedbackBlock: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

private struct FeedbackClearance: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    func reserveFeedbackSpace() -> some View {
        background {
            GeometryReader { geo in
                Color.clear.preference(key: FeedbackClearance.self, value: geo.size.height)
            }
        }
    }

    func blocksFeedback(_ blocked: Bool = true) -> some View {
        background { if blocked { Color.clear.preference(key: FeedbackBlock.self, value: true) } }
    }
}

struct FeedbackHost: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var covered = false
    @State private var clearance: CGFloat = 0
    @State private var presentedID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var loader = false

    private var active: Bool { loader == model.presentingLoadRoll && phase == .active }
    private var screen: String {
        if model.showPaywall { return "membership" }
        if model.presentingLoadRoll { return "loader" }
        if model.showDarkroom { return "develop" }
        if model.showSettings { return "settings" }
        if model.showAlbum { return "album" }
        if model.showDarkbox { return "darkbox" }
        return "camera"
    }

    func body(content: Content) -> some View {
        let center = model.feedback
        let event = active && !covered ? center.current : nil
        let visible = event?.id == presentedID ? event : nil
        let ticket = visible?.kind == .purchase && visible?.productID == Entitlements.skipPack3Id
        let alert = visible?.kind.requiresAcknowledgement == true
        let grant = active && !covered && !alert && !ticket && !model.showPaywall && !model.isCapturing
            && !model.showDarkroom && !model.exportBusy ? model.membership.pendingAssembly : nil
        content
            .task(id: grant) {
                guard let grant else { return }
                // Let the foreground host settle, including a loader or permission sheet.
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard !Task.isCancelled, active, !covered, !model.showPaywall,
                      model.membership.pendingAssembly == grant else { return }
                model.openMembership()
            }
            .onPreferenceChange(FeedbackClearance.self) { clearance = $0 }
            .onPreferenceChange(FeedbackBlock.self) { covered = $0 }
            .onChange(of: covered) { _, blocked in
                if active && blocked { center.discardSuccess() }
            }
            .onChange(of: screen) { _, _ in
                if !loader { center.discardSuccess() }
            }
            .coveredByModal(alert || ticket)
            .overlay(alignment: .bottom) {
                if let event = visible {
                    if ticket {
                        TicketSlip(event: event) { center.finish(event.id) }.id(event.id)
                    } else if alert {
                        ChromeConfirm(title: event.text, confirmTitle: L("好"), cancelTitle: nil,
                                      confirm: { center.finish(event.id) }, cancel: { center.finish(event.id) })
                    } else {
                        Group {
                            if event.kind == .purchase {
                                PurchaseSlip(event: event).id(event.id)
                            } else if let receipt = event.receipt {
                                RollRemovalSlip(receipt: receipt, status: event.text)
                            } else {
                                MarkToast(text: event.text)
                            }
                        }
                            .padding(.horizontal, 20)
                            .padding(.bottom, clearance + 24)
                            .allowsHitTesting(false)
                            .transition(event.receipt == nil || reduceMotion ? .opacity :
                                .opacity.combined(with: .offset(y: 6)))
                    }
                }
            }
            .task(id: event?.id) {
                presentedID = nil
                guard let event else { return }
                // Let newly presented sheets and drawers report their coverage first.
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, center.current?.id == event.id else { return }
                withAnimation(event.receipt == nil ? nil : HalfMotion.optical) {
                    presentedID = event.id
                }
                if center.shouldAnnounce(event.id) {
                    UIAccessibility.post(notification: .announcement, argument: event.announcement)
                }
                guard !event.kind.requiresAcknowledgement,
                      !(event.kind == .purchase && event.productID == Entitlements.skipPack3Id) else { return }
                let long = event.kind == .purchase || event.kind.important || UIAccessibility.isVoiceOverRunning
                try? await Task.sleep(for: .milliseconds(long ? 4900 : 2400))
                guard !Task.isCancelled else { return }
                withAnimation(event.receipt == nil ? nil : HalfMotion.optical) {
                    center.finish(event.id)
                }
            }
    }
}

private struct PurchaseSlip: View {
    let event: FeedbackCenter.Event
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var visible = false

    private var symbol: String {
        switch event.productID {
        case Entitlements.paperID: "photo.stack"
        default: "creditcard"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "HALF CAM").font(.caption2.monospaced().bold()).tracking(2)
                Text(event.text).font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Image(systemName: "checkmark.seal.fill").font(.title2)
                .foregroundStyle(Color(hex: 0x88432b)).rotationEffect(.degrees(-12))
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(event.text)
        .foregroundStyle(MarkII.ink)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(MarkII.paper, in: RoundedRectangle(cornerRadius: 9))
        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
        .frame(maxWidth: 440)
        .offset(y: visible || reduced ? 0 : 18)
        .onAppear { withAnimation(reduced ? nil : HalfMotion.paper) { visible = true } }
    }
}

private struct RollRemovalSlip: View {
    let receipt: FeedbackCenter.RollReceipt
    let status: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    title.fixedSize()
                    count.fixedSize()
                }
                VStack(alignment: .leading, spacing: 3) {
                    title
                    count
                }
            }
            Text(status).font(.footnote).foregroundStyle(MarkII.silver)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(MarkII.black.opacity(0.97), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(MarkII.lightGold.opacity(0.32), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
        .frame(maxWidth: 440)
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(verbatim: receipt.title).font(.custom("Georgia-Bold", size: 16, relativeTo: .headline))
            .foregroundStyle(MarkII.paper)
    }

    private var count: some View {
        Text(receipt.count).font(.system(.footnote, design: .monospaced))
            .foregroundStyle(MarkII.lightGold)
    }
}

struct MarkToast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .foregroundStyle(MarkII.lightGold)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 15).padding(.vertical, 10)
            .background(MarkII.black.opacity(0.95), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarkII.lightGold.opacity(0.26)))
            .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
            .frame(maxWidth: 440)
    }
}

struct ChromeConfirm: View {
    var title: String
    var message: String? = nil
    var confirmTitle: String
    var destructive = false
    var preferred: (title: String, id: String, action: () -> Void)? = nil
    var cancelTitle: String? = L("取消")
    var confirm: () -> Void
    var cancel: () -> Void

    var body: some View {
        MarkDrawer(cancel: cancel) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).drawerHeading()
                if let message {
                    Text(message).font(.system(size: 14)).lineSpacing(4).foregroundStyle(MarkII.silver)
                }
            }.fixedSize(horizontal: false, vertical: true)
        } actions: {
            VStack(spacing: 10) {
                if let preferred {
                    Button {
                        Haptics.shared.chrome()
                        preferred.action()
                    } label: { MarkAction(preferred.title) }
                    .accessibilityIdentifier(preferred.id)
                }
                HStack(spacing: 10) {
                    if let cancelTitle {
                        Button {
                            Haptics.shared.chrome()
                            cancel()
                        } label: { MarkAction(cancelTitle, primary: false) }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("confirm.cancel")
                    }
                    Button {
                        Haptics.shared.latch()
                        confirm()
                    } label: { MarkAction(confirmTitle, primary: preferred == nil, destructive: destructive) }
                        .accessibilityIdentifier("confirm.accept")
                }
            }
        }
    }
}

struct ReleaseNotes: View {
    // Change only for a new set of highlights. Patch builds reuse the same card.
    static let version = "2.6.10"
    static let seenKey = "halfcam.release.seen." + version + ".guide"
    let reviewing: Bool
    var markAsSeen = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    private static let preview = PresentationDetent.height(634)
    @State private var detent = ReleaseNotes.preview
    private var expanded: Bool { detent == .large }
    @AppStorage(ReleaseNotes.seenKey) private var seen = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 0) { highlights; guide }
                } else if expanded {
                    guide
                } else {
                    highlights
                }
            }
            .multilineTextAlignment(.leading)
            .scrollBounceBehavior(.basedOnSize)
            .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { drag in
                guard !expanded, !typeSize.isAccessibilitySize,
                      drag.translation.height < -36,
                      -drag.translation.height > abs(drag.translation.width) else { return }
                withAnimation { detent = .large }
            })
            if !typeSize.isAccessibilitySize {
                Button {
                    withAnimation { detent = expanded ? Self.preview : .large }
                } label: {
                    Label(expanded ? L("这次更新了什么") : L("查看全部更新"),
                          systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MarkII.lightGold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            Button { dismiss() } label: {
                Text(reviewing ? L("知道了") : L("开始拍摄"))
                    .font(.headline).foregroundStyle(MarkII.ink)
                    .padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 52)
                    .background(MarkII.paper, in: RoundedRectangle(cornerRadius: 15))
            }
            .buttonStyle(.plain).padding(.horizontal, 24).padding(.vertical, 12)
        }
        .foregroundStyle(MarkII.paper)
        .presentationBackground(MarkII.panel)
        .presentationCornerRadius(30)
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [Self.preview, .large],
                             selection: typeSize.isAccessibilitySize ? .constant(.large) : $detent)
        .presentationContentInteraction(.scrolls)
        .onAppear { if reviewing && markAsSeen { seen = true } }
    }

    private var releaseHeader: some View {
        GeometryReader { bounds in
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: "HALF CAM   /   " + Self.version)
                        .font(.system(.caption2, design: .monospaced)).tracking(1.2)
                        .foregroundStyle(MarkII.lightGold)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Text(L("这次\n更新了什么"))
                        .font(.title.bold())
                        .minimumScaleFactor(0.78).lineLimit(2)
                        .accessibilityLabel(L("这次更新了什么"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 24)
                .offset(y: 12)
                Image("ReleaseTrio")
                    .resizable().scaledToFit()
                    .frame(width: min(211, bounds.size.width * 0.54))
                    .shadow(color: .black.opacity(0.62), radius: 6, y: 6)
                    .rotationEffect(.degrees(5))
                    .padding(.trailing, -12)
                    .accessibilityHidden(true)
            }
            .frame(height: bounds.size.height)
        }
        .frame(height: 205)
        .background(RadialGradient(colors: [.brown.opacity(0.28), .clear],
                                   center: UnitPoint(x: 0.76, y: 0.44), startRadius: 0, endRadius: 133))
        .clipped()
    }

    private var highlights: some View {
        VStack(alignment: .leading, spacing: 12) {
            if typeSize >= .xxLarge {
                Text(verbatim: "HALF CAM   /   " + Self.version)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(MarkII.lightGold).padding(.top, 24)
                Text(L("这次更新了什么")).font(.title2.bold())
            } else {
                releaseHeader.padding(.horizontal, -24)
            }
            MarkII.line.frame(height: 1)
            feature("cube", L("四目立体冲印"), L("轻点主体，用一张照片做出四个视角的立体动图。"))
            feature("square.on.square", L("MX 双重曝光"), L("拍第二次曝光前，轻点 MX 2/2，叠加查看第一张。"))
            feature("camera", L("机身磨损"), L("常碰的过片轮和快门，会随拍摄慢慢磨亮。"))
            feature("square.grid.3x3", L("整卷接触印样"), L("把整卷照片排在一张印样上，圈出喜欢的画面。"))
        }
        .padding(.horizontal, 24).padding(.bottom, 12)
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("Mark II 功能一览")).font(.title2.bold())
            section(L("装卷与拍摄")) {
                feature("location", L("记录拍摄位置"), L("默认开启，可在机身设置中关闭。允许精确定位后，单格保留拍摄位置。两格都有定位且相距不超过 100 米时，对页保留左格位置。"))
                feature("film", L("选卷与卷尾"), L("滑动卷架看实拍样片，试选相纸。拍满后再过片，有时还能多拍一两格。"))
                feature("square.on.square", L("双曝可以接着拍"), L("试试先拍树影，再叠上天空。正式卷开启 MX 后，两次快门之间不用过片。可以回来续拍，也可以只留第一张。"))
                feature("pencil.line", L("手写卷标"), L("给胶卷写个名字，取件袋上也会留下你的笔迹。"))
                feature("camera", L("用出自己的相机"), L("常碰的过片轮和快门，会随拍摄慢慢磨亮。"))
            }
            section(L("暗房与冲印")) {
                feature("camera.aperture", L("RAW 9 解码"), L("在 iOS 27 或更高版本上，暗房会优先用 RAW 9 解码兼容的 ProRAW 照片，无需额外设置。"))
                feature("square.grid.3x3", L("整卷接触印样"), L("圈选和笔迹会留在这卷印样上。分享时可隐藏笔迹。"))
                feature("cube", L("四目立体冲印"), L("选一张已显影的照片，点选主体，模拟四个视角。可保存为 GIF、短片或四联底片。"))
            }
            section(L("相册与导出")) {
                feature("photo", L("更清晰的导出"), L("成片和对页保留更多细节。接触印样、观片台、取件袋和四目立体也能以更高分辨率导出。"))
                feature("paperclip", L("选片夹"), L("跨卷选取最多 36 张照片。点「整理」后长按拖动排序，再分享整夹或逐张导出。"))
                feature("envelope", L("取件袋"), L("从整卷挑最多三张照片，按点选顺序放进取件袋，连同手写卷标一起分享。"))
                feature("square.and.arrow.up", L("筛选与批量导出"), L("按月份、胶片或相纸找卷。预览时切换带边或净片，整卷导出可跳过已保存的照片。"))
            }
            section(L("备份与迁移")) {
                feature("archivebox", L("单卷归档"), L("把底片、成片和拍摄参数打包，设置密码后保存。恢复时会保留本机已有的同一卷。"))
                feature("icloud", L("全库备份"), L("可导出备份文件，或开启 iCloud 云盘自动备份。连接 Wi-Fi 时可在后台备份，未拍完的双曝也能带走。"))
            }
        }
        .padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 16)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        UpdateSection(title: title, content: content)
    }

    private struct UpdateSection<Content: View>: View {
        let title: String
        let content: () -> Content
        @State private var isExpanded = true

        var body: some View {
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: 18, content: content)
                    .padding(.vertical, 10)
            } label: {
                Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .tint(MarkII.lightGold)
            .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.55) }
        }
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).frame(width: 28)
                .foregroundStyle(MarkII.lightGold).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(MarkII.silver)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// The two adjacent sample negatives are the same stock used for the lesson.
struct GuideIntroduction: View {
    var previewOnly = false
    var returning = false
    var resuming = false
    var begin: () -> Void
    var skip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = 0
    @State private var updates = false
    private static let pair = Array(FilmSamples.urls(for: "kodak_portra_400").prefix(2))

    var body: some View {
        GeometryReader { geo in
            let small = geo.size.height < 720
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: small ? 11 : 17) {
                        HStack {
                            Text(verbatim: "HALF CAM").font(.headline.weight(.black))
                            Text(verbatim: "Mark II").font(.custom("Georgia-BoldItalic", size: 18))
                            Spacer()
                            Text(L("新手教程")).font(HalfType.mono(12)).foregroundStyle(MarkII.lightGold)
                        }
                        proof.frame(maxWidth: min(420, max(180, geo.size.height * 0.48)))
                        VStack(spacing: 9) {
                            Text(returning ? L("重新认识 HALF CAM") : L("拍两次，得到一张照片")).font(.title2.bold())
                            Group {
                                if returning {
                                    Text(L("从装卷到显影，用一卷体验胶片试试新功能。原来的胶卷和拍摄进度都会保留。"))
                                } else {
                                    lessonText(L("先拍**左边**，再拍**右边**。跟着教程冲洗这一对照片，保存到手机相册。"))
                                }
                            }
                                .font(.subheadline).foregroundStyle(MarkII.silver)
                                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }.multilineTextAlignment(.center).frame(maxWidth: 360)
                        Button { updates = true } label: {
                            Label(L("探索 Mark II 新功能"), systemImage: "sparkles")
                                .font(.subheadline.weight(.medium)).foregroundStyle(MarkII.lightGold)
                                .frame(minHeight: 44)
                        }.accessibilityIdentifier("guide.updates")
                    }.padding(.top, 22).padding(.horizontal, 23)
                }.scrollBounceBehavior(.basedOnSize)
                VStack(spacing: 4) {
                    if !returning { UsageConsent(introduction: true, previewOnly: previewOnly) }
                    Text(L("不占每月额度。试拍需要相机权限。"))
                        .font(.footnote).multilineTextAlignment(.center).foregroundStyle(MarkII.silver)
                        .padding(.bottom, 5)
                    Button(action: begin) {
                        Text(resuming ? L("继续引导") : L("开始教学体验")).font(.headline).foregroundStyle(MarkII.ink)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(MarkII.paper, in: RoundedRectangle(cornerRadius: 14))
                    }.accessibilityIdentifier("guide.load")
                    Button(action: skip) {
                        Text(L("直接使用相机")).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                    }.accessibilityIdentifier("guide.skip")
                }.padding(.horizontal, 23).padding(.vertical, 8)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
            .frame(maxWidth: 540).frame(maxWidth: .infinity)
        }
        .foregroundStyle(MarkII.paper).buttonStyle(.plain)
        .background(MarkII.panel.ignoresSafeArea())
        .interactiveDismissDisabled()
        .sheet(isPresented: $updates) { ReleaseNotes(reviewing: true, markAsSeen: !previewOnly) }
        .task(id: reduceMotion) {
            if reduceMotion { revealed = 2; return }
            for n in 1...2 {
                do { try await Task.sleep(for: .milliseconds(n == 1 ? 120 : 480)) } catch { return }
                withAnimation(.easeOut(duration: 0.42)) { revealed = n }
            }
        }
    }

    private var proof: some View {
        let strip = FilmGeometry(count: 2, bordered: true)
        let marks = FilmEdgeMarks(sampleStock: FilmCatalog.recipe(id: "kodak_portra_400"))
        return VStack(spacing: 8) {
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    FilmBorder(marks: marks)
                    ForEach(Array(Self.pair.enumerated()), id: \.offset) { index, url in
                        let box = strip.photo(index, in: proxy.size)
                        if let photo = UIImage(contentsOfFile: url.path) {
                            Image(uiImage: photo).resizable().scaledToFill()
                                .frame(width: box.width, height: box.height).clipped()
                                .saturation(revealed > index ? 1 : 0)
                                .opacity(reduceMotion || revealed > index ? 1 : 0)
                                .position(x: box.midX, y: box.midY)
                        }
                    }
                }
                .shadow(color: .black.opacity(0.45), radius: 6, y: 5)
            }.aspectRatio(strip.aspect, contentMode: .fit)
            Text(Self.pair.compactMap { FilmSamples.contributor(for: $0) }.joined(separator: "  /  "))
                .font(.caption2).foregroundStyle(MarkII.silver)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("第一次拍的画面在左边，第二次在右边。"))
    }
}

private struct UsageCheckmark: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
            Haptics.shared.detent()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 17)).foregroundStyle(configuration.isOn ? MarkII.lightGold : MarkII.silver)
                    .accessibilityHidden(true)
                configuration.label
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

struct UsageConsent: View {
    var introduction = false
    var previewOnly = false
    @State private var previewChoice = true
    @AppStorage(UsageAnalytics.consentKey) private var enabled = false
    @AppStorage(UsageAnalytics.introductionKey) private var initialChoice: Bool?
    private var sharing: Binding<Bool> {
        if previewOnly { return $previewChoice }
        return Binding(get: { introduction ? (initialChoice ?? enabled) : enabled }, set: { value in
            if introduction && initialChoice != nil { initialChoice = value }
            else { UsageAnalytics.shared.consent(value) }
        })
    }
    @State private var showingDetails = false

    var body: some View {
        Group {
            if introduction {
                HStack(spacing: 0) {
                    Toggle(isOn: sharing) {
                        Text(L("帮助改进 HALF CAM"))
                            .font(.footnote.weight(.medium)).foregroundStyle(MarkII.silver)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(UsageCheckmark())
                    .accessibilityHint(L("分享使用数据"))
                    .accessibilityIdentifier("analytics.introduction")
                    Button { showingDetails = true } label: {
                        Image(systemName: "info.circle").font(.system(size: 15))
                            .foregroundStyle(MarkII.lightGold)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(L("隐私与分析"))
                    .accessibilityIdentifier("analytics.details")
                }
            } else {
                Button { showingDetails = true } label: {
                    AboutRow(title: L("隐私与分析"), icon: "hand.raised")
                }.accessibilityIdentifier("analytics.details")
            }
        }
        .sheet(isPresented: $showingDetails) {
            VStack(spacing: 0) {
                SheetHeader(title: L("隐私与分析"), titleLines: 2, close: { showingDetails = false }) { EmptyView() }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Toggle(L("分享使用数据"), isOn: sharing)
                        .toggleStyle(MarkSwitch())
                        .accessibilityIdentifier("analytics.optIn")
                        Text(L("开启后，App 会向第三方服务器发送随机标识、版本号、功能使用情况和购买状态，帮助我们改进使用体验。不包含照片或位置信息。你可以随时在设置中关闭。"))
                            .font(.subheadline).foregroundStyle(MarkII.silver)
                            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4).padding(.bottom, 16)
                        MarkII.line.frame(height: 1)
                        Link(destination: Legal.privacy) {
                            AboutRow(title: L("隐私政策"), icon: "doc.text", external: true)
                        }
                    }
                    .frame(maxWidth: 540)
                    .padding(.horizontal, 22).padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .foregroundStyle(MarkII.paper).buttonStyle(.plain)
            .background { MarkSurface().ignoresSafeArea() }
            .presentationDragIndicator(.hidden)
            .presentationDetents([.medium, .large])
            .preferredColorScheme(.dark)
        }
    }
}
