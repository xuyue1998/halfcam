import SwiftUI

/// Use one coordinate system for the preview, touch targets and full-size JPEG.
struct ContactPage: Sendable {
    let slots: Range<Int>
    let columns: Int
    static let width: CGFloat = 1500
    static let margin: CGFloat = 55
    static let top: CGFloat = 54
    var pitch: CGFloat { (Self.width - 2 * Self.margin) / CGFloat(columns) }
    var band: CGFloat { pitch * 0.283 }
    var rowHeight: CGFloat { pitch * 1.83 + 16 }
    var height: CGFloat {
        let rows = (slots.count + columns - 1) / columns
        return ceil(Self.top + CGFloat(rows) * rowHeight + 244)
    }

    static func pages(count: Int) -> [Self] {
        guard (1...74).contains(count) else { return [] }
        let columns = count <= 2 ? 2 : [3, 5, 6, 9].contains(count) ? 3 : count <= 12 ? 4 : 6
        if count <= 36 { return [Self(slots: 0..<count, columns: columns)] }
        // Balance the two pages on a full row. A spread never straddles a page.
        let split = ((count + 11) / 12) * 6
        return [Self(slots: 0..<split, columns: columns), Self(slots: split..<count, columns: columns)]
    }

    func photo(_ index: Int) -> CGRect {
        let local = index - slots.lowerBound
        let rowCount = min(columns, slots.count - local / columns * columns)
        let column = CGFloat(columns - rowCount) / 2 + CGFloat(local % columns)
        let x = Self.margin + column * pitch
        let y = Self.top + CGFloat(local / columns) * rowHeight
        return CGRect(x: x + pitch * 0.026, y: y + band, width: pitch * 0.948, height: pitch * 1.264)
    }

    // Keep the pen gesture stable across redraws, pages and the full-size JPEG.
    func pencilMark(_ slot: Int, rollID: UUID) -> CGPath {
        let box = photo(slot)
        var seed = withUnsafeBytes(of: rollID.uuid) { bytes in
            bytes.reduce(UInt64(slot + 1)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        }
        func sample() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 40) / 16777216
        }

        // A quick oval, sometimes retraced. The second pass drifts off the first.
        let start = 2.6 + sample() * 3.8
        let sweep = 2 * CGFloat.pi + (sample() < 0.23 ? 5.7 : 0.52) + sample() * 1.25
        let tilt = sample() * 0.62 - 0.31
        let phase = sample() * 2 * CGFloat.pi
        let drift = sample() * 0.12 - 0.06
        let steps = Int(sweep * 24)
        let ink = CGMutablePath()
        var inner = [CGPoint]()
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let a = start + sweep * t
            let x = cos(a), y = sin(a)
            let radius = 1 + 0.036 * sin(3 * a + phase) + 0.014 * cos(5.2 * a)
            let lift = max(0, (t - 0.89) / 0.11)
            let cx = x * radius + tilt * y + drift * t + x * lift * lift * 0.12
            let cy = y * radius + 0.14 * t + 0.012 * sin(8 * a + phase)
            // Build both edges of the nib so the stroke tapers as the hand lifts.
            let pressure = 0.022 + 0.008 * sin(2 * a + phase) + 0.004 * cos(7 * a)
            let nib = pressure * min(1, 0.24 + t * 20, 0.06 + (1 - t) * 11)
            let outer = CGPoint(x: cx + x * nib, y: cy + y * nib * 0.75)
            if i == 0 { ink.move(to: outer) } else { ink.addLine(to: outer) }
            inner.append(CGPoint(x: cx - x * nib, y: cy - y * nib * 0.75))
        }
        for point in inner.reversed() { ink.addLine(to: point) }
        ink.closeSubpath()

        // Leave the frame number and adjacent photographs clear.
        let bounds = ink.boundingBox
        let sx = box.width * (0.94 + sample() * 0.055) / bounds.width
        let sy = box.height * (0.88 + sample() * 0.11) / bounds.height
        var fit = CGAffineTransform(translationX: box.midX, y: box.midY)
            .scaledBy(x: sx, y: sy).translatedBy(x: -bounds.midX, y: -bounds.midY)
        return ink.copy(using: &fit) ?? ink
    }

}

