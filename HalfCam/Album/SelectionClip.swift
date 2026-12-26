import SwiftUI

struct ClipKey: Codable, Hashable {
    let roll: UUID
    let frame: UUID
}

struct ClipPhoto: Identifiable {
    let roll: Roll
    let slot: Int
    var frame: Frame { roll.frames[slot] }
    var id: ClipKey { ClipKey(roll: roll.id, frame: frame.id) }
    var item: AlbumMonth.Item { .init(id: frame.id, rollID: roll.id, slot: slot, date: frame.shotAt) }
}

// Only references are stored. Resolving against the live archive also picks up renames and export state.
@Observable final class SelectionClip {
    static let limit = 36
    // Only oversized selections saved by older versions need a second carrier.
    static func carrierRanges(count: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: limit).map { $0..<min(count, $0 + limit) }
    }

    var remaining: Int { max(0, Self.limit - keys.count) }

    private let defaults: UserDefaults
    private static let key = "halfcam.album.clip.v1"
    private(set) var keys: [ClipKey] {
        didSet {
            if keys != oldValue { defaults.set(try? JSONEncoder().encode(keys), forKey: Self.key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([ClipKey].self, from: $0) } ?? []
        var seen = Set<ClipKey>()
        keys = stored.filter { seen.insert($0).inserted }
    }

    func resolve(_ rolls: [Roll]) -> [ClipPhoto] {
        guard !keys.isEmpty else { return [] }
        let wanted = Set(keys.map(\.roll))
        let targets = Set(keys)
        var photos = [ClipKey: ClipPhoto](minimumCapacity: keys.count)
        for roll in rolls where wanted.contains(roll.id) {
            for slot in roll.frames.indices {
                let key = ClipKey(roll: roll.id, frame: roll.frames[slot].id)
                if targets.contains(key) { photos[key] = ClipPhoto(roll: roll, slot: slot) }
            }
        }
        return keys.compactMap { photos[$0] }
    }

    // Keep old, oversized selections intact. New batches are all-or-nothing
    // so a pair or a circled selection is never silently split.
    @discardableResult func add(_ entries: [ClipKey]) -> Bool {
        var seen = Set(keys)
        let fresh = entries.filter { seen.insert($0).inserted }
        guard fresh.count <= remaining else { return false }
        if !fresh.isEmpty { keys += fresh }
        return true
    }

    @discardableResult func toggle(_ key: ClipKey) -> Bool {
        guard let i = keys.firstIndex(of: key) else { return add([key]) }
        keys.remove(at: i)
        return true
    }

    func replace(_ entries: [ClipKey]) { keys = entries }

    func move(_ source: ClipKey, to destination: ClipKey) {
        guard let i = keys.firstIndex(of: source), let j = keys.firstIndex(of: destination), i != j else { return }
        var next = keys
        next.insert(next.remove(at: i), at: j)
        keys = next
    }
}

struct ClipMenu: View {
    @Environment(SelectionClip.self) private var clip
    let roll: Roll
    let frames: [Frame]

    var body: some View {
        if clip.remaining == 0 {
            Text(L("选片夹已满") + " · " + L("\(SelectionClip.limit) 张"))
        }
        ForEach(frames) { frame in
            let key = ClipKey(roll: roll.id, frame: frame.id)
            let inside = clip.keys.contains(key)
            Button {
                if clip.toggle(key) { Haptics.shared.latch() }
            } label: {
                Label((inside ? L("移出选片夹") : L("加入选片夹")) + " · " + L("第 \(frame.index) 格"),
                      systemImage: inside ? "minus.circle" : "paperclip")
            }.disabled(!inside && clip.remaining == 0)
        }
        if frames.count == 2 && clip.remaining >= 2 {
            let keys = frames.map { ClipKey(roll: roll.id, frame: $0.id) }
            if !keys.contains(where: clip.keys.contains) {
                Button(L("两格都夹入")) { if clip.add(keys) { Haptics.shared.latch() } }
            }
        }
    }
}

// The stock carries the shadow. Keep the ink on a separate, unfiltered layer.
private struct ClipStock: View {
    var selected = false
    var radius: CGFloat = 2

    var body: some View {
        let card = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let tint = selected ? MarkII.lightGold : MarkII.paper
        card.fill(tint)
            .overlay {
                card.fill(LinearGradient(colors: [.white.opacity(0.22), .clear, MarkII.ink.opacity(0.085)],
                                         startPoint: .top, endPoint: .bottom))
                card.strokeBorder(LinearGradient(colors: [.white.opacity(0.8), .clear, MarkII.ink.opacity(0.32)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 0.65)
            }
            .shadow(color: .black.opacity(0.36), radius: 1, y: 1)
    }
}

private struct ClipNumber: View {
    let number: Int
    var selected = false

    var body: some View {
        HStack(spacing: 3) {
            if selected {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
            }
            Text(MarkII.number(number)).font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(MarkII.ink)
        .padding(.horizontal, 5).frame(height: 22)
        .background { ClipStock(selected: selected, radius: 1.5) }
    }
}

private struct ClipCapacity: View {
    let count: Int

    var body: some View {
        HStack(spacing: 4) {
            Text(MarkII.number(count))
            Text("/").opacity(0.48)
            Text(String(SelectionClip.limit)).opacity(0.74)
        }
        .font(.system(size: 13, weight: .semibold, design: .monospaced))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count)/\(SelectionClip.limit)")
    }
}

private struct ClipCountLabel: View {
    let count: Int

    var body: some View {
        Text(L("\(count) 张")).font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(MarkII.ink).lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 9).frame(minHeight: 24)
            .background { ClipStock() }
    }
}

struct ClipRail: View {
    let count: Int
    let photos: [ClipPhoto]
    let canHint: Bool
    let open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    Text(L("已显影")).foregroundStyle(MarkII.lightGold)
                    Text(L("\(count) 卷"))
                }.fixedSize()
                Text(L("\(count) 卷")).minimumScaleFactor(0.65)
            }
            .layoutPriority(1).accessibilityIdentifier("album.rollCount")
            Spacer(minLength: 0)
            if let photo = photos.last {
                Button(action: open) {
                    ViewThatFits(in: .horizontal) {
                        tag(photo, full: true)
                        tag(photo, full: false)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .overlay { FeatureOutline("clip", eligible: canHint) }
                .buttonStyle(.plain).accessibilityLabel(L("选片夹"))
                .accessibilityValue(String(photos.count)).accessibilityIdentifier("clip.open")
            }
        }
        .lineLimit(1).font(.system(size: 13, weight: .semibold)).foregroundStyle(MarkII.silver)
        .frame(height: photos.isEmpty ? 31 : 44).padding(.horizontal, 18).frame(maxWidth: 560)
    }

    private func tag(_ photo: ClipPhoto, full: Bool) -> some View {
        HStack(spacing: 8) {
            if full {
                Text(L("选片夹")).font(.footnote.weight(.semibold)).tracking(0.3)
                Rectangle().fill(MarkII.ink.opacity(0.24)).frame(width: 0.65, height: 14)
            }
            Text(MarkII.number(photos.count)).font(.system(size: 14, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(MarkII.ink)
        .padding(.leading, full ? 28 : 14).padding(.trailing, 9)
        .frame(minHeight: 27)
        .background { ClipStock() }
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                if full {
                    FrameStill(roll: photo.roll, frame: photo.frame, kind: .preview)
                        .frame(width: 18, height: 23).clipped()
                        .padding(2).padding(.bottom, 2).background(MarkII.paper)
                        .rotationEffect(.degrees(-6))
                        .shadow(color: .black.opacity(0.42), radius: 1, y: 1)
                }
                Capsule().stroke(LinearGradient(colors: [MarkII.silver, .white, .gray, MarkII.silver],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
                    .frame(width: 17, height: 8).offset(x: -13)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(LinearGradient(colors: [.black, Color(white: 0.34), Color(white: 0.14), .black],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: 10, height: 16).offset(x: -2)
                    .shadow(color: .black.opacity(0.4), radius: 0.7, y: 1)
            }
            .accessibilityHidden(true)
        }
        .padding(.leading, 15).fixedSize()
    }
}

struct ClipDesk: View {
    @Environment(SelectionClip.self) private var clip
    @Environment(AppModel.self) private var model
    let photos: [ClipPhoto]
    let close: () -> Void
    let pick: () -> Void
    let preview: (ClipPhoto) -> Void
    @AppStorage(FeatureOutline.preference) private var featureHints = true
    @AppStorage("halfcam.guide.clip") private var clipExplained = false
    @State private var organizing = false
    @State private var clearing = false
    @State private var output = false
    @State private var singles = false
    @State private var inspecting = false
    var body: some View {
        VStack(spacing: 0) {
            MarkHeader(title: L("选片夹"), closeTitle: L("返回"), closeID: "clip.close", close: close) {
                Button { inspecting = false; organizing.toggle() } label: {
                    Text(organizing ? L("完成") : L("整理")).font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarkII.lightGold).frame(minWidth: 44, minHeight: 44)
                }.accessibilityIdentifier("clip.organize").disabled(photos.isEmpty && !organizing)
            }
            if featureHints && !clipExplained && !photos.isEmpty && !organizing && !inspecting {
                AlbumTip(text: L("可以跨卷选片。点「整理」后长按拖动排序，移出不会删除原片。"),
                         id: "album.coach.clip") { clipExplained = true }
                    .onDisappear { clipExplained = true }
            }
            if organizing {
                HStack {
                    Text(L("长按拖动排序"))
                    Spacer()
                    Button(L("清空选片夹")) { clearing = true }
                        .foregroundStyle(MarkII.lightGold).frame(minHeight: 44)
                }.font(.footnote).foregroundStyle(MarkII.silver).padding(.horizontal, 18)
            }
            GeometryReader { geo in
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 26) {
                        ForEach(SelectionClip.carrierRanges(count: photos.count), id: \.lowerBound) { range in
                            let page = Array(photos[range])
                            ClipCarrier(photos: page, base: range.lowerBound, organizing: organizing, inspecting: inspecting, preview: preview)
                                .frame(maxWidth: page.count == 1 ? 232 : 540)
                        }
                        if photos.isEmpty {
                            Button(action: pick) { Label(L("继续选片"), systemImage: "plus").foregroundStyle(MarkII.lightGold) }
                        }
                    }.padding(.horizontal, 14).padding(.vertical, 20).frame(minHeight: geo.size.height)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .background { MarkSurface(material: .leather) }
            MarkII.line.frame(height: 0.5)
            HStack {
                ClipCapacity(count: photos.count)
                    .foregroundStyle(MarkII.ink).padding(.horizontal, 8).frame(height: 25)
                    .background { ClipStock(selected: clip.remaining == 0) }
                Spacer()
                if !organizing && !photos.isEmpty {
                    Button {
                        Haptics.shared.detent()
                        inspecting.toggle()
                    } label: {
                        Label(L("观片镜"), systemImage: inspecting ? "minus.magnifyingglass" : "plus.magnifyingglass")
                            .foregroundStyle(inspecting ? MarkII.lightGold : MarkII.paper).frame(minHeight: 44)
                    }.accessibilityIdentifier("clip.loupe").accessibilityAddTraits(inspecting ? .isSelected : [])
                    Spacer()
                }
                Button(action: pick) {
                    Label(L("继续选片"), systemImage: "plus").font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarkII.lightGold).frame(minHeight: 44)
                }.accessibilityIdentifier("clip.pick")
            }.font(.footnote).padding(.horizontal, 20)
            let excess = photos.count - SelectionClip.limit
            if excess > 0 {
                Text(L("分享整夹前，请先移出 \(excess) 张照片。"))
                    .font(.footnote).foregroundStyle(MarkII.lightGold).padding(.bottom, 6)
            }
            HStack {
                Button { singles = true } label: { MarkAction(L("逐张导出"), primary: false) }
                    .accessibilityIdentifier("clip.singles")
                Button { output = true } label: { MarkAction(L("分享整夹")) }
                    .disabled(excess > 0).opacity(excess > 0 ? 0.4 : 1)
                    .accessibilityIdentifier("clip.output")
            }.disabled(photos.isEmpty).opacity(photos.isEmpty ? 0.4 : 1)
                .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .background { MarkSurface(material: .album).ignoresSafeArea() }
        .coveredByModal(output || singles || clearing)
        .overlay {
            if output {
                ClipPrintReview(photos: photos) { output = false }.accessibilityAddTraits(.isModal)
            } else if singles {
                ClipSingles(photos: photos) { singles = false }
            } else if clearing {
                ChromeConfirm(
                    title: L("清空选片夹？"), message: L("原卷中的照片会保留。"),
                    confirmTitle: L("清空选片夹"), destructive: true,
                    confirm: { clearing = false; clip.replace([]); close() },
                    cancel: { clearing = false }
                )
            }
        }
    }

}

extension EnvironmentValues {
    @Entry var pickingClip = false
}

struct ClipTargets: View {
    @Environment(SelectionClip.self) private var clip
    @Environment(\.pickingClip) private var picking
    let roll: Roll
    let frames: [Frame]

    var body: some View {
        if picking {
            HStack(spacing: 0) {
                ForEach(frames) { frame in
                    let key = ClipKey(roll: roll.id, frame: frame.id)
                    let index = clip.keys.firstIndex(of: key)
                    let blocked = index == nil && clip.remaining == 0
                    Button { if clip.toggle(key) { Haptics.shared.tick() } } label: {
                        ZStack(alignment: .topLeading) {
                            Rectangle().fill(Color.black.opacity(index == nil ? 0.18 : 0))
                            if let index {
                                Rectangle().strokeBorder(MarkII.lightGold, lineWidth: 2.5)
                                ClipNumber(number: index + 1, selected: true)
                            } else {
                                Image(systemName: blocked ? "minus" : "plus").font(.system(size: 13, weight: .bold))
                                    .frame(width: 24, height: 24).foregroundStyle(MarkII.paper)
                                    .background(.black.opacity(0.68), in: Circle())
                                    .overlay(Circle().strokeBorder(MarkII.paper, lineWidth: 1.5))
                                    .padding(5)
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(L("第 \(frame.index) 格"))
                        .disabled(blocked).opacity(blocked ? 0.52 : 1)
                        .accessibilityIdentifier("clip.frame.\(frame.index)")
                        .accessibilityAddTraits(index == nil ? [] : .isSelected)
                }
            }
        }
    }
}

struct ClipPickingBar: View {
    let rolls: Int
    let count: Int
    let finish: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "paperclip").font(.headline)
            Text(count >= SelectionClip.limit ? L("选片夹已满") : L("轻点照片夹入")).lineLimit(1).minimumScaleFactor(0.72)
            Spacer(minLength: 0)
            Text(L("\(rolls) 卷")).lineLimit(1).minimumScaleFactor(0.7)
            Rectangle().fill(MarkII.ink.opacity(0.26)).frame(width: 0.65, height: 15)
            ClipCapacity(count: count)
            Button(action: finish) {
                Text(L("完成")).foregroundStyle(MarkII.paper).padding(.horizontal, 13)
                    .frame(height: 32)
                    .background {
                        RoundedRectangle(cornerRadius: 5).fill(MarkII.ink.gradient)
                            .shadow(color: .white.opacity(0.35), radius: 0, y: 1)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("clip.done")
        }
        .font(.footnote.weight(.semibold)).foregroundStyle(MarkII.ink).padding(.horizontal, 14)
        .frame(minHeight: 48)
        .background { ClipStock(selected: true, radius: 0) }
    }
}

private struct ClipCarrier: View {
    @Environment(SelectionClip.self) private var clip
    let photos: [ClipPhoto]
    let base: Int
    let organizing: Bool
    let inspecting: Bool
    let preview: (ClipPhoto) -> Void
    @State private var focus = CGPoint(x: 0.32, y: 0.41)
    @State private var dragStart: CGPoint?

    var body: some View {
        let mount = ClipMount(count: photos.count)
        Color.clear.aspectRatio(mount.size.width / mount.size.height, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    let width = geo.size.width
                    let scale = width / mount.size.width
                    let size = geo.size
                    ZStack(alignment: .topLeading) {
                        artwork(mount, scale: scale)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .compositingGroup()
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.24), lineWidth: 0.7))
                            .shadow(color: .black.opacity(0.68), radius: 2, y: 2)
                            .shadow(color: .black.opacity(0.48), radius: 11, x: 2, y: 9)
                            .accessibilityHidden(true)
                        ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                            let rect = mount.rect(index)
                            target(photo, index: index)
                                .frame(width: rect.width * scale, height: rect.height * scale)
                                .position(x: rect.midX * scale, y: rect.midY * scale)
                        }
                        if inspecting {
                            let d = min(170, min(width, size.height) * 0.53)
                            let point = CGPoint(x: width * focus.x, y: size.height * focus.y)
                            let power: CGFloat = 2.5
                            let radius = d / (2 * scale * power)
                            let glass = CGRect(x: focus.x * mount.size.width - radius,
                                               y: focus.y * mount.size.height - radius,
                                               width: radius * 2, height: radius * 2)
                            artwork(mount, scale: scale * power, glass: glass)
                                .offset(x: (0.5 - focus.x) * width * power, y: (0.5 - focus.y) * size.height * power)
                                .frame(width: d, height: d)
                                .clipShape(Circle())
                                .overlay { LoupeRing() }
                                .compositingGroup()
                                .shadow(color: .black.opacity(0.65), radius: 4, x: 1, y: 4)
                                .shadow(color: .black.opacity(0.35), radius: 10, x: 5, y: 11)
                                .contentShape(Circle())
                                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                    .onChanged { pan in
                                        let start = dragStart ?? focus
                                        dragStart = start
                                        move(CGPoint(x: start.x * width + pan.translation.width,
                                                     y: start.y * size.height + pan.translation.height), size)
                                    }.onEnded { _ in dragStart = nil })
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(L("观片镜"))
                                .accessibilityIdentifier("clip.lens.\(base)")
                                .position(point)
                        }
                    }
                }
            }
            .onChange(of: inspecting) { _, _ in dragStart = nil }
    }

    private func move(_ point: CGPoint, _ size: CGSize) {
        focus = CGPoint(x: min(0.91, max(0.09, point.x / max(1, size.width))),
                        y: min(0.92, max(0.08, point.y / max(1, size.height))))
    }

    private func artwork(_ mount: ClipMount, scale: CGFloat, glass: CGRect? = nil) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                context.withCGContext { cg in
                    cg.scaleBy(x: scale, y: scale)
                    ViewingTable.draw(mount, in: cg)
                }
            }
            ForEach(Array(photos.enumerated()), id: \.element.id) { i, photo in
                let rect = mount.rect(i)
                let picture = FilmGeometry(count: 1, bordered: true).photo(0, in: rect.size)
                let marks = FilmEdgeMarks(roll: photo.roll, frames: [photo.frame])
                ZStack {
                    Canvas { context, _ in
                        context.withCGContext { cg in
                            cg.scaleBy(x: scale, y: scale)
                            marks.draw(in: cg, size: rect.size, compact: false, backlit: true)
                        }
                    }
                    FrameStill(roll: photo.roll, frame: photo.frame, kind: glass?.intersects(rect) == true ? .display : .preview)
                        .frame(width: picture.width * scale, height: picture.height * scale).clipped()
                    Canvas { context, _ in
                        context.withCGContext { cg in
                            cg.scaleBy(x: scale, y: scale)
                            ViewingTable.reflection(in: cg)
                        }
                    }
                }
                .frame(width: rect.width * scale, height: rect.height * scale)
                .background {
                    Color(uiColor: FilmEdgeMarks.base)
                        .shadow(color: .black.opacity(0.54), radius: 0.7 * scale, y: 0.5 * scale)
                        .shadow(color: .black.opacity(0.35), radius: 2.6 * scale, x: 0.5 * scale, y: 1.4 * scale)
                }
                .rotationEffect(.radians(ClipMount.tilt(i)))
                .position(x: rect.midX * scale, y: rect.midY * scale)
            }
        }.frame(width: mount.size.width * scale, height: mount.size.height * scale)
    }

    @ViewBuilder private func target(_ photo: ClipPhoto, index: Int) -> some View {
        if organizing {
            Color.clear.contentShape(Rectangle())
                .overlay(alignment: .bottomLeading) {
                    ClipNumber(number: base + index + 1)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topTrailing) {
                    Button { clip.toggle(photo.id) } label: {
                        Image(systemName: "minus.circle.fill").font(.title2).foregroundStyle(MarkII.paper, MarkII.ink)
                            .padding(3).frame(width: 44, height: 44, alignment: .topTrailing).contentShape(Rectangle())
                    }.accessibilityLabel(L("移出选片夹")).accessibilityIdentifier("clip.remove.\(base + index)")
                }
            .draggable(photo.frame.id.uuidString)
            .dropDestination(for: String.self) { ids, _ in
                guard let key = clip.keys.first(where: { $0.frame.uuidString == ids.first }) else { return false }
                withAnimation(HalfMotion.drawer) { clip.move(key, to: photo.id) }
                return true
            }
        } else {
            Button {
                if inspecting {
                    let mount = ClipMount(count: photos.count)
                    let rect = mount.rect(index)
                    withAnimation(HalfMotion.optical) { move(CGPoint(x: rect.midX, y: rect.midY), mount.size) }
                } else { preview(photo) }
            } label: {
                Color.clear.contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityLabel(photo.roll.albumTitle + " · " + filmRebate(photo.frame.index))
            .accessibilityIdentifier("clip.photo.\(base + index)")
        }
    }
}

