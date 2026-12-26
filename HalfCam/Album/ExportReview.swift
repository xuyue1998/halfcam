import SwiftUI

/// Review a stable list, even while Photos changes and the album reconciles.
struct PrintSelection {
    let roll: Roll
    let frames: [Frame]
    let saved: Bool

    var title: String {
        if frames.count == 2 { return saved ? L("再次导出对页") : L("导出对页") }
        if let index = frames.first?.index, index.isMultiple(of: 2) {
            return saved ? L("再次导出右格") : L("导出右格")
        }
        if frames.first?.id == roll.frames.last?.id { return saved ? L("再次导出单格") : L("导出单格") }
        return saved ? L("再次导出左格") : L("导出左格")
    }

    var frameTitle: String {
        guard let first = frames.first else { return "" }
        if frames.count == 1 { return L("第 \(first.index) 格") }
        return "\(MarkII.number(first.index)) – \(MarkII.number(frames[1].index))"
    }
}

extension Frame {
    var pendingSinglePrint: Bool { developed && posFileName != nil && !exported }
    var pendingFavorite: Bool { favorite == true && pendingSinglePrint }
}

struct ExportBatch {
    let items: [PrintSelection]
    let title: String
    let manual: Bool
    private(set) var contactRoll: Roll?
    private(set) var individualPrints: [PrintSelection] = []
    private(set) var individualsOnly = false

    // The roll viewer can still print singles after every spread has been saved.
    // Automatic exports and deletion warnings continue to use the spread snapshot.
    @MainActor
    init?(reviewing roll: Roll, model: AppModel) {
        let singles = roll.frames.filter(\.pendingSinglePrint).map {
            PrintSelection(roll: roll, frames: [$0], saved: false)
        }
        if let spreads = ExportBatch(model: model, roll: roll) {
            self = spreads
            individualPrints = singles
        } else {
            guard !singles.isEmpty else { return nil }
            self.init(individuals: singles)
        }
        contactRoll = roll
    }

    private init(individuals: [PrintSelection]) {
        items = individuals
        title = L("导出单格")
        manual = false
        individualsOnly = true
    }

    private(set) var singles = false
    private(set) var spreadCount = 0

    init?(favorites: [Roll], included: Set<UUID>? = nil) {
        let prints = favorites.flatMap { roll in
            roll.frames.filter { $0.pendingFavorite && included?.contains($0.id) != false }.map { PrintSelection(roll: roll, frames: [$0], saved: false) }
        }
        guard !prints.isEmpty else { return nil }
        title = L("导出精选")
        items = prints
        singles = true
        manual = false
    }

    init(_ selection: PrintSelection) {
        items = [selection]
        title = selection.title
        manual = true
    }

    @MainActor
    init?(model: AppModel, roll: Roll? = nil) {
        let rolls = roll.map { [$0] } ?? model.albumRolls
        let pending = rolls.flatMap { r in
            model.unexportedDumpGroups(in: r).map { PrintSelection(roll: r, frames: $0, saved: false) }
        }
        guard !pending.isEmpty else { return nil }
        items = pending
        // Count once for the snapshot, not on each progress update or page turn.
        spreadCount = pending.lazy.filter { $0.frames.count == 2 }.count
        if let roll {
            title = pending.count == model.printCounts(in: roll).total ? L("导出整卷") : L("导出剩余")
        } else {
            title = L("导出剩余照片")
        }
        manual = false
    }
}

