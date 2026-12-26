import SwiftUI

// Only offer the outline once. If navigation interrupts the delay, try again
// when the control is actually visible. Never intercept a camera gesture.
struct FeatureOutline: View {
    static let preference = "halfcam.guide.featureHints"
    @AppStorage(Self.preference) private var enabled = true
    @AppStorage private var seen: Bool
    @Environment(\.scenePhase) private var phase
    @State private var lit = false
    let eligible: Bool
    let radius: CGFloat

    init(_ key: String, eligible: Bool, radius: CGFloat = 9) {
        _seen = AppStorage(wrappedValue: false, "halfcam.guide.outline." + key)
        self.eligible = eligible
        self.radius = radius
    }

    var body: some View {
        let active = enabled && eligible && phase == .active
        Color.clear.overlay {
            if active && lit { TutorialOutline(radius: radius) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: active) {
            lit = false
            guard active, !seen else { return }
            do {
                try await Task.sleep(for: .milliseconds(650))
                seen = true
                lit = true
                try await Task.sleep(for: .seconds(3))
                lit = false
            } catch { return }
        }
    }
}

struct FieldGuide: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage(FeatureOutline.preference) private var enabled = true
    @AppStorage("halfcam.guide.read") private var read = 0
    @State private var open: Lesson?
    @State private var demoSpeed = 1
    @State private var demoView = 0

    private enum Lesson: Int, CaseIterable {
        case roll = 1, flash, manual, mx, sheet, clip, stereo

        var title: String {
            switch self {
            case .roll: L("第一卷胶片")
            case .flash: L("闪光灯")
            case .manual: L("手动曝光")
            case .mx: L("MX 双重曝光")
            case .sheet: L("整卷接触印样")
            case .clip: L("选片夹")
            case .stereo: L("四目立体冲印")
            }
        }