private struct LoupeRing: View {
    var body: some View {
        Canvas { context, size in
            context.withCGContext { c in
                c.scaleBy(x: size.width / 200, y: size.height / 200)
                c.translateBy(x: 100, y: 100)
                func rim(_ radius: CGFloat, _ width: CGFloat, _ color: UIColor) {
                    c.setLineWidth(width)
                    c.setStrokeColor(color.cgColor)
                    c.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
                }
                rim(91, 18, UIColor(white: 0.085, alpha: 1))
                for i in 0..<168 {
                    let angle = CGFloat(i) * .pi / 84
                    let light = (1 + cos(2 * angle + 1)) * 0.16
                    c.saveGState()
                    c.rotate(by: angle)
                    c.setFillColor(UIColor(white: 0.17 + light, alpha: 1).cgColor)
                    c.fill(CGRect(x: -0.85, y: -99, width: 1.7, height: 5))
                    c.restoreGState()
                }
                rim(93, 1, UIColor(white: 0.64, alpha: 1))
                rim(85, 3, .black)
                rim(83, 0.7, UIColor(white: 0.78, alpha: 1))
                rim(80, 5, UIColor(white: 0.04, alpha: 0.23))
                c.addEllipse(in: CGRect(x: -83, y: -83, width: 166, height: 166))
                c.clip()
                let blue = UIColor(red: 0.77, green: 0.9, blue: 1, alpha: 1)
                let colors = [0.0, 0.018, 0.14, 0.22].map { blue.withAlphaComponent($0).cgColor }
                if let lens = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0,0.7,0.92,1]) {
                    c.drawRadialGradient(lens, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 83, options: [])
                }
                c.rotate(by: -0.55)
                c.setFillColor(UIColor.white.withAlphaComponent(0.17).cgColor)
                c.fillEllipse(in: CGRect(x: -59, y: -85, width: 114, height: 25))
            }
        }.allowsHitTesting(false)
    }
}

