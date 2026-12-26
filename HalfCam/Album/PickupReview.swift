import SwiftUI

extension View {
    @ViewBuilder func pickupSource(_ space: Namespace.ID, enabled: Bool) -> some View {
        if #available(iOS 18, *), enabled { matchedTransitionSource(id: "bag", in: space) }
        else { self }
    }

    @ViewBuilder func pickupDestination(_ space: Namespace.ID, enabled: Bool) -> some View {
        if #available(iOS 18, *), enabled { navigationTransition(.zoom(sourceID: "bag", in: space)) }
        else { self }
    }
}

struct PickupEntry: View {
    @Environment(\.printSpace) private var printSpace
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(AppModel.self) private var model
    let roll: Roll
    var current = true
    let open: () -> Void

    var body: some View {
        let pending = model.pendingPickupID == roll.id && !reduced
        let bag = PickupBag(roll: roll, compact: true).frame(maxWidth: 290)
            .overlay(alignment: .trailing) {
                if roll.returnTicket == true {
                    Image(systemName: "ticket.fill").foregroundStyle(MarkII.lightGold)
                        .rotationEffect(.degrees(-12)).padding(.trailing, 8)
                }
            }
            .offset(y: pending ? 48 : 0).opacity(pending ? 0 : 1)
        if current {
            Button(action: open) { bag }
            .allowsHitTesting(!pending && printSpace == nil)
            .accessibilityHidden(pending || printSpace != nil)
            .accessibilityIdentifier("viewer.pickup")
            .accessibilityLabel(roll.returnTicket == true ? L("取件袋") + " · " + L("回程票") : L("取件袋"))
            .simultaneousGesture(DragGesture(minimumDistance: 22).onEnded { value in
                if -value.translation.height > max(30, abs(value.translation.width)) { open() }
            })
            .task(id: printSpace == nil) {
                guard printSpace == nil, model.pendingPickupID == roll.id else { return }
                if reduced { model.pendingPickupID = nil; return }
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, model.pendingPickupID == roll.id else { return }
                withAnimation(.smooth(duration: 0.42)) { model.pendingPickupID = nil }
                try? await Task.sleep(for: .milliseconds(210))
                guard !Task.isCancelled else { return }
                Soundboard.shared.play("paper", rate: 1.15)
                Haptics.shared.tick()
            }
        } else {
            bag.accessibilityHidden(true)
        }
    }
}

// Store only local presentation preferences. Never mutate the roll or its prints.
enum PickupPreferences {
    static func key(_ id: UUID) -> String { "halfcam.pickup." + id.uuidString }
    static func clear(_ id: UUID) { UserDefaults.standard.removeObject(forKey: key(id)) }

    static func defaults(_ frames: [Frame]) -> [UUID] {
        guard frames.count > 3 else { return frames.map(\.id) }
        return [frames[0].id, frames[(frames.count - 1) / 2].id, frames[frames.count - 1].id]
    }
    static func selection(_ roll: Roll) -> [UUID] {
        let saved = UserDefaults.standard.stringArray(forKey: key(roll.id)) ?? []
        let ids = saved.compactMap(UUID.init(uuidString:))
        guard (1...3).contains(ids.count), Set(ids).count == ids.count,
              Set(ids).isSubset(of: Set(roll.frames.map(\.id))) else { return defaults(roll.frames) }
        return ids
    }
}