struct ContactSheet: Sendable {
    struct Cell: Sendable {
        let number: Int
        let url: URL?
    }
    let rollID: UUID
    let cells: [Cell]
    let stockID: String
    let stock: String
    let iso: Int
    let initialNotes: ContactNotes
    let rush: Bool
    let script: String
    let process: String
    let date: String
    let pages: [ContactPage]
    static let pencil = UIColor(red: 0.84, green: 0.18, blue: 0.09, alpha: 0.88)

    @MainActor init(roll: Roll, model: AppModel) {
        rollID = roll.id
        let recipe = FilmCatalog.recipe(id: roll.filmId)
        stockID = roll.filmId
        stock = recipe.name
        iso = roll.iso
        rush = roll.expressSeconds != nil
        script = L10n.shared.locale.identifier.contains("Hant") ? "HalfCamScriptTC-Regular" : "HalfCamZhiMangXing-Regular"
        initialNotes = ContactNotes.load(roll)
        process = recipe.process.label
        cells = roll.frames.map { frame in
            Cell(number: frame.index, url: frame.posFileName.map { model.positiveURL(rollId: roll.id, fileName: $0) })
        }
        pages = ContactPage.pages(count: cells.count)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = roll.frames.first?.imprintZone ?? .current
        format.dateFormat = "dd MMM yy"
        date = format.string(from: roll.frames.first?.shotAt ?? roll.loadedAt).uppercased()
    }

}

struct ContactSheetReview: View {
    @Environment(SelectionClip.self) private var clip: SelectionClip?
    @Environment(\.albumFavoritesEnabled) private var favoritesEnabled
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let sheet: ContactSheet
    let back: () -> Void
    let dismiss: () -> Void
    @AppStorage(FeatureOutline.preference) private var featureHints = true
    @AppStorage("halfcam.guide.contact") private var contactExplained = false
    @State private var pageIndex = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var notes: ContactNotes
    @State private var saved: ContactNotes
    @State private var writeError = false
    @State private var pen = false
    @State private var current: [CGPoint] = []
    @State private var tapeOpen = false
    @State private var shareOpen = false
    @State private var revealed = false
    @State private var inserted = false
    @State private var sparkle = false
    @State private var focus: Int?

    init(sheet: ContactSheet, back: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.sheet = sheet
        self.back = back
        self.dismiss = dismiss
        _notes = State(initialValue: sheet.initialNotes)
        _saved = State(initialValue: sheet.initialNotes)
    }

    @discardableResult private func persist() -> Bool {
        if notes == saved { return true }
        guard model.saveContactNotes(notes, for: sheet.rollID) else {
            confirmClear = false
            writeError = true
            Haptics.shared.failure()
            return false
        }
        saved = notes
        writeError = false
        return true
    }

    private func leave(_ action: @escaping () -> Void) {
        guard !inserted, persist() else { return }
        Haptics.shared.chrome()
        guard !reduced, result == nil else { return action() }
        Soundboard.shared.play("paper", rate: 1.25)
        withAnimation(.easeIn(duration: 0.21), completionCriteria: .removed) {
            inserted = true
        } completion: { action() }
    }

    private var contactHint: String {
        if featureHints && !contactExplained && clip != nil && !model.isOnboarding && notes.marked.isEmpty {
            return L("轻点照片圈选，加入选片夹。点红蜡笔可批注。")
        }
        return favoritesEnabled ? L("轻点圈选，批注随卷保存，不影响精选。") : L("轻点圈选，批注随卷保存。")
    }

    @State private var confirmClear = false
    @State private var cleared = Set<Int>()
    @State private var magnified = false
    @State private var preview: UIImage?
    @State private var saving = false
    @State private var result: PhotoExport.Outcome?