private struct ClipPrintReview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let photos: [ClipPhoto]
    let dismiss: () -> Void
    @State private var jpeg: Data?
    @State private var preview: UIImage?
    @State private var files: ContactItems?
    @State private var saving = false
    @State private var saved = false
    @State private var denied = false
    @State private var failed = false
    @State private var attempt = 0
    @State private var zoom: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            MarkHeader(title: L("观片台"), closeTitle: L("返回"), closeID: "clip.dismiss", close: dismiss) {
                ClipCountLabel(count: photos.count)
            }
            ZStack {
                if let preview {
                    ZoomPhoto(image: preview, scale: $zoom, restore: { zoom = zoom > 1 ? 1 : 2 })
                        .aspectRatio(preview.size.width / preview.size.height, contentMode: .fit)
                        .shadow(color: .black.opacity(0.65), radius: 12, y: 7).padding(16)
                        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
                        .accessibilityLabel(L("观片台")).accessibilityIdentifier("clip.printPreview")
                } else if !failed { ProgressView(L("准备中")) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { MarkSurface(material: .leather) }
            MarkII.line.frame(height: 0.5)
            if denied {
                Button(L("前往设置")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }.foregroundStyle(MarkII.lightGold)
                Text(PhotoExport.toast(.noPermission))
            } else if failed { Text(PhotoExport.toast(.failed)) }
            HStack {
                if jpeg == nil && failed {
                    Button { attempt += 1 } label: { MarkAction(L("重试")) }
                } else {
                    if saved {
                        Label(L("已保存"), systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity)
                            .foregroundStyle(MarkII.lightGold)
                            .accessibilityElement(children: .combine).accessibilityIdentifier("clip.saved")
                    } else {
                        Button { send(false) } label: { MarkAction(L("保存"), primary: false) }
                            .accessibilityIdentifier("clip.export")
                    }
                    Button { send(true) } label: { MarkAction(L("分享")) }
                        .accessibilityIdentifier("clip.share")
                }
            }.padding(16).disabled(jpeg == nil && !failed)
        }
        .background { MarkSurface(material: .album).ignoresSafeArea() }
        .disabled(saving)
        .accessibilityAction(.escape) { if !saving { dismiss() } }
        .task(id: attempt) {
            failed = false
            let sources = photos.compactMap { photo -> PhotoExport.ClipSource? in
                guard let name = photo.frame.posFileName else { return nil }
                return .init(url: model.positiveURL(rollId: photo.roll.id, fileName: name),
                             marks: FilmEdgeMarks(roll: photo.roll, frames: [photo.frame]))
            }
            guard sources.count == photos.count, let data = await PhotoExport.clipPrint(sources),
                  !Task.isCancelled, let image = UIImage(data: data),
                  let thumb = await image.byPreparingThumbnail(ofSize: CGSize(width: 1800, height: 1800)) else {
                if !Task.isCancelled { failed = true }
                return
            }
            jpeg = data
            preview = thumb
        }
        .sheet(item: $files) { ContactActivity(items: $0) }
    }

    private func send(_ share: Bool) {
        guard !saving, let jpeg else { return }
        saving = true
        denied = false
        failed = false
        Task {
            defer { saving = false }
            if share {
                files = try? await Task.detached { try ContactItems.create([jpeg]) }.value
                failed = files == nil
            } else {
                switch await PhotoExport.saveJPEGs([jpeg]) {
                case .saved: saved = true; Haptics.shared.latch()
                case .noPermission: denied = true
                case .failed, .noPrints: failed = true
                }
            }
        }
    }
}