struct PickupReview: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(PhotoAssignment.preferenceKey) private var assignmentsEnabled = false
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("halfcam.pickup.hasOpened") private var seen = false
    @State private var contactOpen = false
    @State private var picking = false
    @State private var photos: [UIImage] = []
    @State private var selected: [UUID] = []
    @State private var includePhotos = true
    @State private var bagHeight: CGFloat = 354
    private var height: CGFloat { bagHeight + PickupCard.extraHeight(visible.count) }
    @State private var insertHeight: CGFloat = 0
    @State private var quick = false
    @State private var lifted = false
    @State private var open = false
    @State private var closing = false
    @State private var foldTarget: Bool?
    private var wantsPhotos: Bool { foldTarget ?? includePhotos }
    private var folding: Bool { foldTarget != nil }
    @State private var foldTask: Task<Void, Never>?
    @State private var loading = true
    @State private var retry = 0
    @State private var missing = false
    @State private var message = ""
    @State private var saving = false
    @State private var saved = false
    @State private var share: PickupFile?
    let roll: Roll

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: L("取件袋"), titleLines: typeSize.isAccessibilitySize ? 2 : 1, close: close) {
                Menu {
                    Button(L("分享透明背景 PNG"), systemImage: "square.and.arrow.up") { output(.png) }
                        .accessibilityIdentifier("pickup.png")
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .disabled(busy).accessibilityLabel(L("取件袋选项")).accessibilityIdentifier("pickup.options")
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            stage
            controls
        }
        .background { MarkSurface(material: .album).ignoresSafeArea() }
        .preferredColorScheme(.dark).tint(MarkII.lightGold)
        .onDisappear {
            foldTask?.cancel()
            foldTarget = nil
        }
        .task(id: retry) { await load() }
        .task(id: saved) {
            guard saved else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { saved = false }
        }
        .sheet(isPresented: $picking) {
            PickupPicker(roll: roll, draft: selected) { ids in
                if ids == PickupPreferences.defaults(roll.frames) { PickupPreferences.clear(roll.id) }
                else { UserDefaults.standard.set(ids.map(\.uuidString), forKey: PickupPreferences.key(roll.id)) }
                includePhotos = true
                loading = true
                retry += 1
            }
        }
        .sheet(item: $share) { file in PickupActivity(file: file) }
        .interactiveDismissDisabled(saving)
        .accessibilityAction(.escape) { close() }
    }

    private var busy: Bool { saving || loading || closing || folding }
    private var visible: [UIImage] { includePhotos ? photos : [] }

    private var stage: some View {
        GeometryReader { geo in
            // The stacked accessibility controls leave less height for the envelope.
            let minimumScale: CGFloat = typeSize.isAccessibilitySize ? 0.55 : 0.74
            let scale = max(0.01, min(1.16, (geo.size.width - 34) / 340, max(minimumScale, (geo.size.height - 30 - insertHeight) / height)))
            ScrollView {
                VStack(spacing: 0) {
                    if roll.returnTicket == true, let firstExtra = roll.frames.dropFirst(roll.capacity).first {
                        ReturnTicket(frame: firstExtra)
                            .frame(maxWidth: 340).padding(.horizontal, 16).padding(.top, 12)
                    }
                    if assignmentsEnabled, let assignment = roll.photoAssignment {
                        Label(assignment.title, systemImage: "ticket")
                            .font(.headline).foregroundStyle(MarkII.lightGold).padding(.top, 12)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { insertHeight = $0 }
                PickupCard(roll: roll, photos: photos, lifted: reduced || lifted,
                           open: includePhotos && (reduced || open), screen: true, animated: !reduced, quick: quick)
                    // Keep the prints mounted behind the bag. Only the visible space
                    // changes during folding, without a second layout correction.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured in
                        bagHeight = measured - PickupCard.extraHeight(photos.count)
                    }
                    .frame(height: height, alignment: .bottom)
                    .overlay(alignment: .top) {
                        if !visible.isEmpty {
                            Button { picking = true } label: {
                                Color.clear.frame(width: 312, height: visible.count == 1 ? 126 : 106).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(busy).accessibilityLabel(L("选照片"))
                        }
                    }
                    .scaleEffect(scale)
                    .frame(width: 340 * scale, height: height * scale)
                    .padding(.vertical, 15)
                    .frame(maxWidth: .infinity, minHeight: max(0, geo.size.height - insertHeight))
                    .opacity(loading && photos.isEmpty ? 0 : 1)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private var controls: some View {
        VStack(spacing: 5) {
            if missing {
                HStack {
                    Text(L("照片未能载入")).foregroundStyle(MarkII.silver)
                    Button(L("重试")) { retry += 1 }.disabled(busy).frame(minHeight: 44)
                }.font(.footnote)
            }
            if !message.isEmpty {
                Text(message).font(.footnote).multilineTextAlignment(.center).foregroundStyle(MarkII.lightGold)
            }
            let large = typeSize.isAccessibilitySize
            let options = large ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            options {
                if !photos.isEmpty {
                    Button {
                        toggleEnvelope()
                    } label: {
                        Label(wantsPhotos ? L("附照片 \(photos.count) 张") : L("仅取件袋"),
                              systemImage: wantsPhotos ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(wantsPhotos ? MarkII.lightGold : MarkII.silver)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityHint(L("照片和取件袋将合成为一张图片。"))
                    .accessibilityAddTraits(wantsPhotos ? .isSelected : [])
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .accessibilityIdentifier("pickup.photos")
                    if !large { Spacer(minLength: 0) }
                }
                if large {
                    HStack(spacing: 8) { photoTools }.disabled(folding)
                } else {
                    photoTools.disabled(folding)
                }
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(MarkII.lightGold)
            .lineLimit(large ? 2 : 1).minimumScaleFactor(0.8).disabled(saving || loading || closing)
            let actions = large ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            actions {
                Button { output(.save) } label: {
                    if saving || loading {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 50)
                    } else {
                        action(saved ? L("已保存") : L("保存"), symbol: saved ? "checkmark" : "square.and.arrow.down", primary: false)
                    }
                }.disabled(saved).accessibilityIdentifier(saved ? "pickup.saved" : "pickup.save")
                Button { output(.jpg) } label: {
                    action(L("分享"), symbol: "square.and.arrow.up", primary: true)
                }.accessibilityIdentifier("pickup.share")
            }.disabled(busy || model.exportBusy)
        }
        .frame(maxWidth: 480)
        .buttonStyle(.plain).padding(.bottom, 10).padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .background(MarkII.black.opacity(0.65).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { MarkII.line.frame(height: 0.5) }
    }

    @ViewBuilder private var photoTools: some View {
        if !photos.isEmpty {
            Button(L("选照片")) { picking = true }
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .fixedSize(horizontal: typeSize.isAccessibilitySize, vertical: typeSize.isAccessibilitySize)
                .frame(minHeight: 44).accessibilityIdentifier("pickup.choose")
            Spacer(minLength: 0)
        }
        contact
    }

    @ViewBuilder private var contact: some View {
        if !roll.isTutorial && roll.state == .ready && !roll.frames.isEmpty {
            Button {
                Haptics.shared.tick()
                contactOpen = true
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label(L("抽出接触印样"), systemImage: "rectangle.portrait.and.arrow.forward")
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "rectangle.portrait.and.arrow.forward")
                        .frame(minWidth: 44)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
                .accessibilityLabel(L("抽出接触印样"))
            }
            .accessibilityIdentifier("pickup.contact")
            .disabled(saving || model.exportBusy)
            .fullScreenCover(isPresented: $contactOpen) {
                if let current = model.albumRolls.first(where: { $0.id == roll.id }) {
                    ContactSheetReview(sheet: ContactSheet(roll: current, model: model),
                                       back: { contactOpen = false }, dismiss: { contactOpen = false })
                        // This cover originates in the compact one-line envelope controls.
                        .lineLimit(nil).minimumScaleFactor(1)
                        .background { MarkSurface(material: .album).ignoresSafeArea() }
                } else { Color.clear.onAppear { contactOpen = false } }
            }
        }
    }

    private func action(_ title: String, symbol: String, primary: Bool) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? MarkII.ink : MarkII.paper)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(primary ? MarkII.paper : MarkII.panel, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarkII.line))
            .contentShape(Rectangle())
    }

    private func load() async {
        loading = true
        message = ""
        missing = false
        let initial = !lifted
        let full = !seen
        let wanted = PickupPreferences.selection(roll)
        // Only request the selected prints. ImageStore limits concurrent decodes
        // to two, and the saved order is independent of completion order.
        let loaded = await withTaskGroup(of: (UUID, UIImage?).self) { group in
            for frame in roll.frames where wanted.contains(frame.id) {
                group.addTask { [model, roll] in
                    if let hit = await model.cachedDisplay(roll: roll, frame: frame) { return (frame.id, hit) }
                    return (frame.id, await model.loadPreview(roll: roll, frame: frame))
                }
            }
            var result: [UUID: UIImage] = [:]
            for await (id, image) in group { result[id] = image }
            return result
        }
        var ids = wanted.filter { loaded[$0] != nil }
        var images = ids.compactMap { loaded[$0] }
        if ids.count < wanted.count {
            for frame in roll.frames where !wanted.contains(frame.id) {
                guard !Task.isCancelled, !closing else { return }
                if let image = await model.loadPreview(roll: roll, frame: frame) {
                    images.append(image)
                    ids.append(frame.id)
                    if ids.count == wanted.count { break }
                }
            }
        }
        guard !Task.isCancelled, !closing else { return }
        selected = ids
        photos = images
        missing = ids != wanted
        loading = false
        guard initial else { open = includePhotos; return }
        quick = !full
        seen = true
        if reduced { lifted = true; open = true; return }
        try? await Task.sleep(for: .milliseconds(full ? 170 : 45))
        guard !Task.isCancelled, !closing else { return }
        InteractionMonitor.shared.begin(.envelope, duration: full ? 0.75 : 0.4)
        Soundboard.shared.play("paper", rate: full ? 0.95 : 1.3)
        withAnimation(.smooth(duration: full ? 0.32 : 0.20)) { lifted = true }
        try? await Task.sleep(for: .milliseconds(full ? 180 : 45))
        guard !Task.isCancelled, !closing, !folding, includePhotos else { return }
        open = true
        Haptics.shared.tick()
    }

    private func toggleEnvelope() {
        guard !saving, !loading, !closing else { return }
        // Reverse the user's last intent, even while the prints are still
        // sliding into the envelope and its layout hasn't collapsed yet.
        let target = !wantsPhotos
        foldTask?.cancel()
        Haptics.shared.tick()
        message = ""
        saved = false
        if reduced {
            foldTarget = nil
            includePhotos = target
            open = target
            return
        }
        InteractionMonitor.shared.begin(.envelope, duration: 0.5)
        foldTarget = target
        quick = true
        Soundboard.shared.play("paper", rate: target ? 0.96 : 1.22)
        if target {
            if includePhotos {
                open = true
                foldTarget = nil
                return
            }
            withAnimation(.smooth(duration: 0.26)) { includePhotos = true }
        } else {
            open = false
        }
        foldTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(180))
                guard !closing else { return }
                if target {
                    open = true
                } else {
                    withAnimation(.smooth(duration: 0.26)) { includePhotos = false }
                }
                foldTarget = nil
            } catch { return }
        }
    }

    private func close() {
        guard !saving, !closing else { return }
        foldTask?.cancel()
        closing = true
        guard !reduced else { dismiss(); return }
        InteractionMonitor.shared.begin(.envelope)
        Soundboard.shared.play("paper", rate: 1.28)
        open = false
        withAnimation(.easeIn(duration: 0.19), completionCriteria: .removed) {
            lifted = false
        } completion: { dismiss() }
    }

    private enum Output { case jpg, png, save }

    private func output(_ kind: Output) {
        guard !busy, !model.exportBusy else { return }
        model.exportBusy = true
        saving = true
        message = ""
        Task { @MainActor in
            defer {
                model.exportBusy = false
                saving = false
            }
            await Task.yield()
            let highResolution = PhotoExport.highResolutionAvailable
            var prints = visible
            for index in prints.indices {
                guard selected.indices.contains(index),
                      let frame = roll.frames.first(where: { $0.id == selected[index] }) else { continue }
                if let name = frame.posFileName,
                   let image = await ImageStore.shared.loadDisplay(key: "pickup-" + frame.id.uuidString,
                       url: model.positiveURL(rollId: roll.id, fileName: name),
                       maxSide: highResolution ? 1600 : 1200, cacheResult: false) {
                    prints[index] = image
                } else if let fallback = await model.loadDisplay(roll: roll, frame: frame) {
                    prints[index] = fallback
                }
            }
            let transparent = kind == .png
            let width: CGFloat = 400
            // Reserve a 22 pt border even for a named roll or a long localized receipt.
            let fit = min(1, 456 / max(height, 1))
            let renderer = ImageRenderer(content:
                PickupCard(roll: roll, photos: prints)
                    .scaleEffect(fit)
                    .frame(width: width, height: 500)
                    .background { if !transparent { MarkSurface(material: .album) } }
            )
            renderer.scale = highResolution ? 9 : 6
            renderer.isOpaque = !transparent
            guard let image = autoreleasepool(invoking: { renderer.uiImage }),
                  let data = await Task.detached(priority: .userInitiated, operation: {
                      autoreleasepool { transparent ? image.pngData() : image.jpegData(compressionQuality: 0.98) }
                  }).value else { message = PhotoExport.toast(.failed); return }
            if kind == .save {
                let outcome = await PhotoExport.saveJPEGs([data])
                if case .saved = outcome {
                    saved = true
                    Haptics.shared.tick()
                } else { message = PhotoExport.toast(outcome) }
            } else {
                do {
                    share = try await Task.detached(priority: .userInitiated) {
                        try PickupFile(data: data, png: transparent)
                    }.value
                }
                catch { message = PhotoExport.toast(.failed) }
            }
        }
    }
}

