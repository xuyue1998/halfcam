import SwiftUI

struct StereoLenses: View {
    let active: Int?
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<4) { index in
                ZStack {
                    Circle().fill(MarkII.chrome)
                    Circle().fill(active == index ? MarkII.gold : MarkII.black).padding(1.5)
                    Circle().fill(.white.opacity(0.56)).frame(width: 3, height: 3).offset(x: -2, y: -2)
                }
                .frame(width: 14, height: 14)
                .shadow(color: active == index ? MarkII.gold.opacity(0.65) : .black, radius: 2, y: 1)
            }
        }.accessibilityHidden(true)
    }
}

struct StereoPrinter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    let roll: Roll
    let frame: Frame
    let close: () -> Void
    private enum Panel { case options, membership, papers, saved, failed, permission }
    @State private var panel: Panel?
    @State private var settings = StereoSettings()
    @State private var preview: [CGImage] = []
    @State private var samples: [StereoSettings.Border: CGImage] = [:]
    @State private var raw: [CGImage] = []
    @State private var renderedFocus: CGPoint?
    @State private var renderedStrength = -1
    @State private var progress: StereoProgress = .rendering
    @State private var focusToken = 0
    @State private var depth: StereoDepth?
    @State private var start = StereoModel.installed
    @State private var error = ""
    @State private var request = 0
    @State private var step = 0
    @State private var paused = false
    @State private var saving = false
    @State private var zoomSlot: Int?
    @AppStorage(FeatureOutline.preference) private var featureHints = true
    @AppStorage("halfcam.guide.stereo") private var stereoExplained = false
    @State private var focused = false
    @State private var prepared = false
    @State private var exposed = 0

    private var paid: Bool { model.tier != .free }
    private var printed: Bool { model.stereoPrinted.contains(frame.id) }
    private var left: String { model.paperLeft.map { L("共可用 \($0) 枚") } ?? L("立体冲印不限次") }
    private var strip: Bool { settings.format == .strip }
    private var border: StereoSettings.Border { strip ? .negative : settings.border }
    private var locked: Bool { !paid && settings.requiresMembership }
    private var playing: Bool { active && !paused && !strip && preview.count == 4 && panel == nil }
    private var action: String {
        if locked { return L("会员冲印") }
        if printed { return L("再次保存") }
        if !canPrint { return L("立体相纸已用完") }
        return model.paperLeft == nil ? L("立体冲印") : L("冲印 · 1 枚立体相纸")
    }
    private var active: Bool { phase == .active && !model.showPaywall && !saving }
    private var canPrint: Bool { printed || model.paperLeft != 0 }
    private var lens: Int { StereoMovie.sequence[step] }

    var body: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            VStack(spacing: 0) {
                MarkHeader(title: geo.size.width < 360 ? L("立体") : geo.size.width < 420 ? L("立体冲印") : L("四目立体冲印"), closeTitle: L("对页"), close: close) {
                    Button { model.rolloverMonth(); panel = .membership } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.stack")
                            Text(model.paperLeft.map { String($0) } ?? "∞").monospacedDigit()
                        }
                        .font(.subheadline.weight(.medium))
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .lineLimit(1).minimumScaleFactor(0.70)
                        .foregroundStyle(MarkII.lightGold).frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(L("立体相纸")).accessibilityValue(left)
                    .accessibilityIdentifier("stereo.paper")
                }
                if preview.isEmpty {
                    stage
                } else if layout.wide || (geo.size.width > geo.size.height && geo.size.height < 460) {
                    HStack(spacing: 0) {
                        stage.frame(width: layout.midX)
                        ScrollView {
                            controls.frame(minHeight: max(0, geo.size.height - MarkLayout.header))
                        }.scrollBounceBehavior(.basedOnSize)
                    }
                } else if layout.desk {
                    VStack(spacing: 28) {
                        stage.frame(height: layout.upperPane)
                        ScrollView { controls }.scrollBounceBehavior(.basedOnSize)
                    }
                } else {
                    stage
                    if geo.size.height < 480 {
                        ScrollView { controls }.frame(height: geo.size.height * 0.4)
                    } else {
                        controls
                    }
                }
            }
            .background { MarkSurface(material: .album).ignoresSafeArea() }
            .coveredByModal(panel != nil || zoomSlot != nil)
            .accessibilityAction(.escape) { if panel == nil { close() } }
            .overlay {
                if let slot = zoomSlot, raw.indices.contains(slot) {
                    enlarged(slot)
                } else if let panel { drawer(panel) }
            }
        }
        .buttonStyle(.plain).foregroundStyle(MarkII.paper)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            MarkTool.stereo.markOpened()
            paused = reduceMotion
        }
        .onChange(of: reduceMotion) { _, value in if value { paused = true } }
        .onChange(of: phase) { _, value in if value == .active { model.rolloverMonth() } }
        .onChange(of: model.tier) { _, tier in
            if tier == .free { zoomSlot = nil; settings = StereoSettings(); refresh() }
        }
        .task(id: request) { if start { await prepare() } }
        .task(id: focusToken) {
            if focused {
                stereoExplained = true
                try? await Task.sleep(for: .milliseconds(900))
                if !Task.isCancelled { focused = false }
            }
        }
        .task(id: playing ? StereoMovie.fps(settings.speed) : 0) {
            guard playing else { return }
            let fps = Double(StereoMovie.fps(settings.speed))
            let clock = ContinuousClock()
            let start = clock.now
            let first = step
            var frame = 0
            while !Task.isCancelled {
                do { try await clock.sleep(until: start + .seconds(Double(frame + 1) / fps)) }
                catch { return }
                guard !Task.isCancelled, playing else { return }
                let delta = start.duration(to: clock.now).components
                frame = max(frame + 1, Int((Double(delta.seconds) + Double(delta.attoseconds) / 1e18) * fps))
                step = (first + frame) % StereoMovie.sequence.count
            }
        }
    }

    private var stage: some View {
        VStack(spacing: 8) {
            StereoLenses(active: preview.isEmpty ? (exposed > 0 ? exposed - 1 : nil) : (strip ? nil : lens))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(MarkII.black, in: Capsule())
                .overlay(Capsule().strokeBorder(MarkII.line))
                .frame(maxWidth: 440)
                .overlay(alignment: .leading) {
                    Text(verbatim: "WIGGLE 4").tracking(1.1).accessibilityHidden(true)
                }
                .overlay(alignment: .trailing) { Text(L("第 \(frame.index) 格")) }
                .font(HalfType.mono(12, weight: .semibold)).foregroundStyle(MarkII.gold)
            GeometryReader { geo in
                let geometry = FilmGeometry(count: strip ? 4 : 1, bordered: border != .none)
                let size = geometry.fitted(in: geo.size)
                ZStack {
                    if preview.count == 4 {
                        HStack(spacing: 0) {
                            ForEach(0..<(strip ? 4 : 1), id: \.self) { slot in
                                Image(decorative: preview[strip ? slot : lens], scale: 1).resizable()
                            }
                        }
                        .overlay {
                            if focused {
                                ForEach(0..<geometry.count, id: \.self) { slot in
                                    let box = border.photo(slot, geometry: geometry, size: size)
                                    let side = min(38, box.width * 0.23)
                                    Rectangle().stroke(MarkII.lightGold, lineWidth: 1.5)
                                        .frame(width: side, height: side).shadow(radius: 1)
                                        .position(x: box.minX + settings.focus.x * box.width,
                                                  y: box.minY + settings.focus.y * box.height)
                                }
                            }
                        }
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .overlay(Rectangle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.8), radius: 10, y: 5)
                        .contentShape(Rectangle())
                        .onTapGesture { point in
                            for slot in 0..<geometry.count {
                                let box = border.photo(slot, geometry: geometry, size: size)
                                if box.contains(point) {
                                    focus(point, in: box)
                                    break
                                }
                            }
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(L("取景对焦"))
                        .accessibilityAction { settings.focus = CGPoint(x: 0.5, y: 0.5); refresh() }
                    } else {
                        FrameStill(roll: roll, frame: frame, kind: .display)
                            .frame(width: size.width, height: size.height).clipped().opacity(0.4)
                        ScrollView {
                            preparation.frame(maxWidth: 320)
                                .frame(maxWidth: .infinity, minHeight: geo.size.height)
                        }.scrollBounceBehavior(.basedOnSize)
                    }
                }.frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(EllipticalGradient(colors: [MarkII.gold.opacity(0.11), .clear],
                                       startRadiusFraction: 0.1, endRadiusFraction: 0.66))
    }

    private func focus(_ point: CGPoint, in box: CGRect) {
        guard box.contains(point), box.width > 0, box.height > 0 else { return }
        settings.focus = CGPoint(x: (point.x - box.minX) / box.width, y: (point.y - box.minY) / box.height)
        zoomSlot = nil
        focused = true
        focusToken += 1
        Haptics.shared.focus()
        refresh()
    }

    // Use the unbordered view so every visible pixel maps to the focus plane.
    private func enlarged(_ slot: Int) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(L("取景对焦")).font(.headline)
                Spacer()
                Button { zoomSlot = nil } label: {
                    MarkAction(L("取消"), primary: false, height: 44).frame(width: 90)
                }.accessibilityIdentifier("stereo.zoom.cancel")
            }
            GeometryReader { geo in
                let size = FilmGeometry(count: 1, bordered: false).fitted(in: geo.size)
                Image(decorative: raw[slot], scale: 1).resizable()
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { focus($0, in: CGRect(origin: .zero, size: size)) }
                    .accessibilityElement(children: .ignore).accessibilityLabel(L("取景对焦"))
                    .accessibilityAction {
                        focus(CGPoint(x: size.width / 2, y: size.height / 2), in: CGRect(origin: .zero, size: size))
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            Text(L("轻点照片固定主体，预览不消耗立体相纸。"))
                .font(.system(size: 12)).foregroundStyle(MarkII.silver)
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { index in
                    Button { zoomSlot = index; Haptics.shared.detent() } label: {
                        MarkAction("0" + String(index + 1), primary: index == slot, height: 44)
                    }.accessibilityAddTraits(index == slot ? .isSelected : [])
                }
            }.frame(maxWidth: 360)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background { MarkSurface(material: .album).ignoresSafeArea() }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { zoomSlot = nil }
    }

    private var preparation: some View {
        VStack(spacing: 14) {
            if !start || !error.isEmpty {
                Text(error.isEmpty ? L("首次使用需从 Apple 下载约 46 MB 的深度模型。照片仅在本机处理。") : error)
                    .font(.system(size: 14)).lineSpacing(4).foregroundStyle(MarkII.silver)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    error = ""
                    progress = StereoModel.installed ? .rendering : .downloading(0)
                    start = true
                    refresh()
                } label: {
                    MarkAction(error.isEmpty ? L("下载模型") : L("重试"))
                }.accessibilityIdentifier("stereo.download")
            } else if case let .downloading(bytes) = progress {
                let fraction = Double(bytes) / Double(StereoModel.archiveSize)
                HStack {
                    Text(L("正在下载模型")).drawerHeading()
                    Spacer()
                    Text(verbatim: String(Int(fraction * 100)) + "%")
                        .font(HalfType.mono(16, weight: .bold)).foregroundStyle(MarkII.lightGold)
                }
                ProgressView(value: fraction).tint(MarkII.gold).accessibilityLabel(L("正在下载模型"))
                Text(verbatim: String(format: "%.1f / %.1f MB", Double(bytes) / 1e6, Double(StereoModel.archiveSize) / 1e6))
                    .font(HalfType.mono(13, weight: .regular)).foregroundStyle(MarkII.silver)
                Button {
                    start = false
                    refresh()
                } label: { MarkAction(L("取消"), primary: false) }
                .accessibilityIdentifier("stereo.cancelDownload")
            } else {
                ProgressView(progress == .verifying ? L("正在校验模型") :
                             progress == .compiling ? L("正在编译模型") : L("正在生成四个视角"))
                    .tint(MarkII.paper)
            }
        }
        .frame(maxWidth: .infinity)
        .drawerSurface()
    }

    private func title(_ style: StereoSettings.Border) -> String {
        switch style {
        case .none: L("净片")
        case .negative: L("胶片原边")
        case .paper: L("象牙明信片")
        case .instant: L("即时相纸")
        case .lenticular: L("光栅立体")
        case .silver: L("银盐典藏")
        case .cyanotype: L("蓝印相纸")
        }
    }

    private var frames: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                frameSamples
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onAppear { proxy.scrollTo(settings.border, anchor: .center) }
            .onChange(of: settings.border) { _, next in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    proxy.scrollTo(next, anchor: .center)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(3).background(MarkII.black, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("片框")).accessibilityIdentifier("stereo.frames")
        .task {
            guard samples.isEmpty, let source = raw.first else { return }
            let marks = FilmEdgeMarks(roll: roll, frames: [frame])
            if let result = try? await StereoEngine.shared.paperSamples(source, marks: marks), !Task.isCancelled {
                samples = result
            }
        }
    }

    private var frameSamples: some View {
        HStack(spacing: 6) {
            ForEach(StereoSettings.Border.selectable, id: \.self) { style in
                let chosen = settings.border == style
                Button {
                    guard !chosen else { return }
                    settings.border = style
                    Haptics.shared.detent()
                    refresh()
                } label: {
                    VStack(spacing: 3) {
                        if let thumbnail = samples[style] ?? raw.first {
                            Image(decorative: thumbnail, scale: 1)
                                .resizable().scaledToFit().frame(width: 66, height: 39)
                                .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                        }
                        Text(title(style))
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(chosen ? MarkII.lightGold : MarkII.silver)
                    .padding(.horizontal, 8).frame(minWidth: 86, minHeight: 66)
                    .background(chosen ? MarkII.gold.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        if chosen { RoundedRectangle(cornerRadius: 7).strokeBorder(MarkII.gold.opacity(0.72)) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if !paid && style.premium {
                            Image(systemName: "lock.fill").font(.system(size: 9))
                                .foregroundStyle(MarkII.silver).padding(3)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .id(style)
                .accessibilityValue(!paid && style.premium ? L("会员冲印") : "")
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("stereo.border." + String(describing: style))
            }
        }
    }

    private var formatMenu: some View {
        Menu {
            ForEach(StereoFormat.allCases, id: \.self) { format in
                Button {
                    guard format != settings.format else { return }
                    if format == .live && !paid { panel = .membership; return }
                    let before = border
                    settings.format = format
                    if before != border { refresh() }
                    Haptics.shared.tick()
                } label: {
                    if format == settings.format { Label(format.title, systemImage: "checkmark") }
                    else if format == .live && !paid { Label(format.title, systemImage: "lock.fill") }
                    else { Text(format.title) }
                }.accessibilityIdentifier("stereo." + format.rawValue)
            }
        } label: {
            HStack(spacing: 6) {
                Text(settings.format.title)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.73)
            .padding(.horizontal, 10).frame(minWidth: 110, minHeight: 48)
            .background(MarkII.panel, in: RoundedRectangle(cornerRadius: 9))
        }.accessibilityLabel(L("导出格式")).accessibilityValue(settings.format.title)
        .accessibilityIdentifier("stereo.format")
    }

    private var focusHint: String {
        featureHints && !stereoExplained
            ? L("轻点主体，看看背景如何摇摆。预览不消耗立体相纸。")
            : L("轻点照片固定主体，预览不消耗立体相纸。")
    }

    private var controls: some View {
        VStack(spacing: 8) {
            Text(strip ? L("四联底片将四个模拟视角保存为一张静态照片。") :
                 (locked && border.premium ? L("可免费预览，保存此片框需会员。") : focusHint))
                .font(.system(size: 12)).foregroundStyle(locked ? MarkII.lightGold : MarkII.silver)
                .multilineTextAlignment(.center)
            if !strip { frames }
            motionControls
            MarkII.line.frame(height: 0.5)
            HStack(spacing: 10) {
                formatMenu
                Button {
                    model.rolloverMonth()
                    if locked && border.premium {
                        panel = .papers
                    } else {
                        panel = canPrint && !locked ? .options : .membership
                    }
                    Haptics.shared.latch()
                } label: { MarkAction(action) }
                .disabled(!prepared).opacity(prepared ? 1 : 0.45).accessibilityIdentifier("stereo.print")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 500).frame(maxWidth: .infinity)
        .background { MarkSurface(material: .metal).ignoresSafeArea(edges: .bottom) }
    }

    private var motionControls: some View {
        HStack(spacing: 6) {
            dial(L("幅度"), value: [L("弱"), L("标准"), L("强")], key: \.strength)
            if strip {
                Button { zoomSlot = 1; Haptics.shared.tick() } label: {
                    Label(L("放大单格"), systemImage: "plus.magnifyingglass")
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(MarkII.panel, in: RoundedRectangle(cornerRadius: 9))
                }.disabled(!prepared || raw.count != 4).accessibilityIdentifier("stereo.zoom")
            } else {
                Button { Haptics.shared.tick(); paused.toggle() } label: {
                    MarkKnob(symbol: paused ? "play.fill" : "pause.fill")
                }.accessibilityLabel(paused ? L("播放") : L("暂停"))
                dial(L("转速"), value: ["4 fps", "6 fps", "8 fps"], key: \.speed)
            }
        }
    }

    private func dial(_ name: String, value: [String], key: WritableKeyPath<StereoSettings, Int>) -> some View {
        let i = settings[keyPath: key]
        func apply(_ n: Int) {
            guard paid else { panel = .membership; return }
            let next = min(2, max(0, n))
            guard settings[keyPath: key] != next else { return }
            settings[keyPath: key] = next
            Haptics.shared.dialStep(zero: next == 1)
            if key == \.strength { refresh() }
        }
        return HStack(spacing: 0) {
            MarkKnob(symbol: paid ? "line.diagonal" : "lock.fill")
                .rotationEffect(.degrees(paid ? Double(i - 1) * 48 : 0))
                .accessibilityHidden(true).allowsHitTesting(false)
            MarkDial(title: name, value: value[i], index: i, fixed: !paid, pointsPerStep: 22,
                     height: 46, accessibilityStep: 1, tap: { apply((i + 1) % 3) }, adjust: apply)
        }
        .background(MarkII.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) {
            Button { apply((i + 1) % 3) } label: { Color.clear.frame(width: 44, height: 46).contentShape(Rectangle()) }
                .accessibilityHidden(true)
        }
    }

    private func drawer(_ current: Panel) -> some View {
        MarkDrawer(busy: saving, cancel: { panel = nil }) {
            VStack(alignment: .leading, spacing: 10) {
                switch current {
                case .options:
                    Text(L("立体冲印")).drawerHeading()
                    HStack {
                        Text(settings.format.title)
                        Spacer()
                        Text(title(border)).foregroundStyle(MarkII.silver)
                    }
                    MarkII.line.frame(height: 1)
                    VStack(alignment: .leading, spacing: 4) {
                        if printed {
                            Text(L("这格已冲印，换格式再存也不消耗立体相纸。"))
                        } else {
                            if model.paperLeft != nil { Text(L("首次保存成功后消耗 1 枚立体相纸。")) }
                            Text(left).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }.foregroundStyle(MarkII.lightGold)
                case .papers:
                    Text(L("会员专属片框")).drawerHeading()
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(StereoSettings.Border.papers, id: \.self) { style in
                            VStack(spacing: 6) {
                                if let sample = samples[style] {
                                    Image(decorative: sample, scale: 1).resizable().scaledToFit()
                                        .frame(maxWidth: .infinity, maxHeight: 148)
                                        .shadow(color: .black.opacity(0.45), radius: 4, y: 3)
                                }
                                Text(title(style)).font(.subheadline.bold()).foregroundStyle(MarkII.lightGold)
                                    .lineLimit(1).minimumScaleFactor(0.72)
                            }.frame(maxWidth: .infinity)
                        }
                    }
                    MarkII.line.frame(height: 1)
                    Text(L("会员可调节幅度和转速，使用专属片框，导出实况照片。"))
                case .membership:
                    Text(canPrint ? L("立体相纸") : L("本月立体相纸已用完")).drawerHeading()
                    if let limit = AppConst.paperLimit(model.tier) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("每月立体相纸 \(limit) 枚"))
                            Text(left).lineLimit(1).minimumScaleFactor(0.8)
                        }.foregroundStyle(MarkII.gold)
                    } else { Text(left).foregroundStyle(MarkII.gold) }
                    Text(L("每月初补充立体相纸。已冲印的单格可免费再次保存。"))
                    Text(L("会员可调节幅度和转速，使用专属片框，导出实况照片。"))
                case .saved:
                    Text(L("已倒进系统相册")).drawerHeading()
                    Text(model.paperDebitPending ? L("相纸余额暂时无法保存，请稍后重试。") : left)
                case .failed:
                    Text(L("倒出失败")).drawerHeading()
                    if model.paperDebitPending { Text(L("相纸余额暂时无法保存，请稍后重试。")) }
                case .permission: Text(L("没有相册权限")).drawerHeading()
                }
            }.font(.system(size: 14))
        } actions: {
            HStack {
                Button { panel = nil } label: {
                    MarkAction(current == .options ? L("取消") : current == .saved ? L("完成") : L("合上"), primary: false)
                }
                if current == .options {
                    Button { saving = true; Task { await save() } } label: {
                        MarkAction(saving ? L("正在保存") : L("保存"))
                    }.disabled(!prepared || saving).accessibilityIdentifier("stereo.save")
                } else if (current == .membership || current == .papers) && model.tier != .lifetime {
                    Button { panel = nil; model.openMembership(stereo: true) } label: { MarkAction(L("立体相纸与会员")) }
                } else if current == .permission {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: { MarkAction(L("前往设置")) }
                }
            }
        }
    }

    private func refresh() { prepared = false; request += 1 }

    private func prepare() async {
        error = ""
        do {
            guard let url = model.exportJPEGURL(roll: roll, frame: frame), PhotoExport.hasJPEGEndMarker(url) else { throw StereoError.image }
            if depth == nil {
                let generation = request
                try await StereoModel.install { update in
                    Task { @MainActor in
                        guard generation == request, start, depth == nil, error.isEmpty else { return }
                        if case let .downloading(bytes) = update {
                            guard case let .downloading(old) = progress, bytes >= old else { return }
                        }
                        progress = update
                    }
                }
                progress = .rendering
                try Task.checkCancellation()
                let map = try await StereoEngine.shared.prepare(source: url)
                try Task.checkCancellation()
                depth = map
            }
            guard let depth else { return }
            if raw.isEmpty || renderedFocus != settings.focus || renderedStrength != settings.strength {
                let input = settings
                let result = try await StereoEngine.shared.render(url, depth: depth, focus: input.focus,
                                                                   strength: input.strength, width: 720)
                try Task.checkCancellation()
                raw = result
                renderedFocus = input.focus
                renderedStrength = input.strength
            }
            let firstPreview = preview.isEmpty
            if firstPreview && !reduceMotion {
                for i in 1...4 {
                    try Task.checkCancellation()
                    exposed = i
                    if active && !reduceMotion {
                        Haptics.shared.stereoExposure(i)
                        Soundboard.shared.play("dial")
                    }
                    try await Task.sleep(for: .milliseconds(85))
                }
            }
            let marks = FilmEdgeMarks(roll: roll, frames: [frame])
            if border != .none {
                let ready = try await StereoEngine.shared.addBorders(raw, marks: marks, style: border)
                try Task.checkCancellation()
                preview = ready
            } else { preview = raw }
            prepared = true
            if firstPreview && active && !reduceMotion { Haptics.shared.pair() }
        } catch {
            guard !Task.isCancelled else { return }
            preview = []
            if case StereoError.model = error {
                try? FileManager.default.removeItem(at: StereoModel.location)
                start = false
            }
            if case StereoError.image = error { self.error = L("图像加载失败"); return }
            self.error = StereoModel.installed ? L("图像加载失败") : L("模型未就绪，请联网重试。")
        }
    }

    private func save() async {
        defer { saving = false }
        guard let depth, prepared else {
            Haptics.shared.failure()
            panel = .failed
            return
        }
        if !reduceMotion { Haptics.shared.latch() }
        do {
            try await model.printStereo(roll: roll, frame: frame, depth: depth, settings: settings)
            Soundboard.shared.play("eject")
            if reduceMotion { Haptics.shared.pair() } else { Haptics.shared.ejectPrint() }
            panel = .saved
        } catch StereoError.permission { Haptics.shared.failure(); panel = .permission }
        catch { Haptics.shared.failure(); panel = .failed }
    }
}