    var body: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            let available = layout.desk ? layout.lowerPane : geo.size.height
            drawer(previewHeight: max(285, available - 280))
        }
        .coveredByModal(writeError || confirmClear)
        .onAppear { MarkTool.contact.markOpened() }
        .onChange(of: phase) { _, next in if next != .active { persist() } }
        .task(id: notes) {
            guard notes != saved else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { persist() }
        }
        .fullScreenCover(isPresented: $tapeOpen) {
            if let preview {
                ContactTapeEditor(sheet: sheet, page: sheet.pages[pageIndex], preview: preview, original: notes) { draft in
                    notes = draft
                }
            }
        }
        .sheet(isPresented: $shareOpen) {
            ContactShare(sheet: sheet, notes: notes, start: pageIndex, focus: focus)
        }
        .overlay {
            if writeError {
                ChromeConfirm(
                    title: L("批注未保存"), confirmTitle: L("放弃更改"), destructive: true,
                    preferred: (L("重试"), "confirm.retry", { persist() }),
                    confirm: {
                        notes = saved
                        cleared.removeAll()
                        writeError = false
                    },
                    cancel: { writeError = false }
                )
            } else if confirmClear {
                ChromeConfirm(
                    title: clearTitle, confirmTitle: L("清除全部圈选"), destructive: true,
                    confirm: {
                        cleared = notes.marked
                        notes.marked.removeAll()
                        confirmClear = false
                    },
                    cancel: { confirmClear = false }
                )
            }
        }
    }

    private func drawer(previewHeight: CGFloat) -> some View {
        MarkDrawer(busy: saving || inserted, cancel: { leave(dismiss) }) {
            VStack(alignment: .leading, spacing: 12) {
                PrintHeader(title: L("整卷接触印样"), film: FilmCatalog.recipe(id: sheet.stockID), result: result,
                            index: pageIndex, count: sheet.pages.count, prefix: "contact") { delta in
                    Haptics.shared.pair()
                    Soundboard.shared.play("paper", rate: delta > 0 ? 1.08 : 0.98)
                    preview = nil
                    current.removeAll()
                    pageIndex += delta
                }
                if let result {
                    if case .saved(let count, _) = result {
                        Text(L("\(count) 张"))
                        Text(L("印样单独保存，不计入照片导出进度。"))
                            .font(.system(size: 12)).foregroundStyle(MarkII.muted)
                    } else {
                        Text(PhotoExport.toast(result))
                    }
                } else if sheet.pages.indices.contains(pageIndex) {
                    let page = sheet.pages[pageIndex]
                    if magnified {
                        // Keep a single vertical scroll owner (the drawer). Pan horizontally here.
                        ScrollView(.horizontal) {
                            let width = max(570, 103 * ContactPage.width / page.pitch)
                            printPreview(page).frame(width: width, height: width * page.height / ContactPage.width)
                        }
                        .id(pageIndex)
                    } else {
                        printPreview(page)
                            .frame(maxWidth: max(pen ? 170 : 284, previewHeight * ContactPage.width / page.height))
                            .frame(maxWidth: .infinity)
                    }
                    Text(pen ? (notes.pointCount >= 6500 || notes.lines.count >= 128 ? L("笔迹已满，请撤销后再写") : L("红蜡笔 · 撤销只影响本页，再点蜡笔结束。")) :
                         (!cleared.isEmpty ? L("已清除圈选，可撤销。") :
                            contactHint))
                        .font(.footnote).foregroundStyle(MarkII.silver)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("contact.hint")
                        .onChange(of: notes.marked.isEmpty && !pen) { _, idle in
                            if !idle { contactExplained = true }
                        }
                    if let clip, !pen, !notes.marked.isEmpty, !model.isOnboarding,
                       let roll = model.albumRolls.first(where: { $0.id == sheet.rollID }) {
                        let keys = notes.marked.sorted().filter(roll.frames.indices.contains).map {
                            ClipKey(roll: roll.id, frame: roll.frames[$0].id)
                        }
                        let needed = Set(keys).subtracting(clip.keys).count
                        let fits = needed <= clip.remaining
                        let title = needed == 0 ? L("已加入选片夹") : fits ? L("将圈选加入选片夹") :
                            (clip.remaining == 0 ? L("选片夹已满") : L("选片夹还可夹入 \(clip.remaining) 张"))
                        Button {
                            if persist(), clip.add(keys) { Haptics.shared.latch() }
                        } label: {
                            Label(title, systemImage: needed == 0 ? "checkmark" : "paperclip")
                                .frame(minHeight: 44)
                        }.disabled(needed == 0 || !fits).foregroundStyle(MarkII.lightGold).accessibilityIdentifier("clip.marked")
                    }
                }
            }
        } actions: {
            VStack(spacing: 6) {
                if result == nil { selectionTools }
                exportActions
            }
        }

    }

    private var clearTitle: String {
        let count = notes.marked.count
        return sheet.pages.count > 1 ? L("清除两页共 \(count) 个圈？") : L("清除 \(count) 个圈？")
    }

    private func tool(_ name: String, _ symbol: String, _ id: String, active: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(active && id == "pen" ? Color(hex: 0xff835f) : MarkII.lightGold)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(active ? (id == "pen" ? Color.red : MarkII.lightGold).opacity(0.14) : .clear,
                            in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.accessibilityLabel(name).accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("contact."+id)
    }

    private var selectionTools: some View {
        HStack(spacing: 0) {
            tool(magnified ? L("缩小印样") : L("放大印样"),
                 magnified ? "minus.magnifyingglass" : "plus.magnifyingglass", "zoom", active: magnified) {
                pen = false
                magnified.toggle()
                Haptics.shared.tick()
            }
            tool(L("红蜡笔"), "pencil.tip", "pen", active: pen) {
                magnified = false
                pen.toggle()
                Haptics.shared.tick()
            }
            tool(L("手写胶条"), "signature", "tape") { tapeOpen = true }
            tool(L("撤一笔"), "arrow.uturn.backward", "strokeUndo") {
                let first = sheet.pages[pageIndex].slots.lowerBound
                if let i = notes.lines.lastIndex(where: { $0.first == first }) {
                    notes.lines.remove(at: i)
                    Haptics.shared.tick()
                }
            }.disabled(!canUndo).opacity(canUndo ? 1 : 0.35)
            tool(cleared.isEmpty ? L("清除全部圈选") + " · \(notes.marked.count)" : L("撤销清除"),
                 cleared.isEmpty ? "eraser" : "arrow.counterclockwise",
                 cleared.isEmpty ? "clear" : "undo") {
                if cleared.isEmpty {
                    confirmClear = true
                } else {
                    notes.marked = cleared
                    cleared.removeAll()
                    Haptics.shared.tick()
                }
            }.disabled(notes.marked.isEmpty && cleared.isEmpty)
                .opacity(notes.marked.isEmpty && cleared.isEmpty ? 0.35 : 1)
            tool(L("分享"), "square.and.arrow.up", "share") {
                if persist() { shareOpen = true }
            }
        }.disabled(preview == nil)
    }

    private var canUndo: Bool {
        notes.lines.contains { $0.first == sheet.pages[pageIndex].slots.lowerBound }
    }

    private var exportActions: some View {
        HStack(spacing: 10) {
            Button {
                leave(result == nil ? back : dismiss)
            } label: {
                MarkAction(result == nil ? L("返回") : L("完成"), primary: false)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("contact.back")
            if result == nil {
                Button {
                    guard !saving, preview != nil, persist() else { return }
                    saving = true
                    Haptics.shared.chrome()
                    Task {
                        let outcome = await model.exportContactSheet(sheet, options: ContactOutput(notes: notes))
                        if case .saved = outcome { Haptics.shared.latch() } else { Haptics.shared.failure() }
                        result = outcome
                        saving = false
                    }
                } label: {
                    MarkAction(saving ? L("正在导出") : L("导出 \(sheet.pages.count) 张"))
                }
                .disabled(preview == nil || model.exportBusy)
                .opacity(preview == nil ? 0.5 : 1)
                .accessibilityIdentifier("contact.save")
            } else if case .noPermission = result {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: { MarkAction(L("前往设置")) }
            } else if result != nil {
                Button { result = nil } label: { MarkAction(L("重试")) }
            }
        }
    }

    private func printPreview(_ page: ContactPage) -> some View {
        Color.clear.aspectRatio(ContactPage.width / page.height, contentMode: .fit)
            .overlay {
                if let preview {
                    Image(uiImage: preview).resizable().accessibilityHidden(true)
                        .overlay { inkOverlay(page) }
                        .overlay {
                            if !reduced {
                                LinearGradient(colors: [.clear, .white.opacity(0.14), .clear],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
                                    .offset(x: sparkle ? 390 : -390)
                                    .opacity(sparkle ? 0 : 1)
                                    .allowsHitTesting(false)
                            }
                        }
                        .shadow(color: .black.opacity(0.44), radius: 8, y: 6)
                        .rotation3DEffect(.degrees(revealed && !inserted ? 0 : 8), axis: (1,0,0), anchor: .bottom)
                        .offset(y: revealed && !inserted ? 0 : 100)
                        .opacity(revealed && !inserted ? 1 : 0.15)
                        .clipped()
                        .task {
                            guard !revealed else { return }
                            if reduced { revealed = true; return }
                            Haptics.shared.ejectPrint()
                            Soundboard.shared.play("eject")
                            withAnimation(.spring(duration: 0.52, bounce: 0.04)) { revealed = true }
                            withAnimation(.easeOut(duration: 0.65)) { sparkle = true }
                        }
                } else { ProgressView() }
            }
            .task(id: pageIndex) {
                guard preview == nil else { return }
                let image = await PhotoExport.contactPreview(sheet, index: pageIndex)
                guard !Task.isCancelled else { return }
                if let image { preview = image } else { result = .failed }
            }
    }

    private func inkOverlay(_ page: ContactPage) -> some View {
        GeometryReader { geo in
            let scale = geo.size.width / ContactPage.width
            Canvas { context, _ in
                context.scaleBy(x: scale, y: scale)
                context.withCGContext { c in
                    UIGraphicsPushContext(c)
                    defer { UIGraphicsPopContext() }
                    sheet.annotations(notes, page: page, in: c)
                    c.clip(to: CGRect(x: 32, y: 32, width: 1436, height: page.height - 264))
                    ContactSheet.write(current, width: max(5, page.pitch * 0.024), color: ContactSheet.pencil, in: c)
                }
            }.allowsHitTesting(false)
            if pen {
                Color.clear.contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { event in
                        guard notes.lines.count < 128, current.count+notes.pointCount < 6500 else { return }
                        let point = CGPoint(x: (event.location.x / scale).rounded(), y: (event.location.y / scale).rounded())
                        guard point != current.last, abs(point.x) < 5000, abs(point.y) < 5000 else { return }
                        current.append(point)
                    }.onEnded { _ in
                        if !current.isEmpty {
                            notes.lines.append(.init(first: page.slots.lowerBound, points: current))
                            current = []
                        }
                    })
                    .frame(height: (page.height-226)*scale)
                    .accessibilityIdentifier("contact.canvas")
            } else {
                ForEach(page.slots, id: \.self) { slot in
                    let box = page.photo(slot)
                    let selected = notes.marked.contains(slot)
                    Button {
                        cleared.removeAll()
                        if !notes.marked.insert(slot).inserted { notes.marked.remove(slot) }
                        else { focus = slot }
                        Haptics.shared.tick()
                    } label: {
                        Color.clear.frame(width: page.pitch * scale, height: (page.rowHeight-16)*scale)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(L("第 \(sheet.cells[slot].number) 格"))
                    .accessibilityIdentifier("contact.frame.\(sheet.cells[slot].number)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .position(x: box.midX * scale, y: box.midY * scale)
                }
            }
            if notes.tape && !pen {
                let rect = notes.tapeRect(page)
                Button { tapeOpen = true } label: {
                    Color.clear.frame(width: rect.width*scale, height: max(40,rect.height*scale)).contentShape(Rectangle())
                }
                .rotationEffect(.degrees(Double(notes.angle)))
                .position(x: rect.midX*scale, y: rect.midY*scale)
                .accessibilityLabel(L("手写胶条")).accessibilityIdentifier("contact.label")
            }
        }
    }
}