private final class PickupFile: Identifiable, Sendable {
    let url: URL
    init(data: Data, png: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        url = dir.appendingPathComponent(png ? "HALF-CAM.png" : "HALF-CAM.jpg")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        do { try data.write(to: url, options: .atomic) }
        catch { try? FileManager.default.removeItem(at: dir); throw error }
    }
    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

private struct PickupActivity: UIViewControllerRepresentable {
    let file: PickupFile
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct PickupPicker: View {
    @Environment(\.dismiss) private var dismiss
    let roll: Roll
    @State var draft: [UUID]
    let apply: ([UUID]) -> Void

    var body: some View {
        VStack(spacing: 12) {
            SheetHeader(title: L("选照片"), closeTitle: L("取消"), close: { dismiss() }) {
                Button(L("完成")) { apply(draft); dismiss() }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(draft.isEmpty).accessibilityIdentifier("pickup.apply")
            }
            Text(draft.count == 3 ? L("已选 3 张，先取消一张再换。") : L("按点选顺序排列，最多选 3 张。")).font(.footnote).foregroundStyle(MarkII.silver)
                .multilineTextAlignment(.center).padding(.horizontal)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88, maximum: 148), spacing: 8)], spacing: 10) {
                    ForEach(roll.frames) { frame in cell(frame) }
                }.padding(.horizontal, 16)
            }
            Button(L("恢复默认")) { draft = PickupPreferences.defaults(roll.frames) }
                .frame(minHeight: 44).accessibilityIdentifier("pickup.reset")
        }
        .background { MarkSurface(material: .album).ignoresSafeArea() }
        .tint(MarkII.lightGold).preferredColorScheme(.dark)
    }

    private func cell(_ frame: Frame) -> some View {
        let index = draft.firstIndex(of: frame.id)
        return Button {
            if let index { draft.remove(at: index) }
            else if draft.count < 3 { draft.append(frame.id) }
            Haptics.shared.tick()
        } label: {
            FrameStill(roll: roll, frame: frame, kind: .preview)
                .aspectRatio(0.75, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    Text(verbatim: String(format: "%02d", frame.index)).font(HalfType.mono(12))
                        .padding(5).background(.black.opacity(0.7)).foregroundStyle(.white)
                }
                .overlay(alignment: .topTrailing) {
                    if let index {
                        Text(verbatim: String(index + 1)).font(.headline).foregroundStyle(MarkII.ink)
                            .frame(width: 26, height: 26).background(MarkII.lightGold, in: Circle()).padding(6)
                    }
                }
                .overlay(Rectangle().strokeBorder(index == nil ? .clear : MarkII.lightGold, lineWidth: 3))
        }
        .buttonStyle(.plain)
        .disabled(index == nil && draft.count >= 3)
        .accessibilityLabel(L("\(frame.index) 格"))
        .accessibilityValue(index.map { String($0 + 1) } ?? "")
        .accessibilityAddTraits(index == nil ? [] : .isSelected)
        .accessibilityIdentifier("pickup.frame.\(frame.index)")
    }
}

private struct ReturnTicket: View {
    let frame: Frame
    @State private var back = false

    var body: some View {
        Button {
            back.toggle()
            Haptics.shared.tick()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("回程票")).font(.headline)
                    if back {
                        Text(L("本来以为已经拍完了。")).font(.subheadline)
                    } else {
                        Text(frame.shotAt, format: .dateTime.year().month().day().hour().minute())
                            .environment(\.timeZone, frame.imprintZone).font(.footnote.monospacedDigit())
                    }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Rectangle().fill(.secondary).frame(width: 1, height: 46)
                VStack(spacing: 4) {
                    Text(verbatim: "+1").font(.title2.monospaced().bold())
                    Image(systemName: "arrow.turn.up.left").font(.caption)
                }.foregroundStyle(Color(hex: 0x923720))
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .foregroundStyle(Color(hex: 0x342216))
            .background(Color(hex: back ? 0xe9daba : 0xeac192), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.brown.opacity(0.48)).padding(4))
        }.buttonStyle(.plain).accessibilityIdentifier("pickup.returnTicket")
            .accessibilityHint(L("翻面"))
    }
}