private struct ClipSingles: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let photos: [ClipPhoto]
    @State private var border = true
    @State private var hasLocation = false
    @State private var shareLocation = false
    let dismiss: () -> Void
    @State private var busy = false
    @State private var progress = 0
    @State private var total = 0
    @State private var message: String?
    @State private var denied = false
    @State private var issue: AppModel.PrintIssue?
    @State private var files: ContactItems?

    var body: some View {
        let remaining = photos.filter { model.liveFrame(rollId: $0.roll.id, frameId: $0.frame.id)?.exported == false }
        MarkDrawer(busy: busy, cancel: dismiss) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("逐张导出")).drawerHeading()
                    Spacer()
                    ClipCountLabel(count: photos.count)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(photos) { photo in
                            FilmStrip(roll: photo.roll, frames: [photo.frame], bordered: border)
                                .frame(width: 138 * FilmGeometry(count: 1, bordered: border).aspect, height: 138)
                        }
                    }
                }.frame(height: 138).padding(.vertical, 9)
                .background { MarkSurface(material: .leather) }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(MarkII.line, lineWidth: 0.7))
                Toggle(L("保留片边"), isOn: $border).toggleStyle(MarkSwitch())
                if hasLocation {
                    Toggle(L("分享时包含拍摄位置"), isOn: $shareLocation).toggleStyle(MarkSwitch())
                        .accessibilityIdentifier("clip.singles.location")
                }
                Text(L("分享全部照片。保存时跳过已单独导出的照片。")).font(.footnote).foregroundStyle(MarkII.silver)
                if busy { ProgressView(value: Double(progress), total: Double(max(1, total))).tint(MarkII.gold) }
                if let message { Text(message).font(.footnote).foregroundStyle(MarkII.lightGold) }
                if denied {
                    Button(L("前往设置")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
        } actions: {
            HStack {
                Button(action: dismiss) { MarkAction(L("返回"), primary: false) }.accessibilityIdentifier("clip.singles.close")
                if issue == .checkpoint {
                    Button(action: retryRecord) { MarkAction(L("重试保存记录")) }
                        .disabled(model.exportBusy)
                        .accessibilityIdentifier("clip.singles.checkpoint")
                } else if issue == nil {
                    Button { start(remaining, share: false) } label: {
                        MarkAction(remaining.isEmpty ? L("已保存") : L("保存") + " \(remaining.count)", primary: false)
                    }.disabled(remaining.isEmpty || model.exportBusy)
                        .accessibilityIdentifier("clip.singles.save")
                    Button { start(photos, share: true) } label: { MarkAction(L("分享")) }
                }
            }.disabled(busy)
        }
        .task(id: photos.map(\.id)) {
            shareLocation = false
            hasLocation = false
            let urls = photos.compactMap { model.exportJPEGURL(roll: $0.roll, frame: $0.frame) }
            let tagged = await Task.detached(priority: .utility) { FilmRenderer.containsGPS(urls) }.value
            if !Task.isCancelled { hasLocation = tagged }
        }
        .sheet(item: $files) { ContactActivity(items: $0) }
    }

    private func retryRecord() {
        guard !busy, issue == .checkpoint else { return }
        busy = true
        Task {
            defer { busy = false }
            if await model.retryPrintCheckpoint() {
                issue = nil
                message = L("已导出 \(progress) 张")
                Haptics.shared.latch()
            } else { Haptics.shared.failure() }
        }
    }

    private func start(_ items: [ClipPhoto], share: Bool) {
        guard !items.isEmpty, !busy, issue == nil else { return }
        let includeLocation = hasLocation && shareLocation
        let border = self.border
        busy = true
        progress = 0
        total = items.count
        message = nil
        denied = false
        Task {
            defer { busy = false }
            // Stream individual files to disk instead of retaining an entire roll of JPEGs.
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            var urls: [URL] = []
            defer { if share && urls.count != items.count { try? FileManager.default.removeItem(at: directory) } }
            do {
                if share { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false) }
                for photo in items {
                    guard let url = model.exportJPEGURL(roll: photo.roll, frame: photo.frame),
                          let data = await PhotoExport.composePrint(urls: [url], marks: FilmEdgeMarks(roll: photo.roll, frames: [photo.frame]), filmBorder: border)
                    else { throw CocoaError(.fileReadUnknown) }
                    if share {
                        let target = directory.appendingPathComponent(String(format: "HALF-CAM-%04d.jpg", urls.count + 1))
                        try await Task.detached {
                            guard let payload = includeLocation ? data : FilmRenderer.removingGPS(data)
                            else { throw CocoaError(.fileWriteUnknown) }
                            try payload.write(to: target, options: .atomic)
                        }.value
                        urls.append(target)
                    } else {
                        let result = await model.exportJPEGPayload(data, rollId: photo.roll.id, frameIds: [photo.frame.id],
                                                                  issue: { issue = $0 })
                        if case .saved = result { progress += 1 }
                        if let issue {
                            message = issue == .checkpoint ? L("照片已保存，导出记录未更新。请检查存储空间后重试保存记录。")
                                : L("照片已保存，但无法核对导出记录。请先检查系统相册，避免重复保存。")
                            return
                        }
                        switch result {
                        case .saved, .noPrints: break
                        case .noPermission: denied = true; message = PhotoExport.toast(result); return
                        case .failed: message = PhotoExport.toast(result); return
                        }
                    }
                    if share { progress += 1 }
                }
                if share { files = ContactItems(urls: urls) }
                else { message = L("已导出 \(progress) 张"); Haptics.shared.latch() }
            } catch {
                message = PhotoExport.toast(.failed)
            }
        }
    }
}