        var steps: [String] {
            switch self {
            case .roll:
                [L("装入胶卷，顺时针过片，再按红色快门。左右两格各拍一次。"),
                 L("拍完后顺时针倒片，进入暗房冲洗，再到相册导出对页。")]
            case .flash:
                [L("轻点机身上的闪光灯。灯亮后，按快门时会为近处的主体补光。"),
                 L("再点一次关闭闪光灯。")]
            case .manual:
                [L("点 A/M 切到 M。点「快门」，左右滑动刻度，选一个速度。慢快门能留下运动轨迹。"),
                 L("ISO 越高，画面通常越亮。用 EV 调整明暗，点「对焦」调节清晰的位置。"),
                 L("点参数里的 A 恢复该项自动。拨杆切回 A，退出手动模式。")]
            case .mx:
                [L("过片后点 MX，先拍一个轮廓清晰的主体。"),
                 L("不用过片。点 MX 2/2 查看首曝参考，再拍天空或树叶。两次曝光会叠在同一格。"),
                 L("想留下第一张？再点机身上的 MX，选「只留第一张」。")]
            case .sheet:
                [L("在相册的胶卷菜单中打开「整卷接触印样」。轻点照片圈选，再点一次取消。"),
                 L("用红蜡笔批注，再点蜡笔结束。批注随卷保存，不会改变原照片。"),
                 L("点「将圈选加入选片夹」，把喜欢的照片放在一起。")]
            case .clip:
                [L("在相册长按照片，选「加入选片夹」。点相册顶部的选片夹，可以跨卷继续选片。"),
                 L("点「整理」后长按拖动排序。移出照片不会删除原片。"),
                 L("可以逐张导出，也可以分享整夹。")]
            case .stereo:
                [L("在对页上选中一张照片，点「四目立体冲印」。前后景分明的照片效果更明显。"),
                 L("轻点主体让它保持稳定，看背景在四个模拟视角间摇摆。预览不消耗立体相纸。"),
                 L("选择 GIF、短片或静态四联底片。相纸有限时，同一格只有首次保存成功才用一枚相纸。")]
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Lesson.allCases, id: \.self) { lesson in
                if lesson == .flash || lesson == .sheet {
                    Text(lesson == .flash ? L("拍摄技巧") : L("暗房与选片"))
                        .drawerHeading().foregroundStyle(MarkII.lightGold).padding(.top, 22).padding(.bottom, 6)
                }
                let expanded = open == lesson
                let bit = 1 << lesson.rawValue
                Button {
                    Haptics.shared.tick()
                    withAnimation(reduced ? nil : HalfMotion.optical) { open = expanded ? nil : lesson }
                    read |= bit
                } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: "0" + String(lesson.rawValue)).font(HalfType.mono(13, weight: .medium))
                            .foregroundStyle(MarkII.lightGold)
                        Text(lesson.title).multilineTextAlignment(.leading)
                        Spacer()
                        if read & bit != 0 {
                            Image(systemName: "checkmark").foregroundStyle(MarkII.lightGold).accessibilityHidden(true)
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(MarkII.silver)
                    }.font(.subheadline.weight(.medium)).frame(minHeight: 52).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("handbook.\(lesson.rawValue)")
                .accessibilityAddTraits(expanded ? .isSelected : [])
                if expanded {
                    illustration(lesson).accessibilityHidden(lesson != .manual)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(lesson.steps.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(verbatim: String(index + 1)).font(HalfType.mono(12, weight: .bold)).foregroundStyle(MarkII.lightGold)
                                Text(line).font(.footnote).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if lesson == .manual && model.camera.hasVariableAperture && !model.camera.apertureStops.isEmpty {
                            Text(L("点「光圈」调节进光量。")).font(.footnote)
                        }
                        if lesson == .roll {
                            Button { model.startOrResumeGuide() } label: {
                                MarkAction(model.guidePaused || model.guideRollID != nil ? L("继续引导") : L("开始教学体验"))
                            }.disabled(!model.canStartGuide)
                        }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(MarkII.lightGold.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarkII.lightGold.opacity(0.17)))
                    .padding(.bottom, 12)
                }
                MarkII.line.frame(height: 0.5)
            }
            Toggle(L("进阶操作提示"), isOn: $enabled).font(.subheadline).tint(MarkII.gold)
                .padding(.vertical, 16).accessibilityIdentifier("handbook.hints")
        }.foregroundStyle(MarkII.paper)
    }

    @ViewBuilder private func illustration(_ lesson: Lesson) -> some View {
        if lesson != .roll {
            HStack(spacing: 10) {
                switch lesson {
                case .flash:
                    CameraLamp(lit: false)
                    Image(systemName: "arrow.right")
                    CameraLamp(lit: true)
                case .manual:
                    ModeLever(finish: model.bodyHistory.finish(model.tier, .mode), manual: true)
                        .accessibilityHidden(true)
                    HStack(spacing: 0) {
                        ForEach(0..<4) { index in
                            let label = ["A", "1/30", "1/60", "1/125"][index]
                            Button {
                                withAnimation(reduced ? nil : HalfMotion.optical) { demoSpeed = index }
                            } label: {
                                Text(verbatim: label)
                                    .foregroundStyle(index == demoSpeed ? MarkII.ink : MarkII.silver)
                                    .frame(maxWidth: .infinity, minHeight: 32)
                                    .background(index == demoSpeed ? MarkII.lightGold : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(index == demoSpeed ? .isSelected : [])
                        }
                    }.font(HalfType.mono(12, weight: .medium)).minimumScaleFactor(0.75)
                    .task {
                        guard !reduced, demoSpeed == 1 else { return }
                        try? await Task.sleep(for: .milliseconds(950))
                        guard !Task.isCancelled, demoSpeed == 1 else { return }
                        withAnimation(HalfMotion.optical) { demoSpeed = 2 }
                    }
                case .mx:
                    silhouette
                    Image(systemName: "plus")
                    sample(2)
                    Image(systemName: "equal")
                    sample(2).mask { tree }.background(MarkII.paper)
                case .sheet, .clip:
                    ForEach(0..<3) { index in
                        if lesson == .sheet || index != 1 {
                            sample(index).padding(3).background(lesson == .sheet ? MarkII.black : MarkII.paper)
                                .overlay {
                                    if lesson == .sheet && index != 1 {
                                        Ellipse().stroke(.red, lineWidth: 2).rotationEffect(.degrees(-12))
                                    }
                                }
                        }
                    }
                case .stereo:
                    VStack(spacing: 6) {
                        sample(2).scaleEffect(1.25)
                            .offset(x: reduced ? 0 : CGFloat(demoView) * 6 - 9)
                            .clipped().overlay { tree.foregroundStyle(MarkII.ink) }
                        StereoLenses(active: demoView)
                    }.task(id: reduced) {
                        guard !reduced else { return }
                        for index in StereoMovie.sequence + StereoMovie.sequence {
                            demoView = index
                            try? await Task.sleep(for: .milliseconds(220))
                            guard !Task.isCancelled else { return }
                        }
                    }
                case .roll: EmptyView()
                }
            }.frame(maxWidth: .infinity).padding(.bottom, 14)
        }
    }

    private var tree: some View {
        Image(systemName: "tree.fill").resizable().scaledToFit().padding(7)
    }

    private var silhouette: some View {
        tree.foregroundStyle(MarkII.ink).frame(maxWidth: 88).frame(height: 78).background(MarkII.paper)
    }

    // Reuse the bundled sample roll. The manual never reads the user's album
    // or starts the stereo model, and repeated preview steps share the images.
    private static let samples: [UIImage?] = (1...3).map { index in
        Bundle.main.url(forResource: "0\(index)", withExtension: "jpg", subdirectory: "samples/fujifilm_velvia_100")
            .flatMap { UIImage(contentsOfFile: $0.path) }
    }

    private func sample(_ index: Int) -> some View {
        Color.clear.frame(maxWidth: 88).frame(height: 78)
            .overlay {
                if let image = Self.samples[index] { Image(uiImage: image).resizable().scaledToFill() }
            }.clipped()
    }
}