struct ExportReview: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let batch: ExportBatch
    let dismiss: () -> Void
    @State private var options = PrintOptions()
    @State private var byFrame = false
    @State private var selected: PrintSelection?
    @State private var showingBack = false
    @State private var editing = false
    @State private var proof = false
    @State private var video = false
    @State private var clip: PrintMovie.Clip?
    @State private var clipFailed = false
    @State private var shareFiles: ContactItems?
    @State private var shareFailed = false

    private var split: Bool { byFrame || batch.individualsOnly }
    private var items: [PrintSelection] { byFrame ? batch.individualPrints : batch.items }
    private var current: PrintSelection { selected ?? items[index] }
    private var border: Bool { options.paper == .film }
    private var message: PrintNote { options.message(current.frames) }
    private var hasMessage: Bool { !message.isEmpty }
    private var usesProof: Bool { options.paper.hasBack && !teachingExport }
    private var movie: Bool { proof && video && hasMessage && batch.manual }
    private var header: String {
        if proof { return L("分享预览") }
        if split { return L("导出单格") }
        return batch.manual ? current.title : batch.title
    }
    private var saveTitle: String {
        if saving { return L("正在导出") }
        if usesProof && !proof { return L("预览分享图") }
        if movie { return L("保存视频") }
        return L("导出 \(items.count) 张")
    }

    @State private var index = 0
    @State private var contact: ContactSheet?
    @State private var saving = false
    @State private var result: PhotoExport.Outcome?
    @State private var savedCount = 0
    @State private var issue: AppModel.PrintIssue?
    @State private var remaining = 0
    private var teachingExport: Bool {
        batch.manual && current.frames.count == 2 && model.tutorialDumpRollId == current.roll.id
    }

    // Re-evaluate the original selection only. Another export may have saved
    // some of it while this review was open, and new rolls must stay out.
    private func remainingCount() -> Int {
        guard !batch.manual else { return 0 }
        let wanted = Dictionary(grouping: items, by: { $0.roll.id })
        return model.albumRolls.reduce(0) { sum, roll in
            guard let selected = wanted[roll.id] else { return sum }
            let ids = Set(selected.map { $0.frames.map(\.id) })
            if split {
                return sum + roll.frames.filter { $0.pendingSinglePrint && ids.contains([$0.id]) }.count
            }
            if batch.singles {
                return sum + roll.frames.filter { $0.pendingFavorite && ids.contains([$0.id]) }.count
            }
            return sum + model.unexportedDumpGroups(in: roll).filter { ids.contains($0.map(\.id)) }.count
        }
    }

    init(_ batch: ExportBatch, dismiss: @escaping () -> Void) {
        self.batch = batch
        self.dismiss = dismiss
    }

    private var film: FilmRecipe { FilmCatalog.recipe(id: current.roll.filmId) }
    private var info: String {
        if split { return L("跳过已单独导出的照片。") }
        if batch.singles { return L("精选单格 \(batch.items.count) 张") + " · " + L("跳过已单独导出的照片。") }
        if !batch.manual {
            let pairs = batch.spreadCount
            let singles = batch.items.count - pairs
            return [pairs > 0 ? L("\(pairs) 张对页") : nil, singles > 0 ? (singles == 1 ? L("1 张单格") : L("\(singles) 张单格")) : nil,
                    L("跳过已导出的对页和末尾单格。")].compactMap { $0 }.joined(separator: " · ")
        }
        return L("这张已导出过，再次保存会增加一个副本。")
    }

    var body: some View {
        if let contact {
            ContactSheetReview(sheet: contact, back: { self.contact = nil }, dismiss: dismiss)
        } else {
            printDrawer
        }
    }

    private var printDrawer: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            let height = layout.desk ? layout.lowerPane : geo.size.height
            MarkDrawer(busy: saving, cancel: goBack) {
                VStack(alignment: .leading, spacing: 12) {
                    if batch.manual && result == nil && !teachingExport {
                        HStack {
                            Text(header).drawerHeading()
                            Spacer()
                            Text(current.frameTitle).font(HalfType.mono(12)).foregroundStyle(MarkII.silver)
                        }
                    } else {
                        PrintHeader(title: header, film: film, result: result,
                                    index: index, count: items.count, prefix: "export", move: move)
                    }
                    if teachingExport && result == nil {
                        Text(L("可选择是否保留片边。点「导出 1 张」，允许添加照片后就能存入手机相册。"))
                            .font(.footnote).foregroundStyle(MarkII.lightGold)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let result {
                        report(result)
                    } else {
                        preview(height: min(proof ? 390 : 300, max(104, height * (proof ? 0.46 : batch.manual ? 0.36 : 0.28))))
                        if saving && !batch.manual {
                            ProgressView(value: Double(savedCount), total: Double(items.count)) {
                                Text(L("已导出 \(savedCount) 张"))
                                    .font(.footnote.monospacedDigit())
                            }
                            .tint(MarkII.gold)
                        }
                        paperTools
                        if !proof, let roll = batch.contactRoll {
                            Button {
                                contact = ContactSheet(roll: roll, model: model)
                            } label: {
                                HStack {
                                    Image(systemName: "rectangle.grid.3x3")
                                    MarkToolTitle(L("整卷接触印样"), tool: .contact)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                }
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(MarkII.lightGold)
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("export.contact")
                        }
                        if !proof && (!batch.manual || current.saved) {
                            Text(info).font(.system(size: 13)).lineSpacing(3).foregroundStyle(MarkII.silver)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } actions: {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    Button(action: goBack) {
                        MarkAction(cancelTitle, primary: false)
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("export.dismiss")
                    if result == nil {
                        Button(action: primaryAction) {
                            MarkAction(saveTitle)
                        }
                        .disabled(model.exportBusy || saving || (movie && clip == nil))
                        .opacity(model.exportBusy && !saving ? 0.45 : 1)
                        .overlay { if teachingExport && !saving { TutorialOutline() } }
                        .accessibilityIdentifier("export.save")
                    } else if issue == .checkpoint {
                        Button {
                            guard !saving else { return }
                            saving = true
                            Task {
                                if await model.retryPrintCheckpoint() {
                                    issue = nil
                                    remaining = remainingCount()
                                    if remaining == 0 { result = .saved(savedCount, []) }
                                    Haptics.shared.latch()
                                } else { Haptics.shared.failure() }
                                saving = false
                            }
                        } label: { MarkAction(L("重试保存记录")) }
                        .accessibilityIdentifier("export.checkpoint")
                    } else if case .noPermission = result {
                        Button {
                            Haptics.shared.chrome()
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        } label: { MarkAction(L("前往设置")) }
                    } else if case .failed = result, issue == nil, batch.manual || remaining > 0 {
                        Button {
                            guard !saving, !model.exportBusy else { return }
                            saving = true
                            result = nil
                            Task { await save() }
                        } label: {
                            MarkAction(batch.manual ? L("重试") : L("继续导出 \(remaining) 张"))
                        }
                        .disabled(model.exportBusy)
                        .accessibilityIdentifier("export.resume")
                    }
                }
            }
        }
        .onAppear { Haptics.shared.latch() }
        .fullScreenCover(isPresented: $editing) {
            PrintHandwriting(selection: current, paper: options.paper, note: message) { value in
                options.notes[current.key] = value.isEmpty ? nil : value
                showingBack = true
            }
        }
        .sheet(item: $shareFiles) { ContactActivity(items: $0) }
        .alert(L("分享失败"), isPresented: $shareFailed) { Button(L("好")) {} }
    }

    private func goBack() {
        Haptics.shared.chrome()
        if proof && result == nil {
            proof = false
            video = false
            clip = nil
            clipFailed = false
        } else { dismiss() }
    }

    private var cancelTitle: String {
        if result != nil { return teachingExport && savedCount == 0 ? L("返回") : L("完成") }
        return proof ? L("返回修改") : L("取消")
    }

    private func primaryAction() {
        guard !saving, !model.exportBusy else { return }
        Haptics.shared.chrome()
        if usesProof && !proof {
            showingBack = false
            proof = true
        } else {
            saving = true
            Task { await save() }
        }
    }

    private func flip() {
        guard usesProof, !proof, !editing, result == nil, !saving else { return }
        Haptics.shared.pair()
        Soundboard.shared.play("turn")
        withAnimation(reduceMotion ? nil : .timingCurve(0.36, 0.08, 0.24, 1, duration: 0.48)) { showingBack.toggle() }
    }

    private var relatedPair: [Frame]? {
        guard batch.manual, !teachingExport, let original = batch.items.first else { return nil }
        if original.frames.count == 2 { return original.frames }
        guard let id = original.frames.first?.id,
              let ordinal = original.roll.frames.firstIndex(where: { $0.id == id }) else { return nil }
        let frames = Array(original.roll.frames.dropFirst(ordinal / 2 * 2).prefix(2))
        return frames.count == 2 && frames.allSatisfy { $0.developed && $0.posFileName != nil } ? frames : nil
    }

    @ViewBuilder private var layouts: some View {
        if let frames = relatedPair {
            let slot = current.frames.count == 2 ? 0 : (current.frames.first?.id == frames.first?.id ? 1 : 2)
            HStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { value in
                    Button {
                        let picked = value == 0 ? frames : [frames[value - 1]]
                        selected = PrintSelection(roll: batch.items[0].roll, frames: picked, saved: model.isPairDumped(picked))
                        showingBack = false
                    } label: {
                        Text([L("对页"), L("左格"), L("右格")][value])
                            .font(.subheadline.weight(slot == value ? .semibold : .regular))
                            .foregroundStyle(slot == value ? MarkII.paper : MarkII.muted)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }.accessibilityAddTraits(slot == value ? .isSelected : [])
                    if value < 2 { MarkII.line.frame(width: 1, height: 12) }
                }
            }
            .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.5) }
            .accessibilityIdentifier("export.layout")
        } else if !batch.individualPrints.isEmpty &&
                    (batch.spreadCount > 0 || batch.items.count != batch.individualPrints.count) {
            Picker(L("版式"), selection: Binding(get: { byFrame }, set: { value in
                index = 0
                showingBack = false
                byFrame = value
            })) {
                Text(L("对页") + " · \(batch.items.count)").tag(false)
                Text(L("单格") + " · \(batch.individualPrints.count)").tag(true)
            }.pickerStyle(.segmented).accessibilityIdentifier("export.layout")
        }
    }

    @ViewBuilder private var paperTools: some View {
        if teachingExport {
            Toggle(L("保留片边"), isOn: Binding(get: { border }, set: { options.paper = $0 ? .film : .clean }))
                .toggleStyle(MarkSwitch()).accessibilityIdentifier("export.border")
        } else if proof {
            proofTools
        } else {
            layouts
            PaperChooser(selection: current, paper: $options.paper)
                .onChange(of: options.paper) { _, _ in showingBack = false }
            if options.paper.hasBack {
                HStack {
                    Button { flip() } label: {
                        Label(showingBack ? L("看正面") : L("看背面"), systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.accessibilityIdentifier("export.flip")
                    MarkII.line.frame(width: 1, height: 15)
                    Button {
                        editing = true
                    } label: {
                        Label(hasMessage ? L("编辑题字") : L("背面写字"), systemImage: "pencil")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.accessibilityIdentifier("export.write")
                }.font(.subheadline).foregroundStyle(MarkII.paper)
                    .overlay(alignment: .top) { MarkII.line.frame(height: 0.5) }
            }
        }
    }

    @ViewBuilder private var proofTools: some View {
        if batch.manual && hasMessage {
            Picker(L("导出格式"), selection: $video) {
                Text(L("正反面合图")).tag(false)
                Text(L("翻面视频") + " · 5s").tag(true)
            }.pickerStyle(.segmented).accessibilityIdentifier("export.format")
        }
        if !batch.manual {
            let count = items.filter { !options.message($0.frames).isEmpty }.count
            Text(L("含题字") + " · \(count) / \(items.count)").font(.footnote).foregroundStyle(MarkII.lightGold)
        }
        Text(movie ? L("视频单独保存，不改变照片导出记录。") :
                (hasMessage ? L("正反面合成一张，打开图片即可看到留言。") : L("没有题字，只导出正面。")))
            .font(.footnote).foregroundStyle(MarkII.silver)
        if batch.manual {
            Button { share() } label: {
                Label(L("分享"), systemImage: "square.and.arrow.up").frame(minHeight: 44)
            }.foregroundStyle(MarkII.lightGold).disabled(movie && clip == nil)
            .accessibilityIdentifier("export.share")
        }
    }

    private func share() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                if movie {
                    guard let clip else { throw CocoaError(.fileReadUnknown) }
                    shareFiles = try await clip.shareCopy()
                } else {
                    let urls = current.sources(model)
                    guard urls.count == current.frames.count,
                          let data = await PhotoExport.composePrint(urls: urls, marks: current.marks, filmBorder: false,
                                                                   paper: options.paper, note: message, forSharing: true)
                    else { throw CocoaError(.fileReadUnknown) }
                    shareFiles = try await Task.detached {
                        try ContactItems.create([data])
                    }.value
                }
            } catch { shareFailed = true }
        }
    }

    @ViewBuilder private var moviePreview: some View {
        Group {
            if let clip {
                PrintClipPlayer(clip: clip).id(clip.url)
            } else if clipFailed {
                VStack {
                    Text(L("视频生成失败")).font(.footnote)
                    Button(L("重试")) { clipFailed = false }.foregroundStyle(MarkII.lightGold)
                }
            } else {
                ProgressView(L("正在生成翻面视频")).tint(MarkII.gold)
                    .task {
                        do {
                            let art = PrintArtwork(paper: options.paper, marks: current.marks, note: message)
                            let output = try await PrintMovie.prepare(urls: current.sources(model), artwork: art, sound: model.soundOn)
                            try Task.checkCancellation()
                            clip = output
                        } catch { if !Task.isCancelled { clipFailed = true } }
                    }
            }
        }
    }

    @ViewBuilder private func report(_ outcome: PhotoExport.Outcome) -> some View {
        switch outcome {
        case .saved:
            if batch.manual {
                preview(height: 146)
            } else {
                Text(L("\(savedCount) 张") + " · " + (border ? L("保留片边") : options.paper.title))
            }
        case .noPrints, .noPermission, .failed:
            if let issue {
                Text(L("已导出 \(savedCount) 张"))
                Text(issue == .checkpoint ? L("照片已保存，导出记录未更新。请检查存储空间后重试保存记录。")
                     : L("照片已保存，但无法核对导出记录。请先检查系统相册，避免重复保存。"))
                    .foregroundStyle(MarkII.lightGold)
            } else if savedCount > 0 {
                Text(L("已导出 \(savedCount) 张"))
                if case .noPermission = outcome {
                    Text(PhotoExport.toast(outcome))
                } else if remaining > 0 {
                    Text(L("只会继续导出未保存的照片。")).foregroundStyle(MarkII.silver)
                }
            } else {
                Text(PhotoExport.toast(outcome))
            }
        }
    }

    private func preview(height: CGFloat) -> some View {
        return VStack(spacing: 9) {
            HStack(spacing: 0) {
                Group {
                    if movie {
                        moviePreview
                    } else if usesProof && !proof {
                        ZStack {
                            PaperSample(selection: current, paper: options.paper)
                                .modifier(PaperTurn(degrees: showingBack ? 180 : 0, silk: options.paper == .silk))
                            PaperSample(selection: current, paper: options.paper, face: .back, note: message)
                                .modifier(PaperTurn(degrees: showingBack ? 0 : -180, silk: options.paper == .silk))
                        }
                        .contentShape(Rectangle()).onTapGesture { flip() }
                    } else {
                        PaperSample(selection: current, paper: options.paper, face: .output, note: message)
                    }
                }
                    .id(current.key)
                    .frame(height: height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 18).onEnded { value in
                        if abs(value.translation.width) > max(32, abs(value.translation.height)) {
                            move(value.translation.width < 0 ? 1 : -1)
                        }
                    })
            }
            if !batch.manual || teachingExport || result != nil {
                Text(current.frameTitle).font(HalfType.mono(12))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func move(_ delta: Int) {
        guard !saving, !editing, result == nil, items.indices.contains(index + delta) else { return }
        showingBack = false
        index += delta
        Haptics.shared.pair()
    }

    private func save() async {
        let outcome: PhotoExport.Outcome
        if movie {
            guard let clip else {
                result = .failed
                saving = false
                return
            }
            outcome = await model.savePrintClip(clip)
        } else if batch.manual {
            let frames = current.frames
            let roll = current.roll
            let urls = frames.compactMap { model.exportJPEGURL(roll: roll, frame: $0) }
            let marks = FilmEdgeMarks(roll: roll, frames: frames)
            if urls.count == frames.count,
               let data = await PhotoExport.composePrint(urls: urls, marks: marks, filmBorder: border, paper: options.paper, note: message) {
                outcome = await model.exportJPEGPayload(data, rollId: roll.id, frameIds: frames.map(\.id),
                                                        asPair: frames.count == 2, copy: current.saved,
                                                        issue: { issue = $0 })
            } else {
                outcome = .failed
            }
        } else {
            outcome = await model.exportReviewedPrints(items, border: border, singles: batch.singles, split: split, options: options, issue: { issue = $0 }) { count in
                savedCount += count
            }
        }
        if case .saved(let count, _) = outcome, batch.manual { savedCount = count }
        if issue != nil {
            result = .failed
        } else if case .noPrints = outcome, savedCount > 0 {
            result = .saved(savedCount, [])
        } else {
            result = outcome
        }
        if case .saved = result {
            Haptics.shared.latch()
        } else {
            remaining = remainingCount()
            Haptics.shared.failure()
        }
        saving = false
    }
}

struct PrintHeader: View {
    let title: String
    let film: FilmRecipe
    let result: PhotoExport.Outcome?
    let index: Int
    let count: Int
    let prefix: String
    let move: (Int) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { heading.fixedSize(); Spacer(minLength: 0); paging }
            VStack(alignment: .leading, spacing: 0) { heading; paging.frame(maxWidth: .infinity) }
        }
    }

    private var heading: some View {
        HStack(spacing: 10) {
            if case .saved = result {
                Image(systemName: "checkmark").foregroundStyle(MarkII.gold)
                Text(L("导出完成"))
            } else {
                Cassette(film: film, height: 30)
                Text(title)
            }
        }.drawerHeading()
    }

    @ViewBuilder private var paging: some View {
        if count > 1, result == nil {
            HStack(spacing: 0) {
                arrow(-1)
                Text(String(format: "%02d / %02d", index + 1, count))
                    .font(HalfType.mono(13)).foregroundStyle(MarkII.gold).fixedSize()
                arrow(1)
            }
        }
    }

    private func arrow(_ delta: Int) -> some View {
        let available = (0..<count).contains(index + delta)
        return Button { if available { move(delta) } } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(!available).opacity(available ? 1 : 0.3)
        .accessibilityLabel(delta < 0 ? L("上一张") : L("下一张"))
        .accessibilityIdentifier(prefix + (delta < 0 ? ".previous" : ".next"))
    }
}
