import SwiftUI
import UniformTypeIdentifiers

extension Roll {
    var albumTitle: String { albumName ?? FilmCatalog.recipe(id: filmId).name }
    var firstExposure: Date { frames.first?.shotAt ?? loadedAt }
}

struct AlbumQuery: Equatable {
    enum Status { case all, remaining, saved }
    enum Order: String, CaseIterable {
        case developed, developedAscending, shot, shotAscending
        var title: String {
            switch self {
            case .developed: L("最近显影")
            case .developedAscending: L("最早显影")
            case .shot: L("最近拍摄")
            case .shotAscending: L("最早拍摄")
            }
        }
    }
    var month = 0   // -1 is the current year
    var group: FilmGroup?
    var stock: String?
    var paper: String?
    var status = Status.all
    var search = ""

    var markedOnly = false
    var clippedOnly = false
    var clipIDs = Set<UUID>()
    var dates: ClosedRange<Date>?
    var byFrame: Bool { month != 0 || dates != nil || markedOnly || clippedOnly }

    static func day(_ date: Date, zone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    func hits(_ roll: Roll) -> Set<UUID>? {
        guard byFrame else { return nil }
        let marks = markedOnly ? ContactNotes.load(roll).marked : nil
        let range = dates.map { Self.day($0.lowerBound, zone: .current)...Self.day($0.upperBound, zone: .current) }
        let year = filterYear
        var ids = Set<UUID>()
        for (slot, frame) in roll.frames.enumerated() {
            if let marks, !marks.contains(slot) { continue }
            if clippedOnly && !clipIDs.contains(frame.id) { continue }
            if month != 0 || range != nil {
                let day = Self.day(frame.shotAt, zone: frame.imprintZone)
                if month == -1 && day / 10000 != year { continue }
                if month > 0 && day / 100 != month { continue }
                if let range, !range.contains(day) { continue }
            }
            ids.insert(frame.id)
        }
        return ids
    }

    private func matchingFrameCount(_ roll: Roll, pending: (Roll) -> Bool) -> Int? {
        if group != nil || stock != nil || !search.isEmpty {
            let film = FilmCatalog.recipe(id: roll.filmId)
            let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && !film.name.localizedCaseInsensitiveContains(text)
                && !(roll.albumName?.localizedCaseInsensitiveContains(text) ?? false) { return nil }
            if let group, film.group != group { return nil }
            if let stock, film.id != stock { return nil }
        }
        if let paper, roll.recordedPaper != paper { return nil }
        guard status == .all || (status == .remaining) == pending(roll) else { return nil }
        guard let ids = hits(roll) else { return roll.frames.count }
        return ids.isEmpty ? nil : ids.count
    }

    private var filterYear: Int {
        month == -1 ? Calendar(identifier: .gregorian).component(.year, from: Date()) : 0
    }

    func count(_ rolls: [Roll], pending: (Roll) -> Bool) -> Int {
        self == AlbumQuery() ? rolls.count : totals(rolls, pending: pending).rolls
    }

    func totals(_ rolls: [Roll], pending: (Roll) -> Bool) -> (rolls: Int, frames: Int) {
        var matched = 0, frames = 0
        for roll in rolls {
            guard let count = matchingFrameCount(roll, pending: pending) else { continue }
            matched += 1
            frames += count
        }
        return (matched, frames)
    }

    func apply(_ rolls: [Roll], order: Order, alreadyNewestFirst: Bool = false,
               pending: (Roll) -> Bool) -> [Roll] {
        let matches = self == AlbumQuery() ? rolls : rolls.filter { self.matchingFrameCount($0, pending: pending) != nil }
        if alreadyNewestFirst && order == .developed { return matches }
        return matches.sorted { lhs, rhs in
            let shot = order == .shot || order == .shotAscending
            let a = shot ? lhs.firstExposure : (lhs.developedAt ?? lhs.loadedAt)
            let b = shot ? rhs.firstExposure : (rhs.developedAt ?? rhs.loadedAt)
            return order == .shotAscending || order == .developedAscending ? a < b : a > b
        }
    }
}

extension AlbumQuery {
    var summary: String {
        var parts: [String] = []
        if markedOnly { parts.append(L("已圈选")) }
        if clippedOnly { parts.append(L("选片夹")) }
        if let dates {
            parts.append([dates.lowerBound, dates.upperBound].map { $0.formatted(date: .numeric, time: .omitted) }.joined(separator: " – "))
        }
        if !search.isEmpty { parts.append(search) }
        if month == -1 { parts.append(L("今年")) }
        if month > 0 { parts.append(String(format: "%04d.%02d", month / 100, month % 100)) }
        if let group { parts.append(group.title) }
        if let stock { parts.append(FilmCatalog.recipe(id: stock).name) }
        if let paper { parts.append(paper.isEmpty ? L("未记录") : PaperCatalog.name(paper)) }
        if status != .all { parts.append(status == .remaining ? L("未全部导出") : L("已全部导出")) }
        return parts.joined(separator: " · ")
    }
}

struct AlbumFilterPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(SelectionClip.self) private var clip
    let rolls: [Roll]
    @State private var months = [Int]()
    @State var query: AlbumQuery
    @State var order: AlbumQuery.Order
    let cancel: () -> Void
    let apply: (AlbumQuery, AlbumQuery.Order) -> Void

    private var stocks: [FilmRecipe] {
        let used = Set(rolls.map { FilmCatalog.recipe(id: $0.filmId).id })
        return FilmCatalog.all.filter { used.contains($0.id) && (query.group == nil || $0.group == query.group) }
    }

    var body: some View {
        let (count, total) = query.totals(rolls, pending: model.hasUnexportedPrints)
        MarkDrawer(cancel: cancel) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("筛选胶卷")).drawerHeading()
                    Spacer()
                    Button { if query != AlbumQuery() { Haptics.shared.tick(); query = AlbumQuery() } } label: {
                        Text(L("清除筛选")).foregroundStyle(MarkII.lightGold).frame(minHeight: 44)
                    }.accessibilityIdentifier("filter.clear")
                }
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(MarkII.silver)
                    TextField(L("搜索卷名或胶片型号"), text: $query.search)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.done).accessibilityIdentifier("filter.search")
                    if !query.search.isEmpty {
                        Button { query.search = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }.accessibilityLabel(L("清除筛选"))
                    }
                }
                .padding(.leading, 12).frame(minHeight: 44)
                .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 7))
                HStack {
                    Text(L("拍摄时间"))
                    Spacer()
                    Picker(L("拍摄时间"), selection: $query.month) {
                        Text(L("全部")).tag(0)
                        Text(L("今年")).tag(-1)
                        ForEach(months, id: \.self) { month in
                            Text(String(format: "%04d / %02d", month / 100, month % 100)).tag(month)
                        }
                    }.labelsHidden().accessibilityIdentifier("filter.month")
                    .disabled(query.dates != nil)
                }.frame(minHeight: 44)
                let groups = FilmGroup.allCases
                MarkSegment(labels: [L("全部")] + groups.map(\.title),
                            selected: query.group.flatMap { groups.firstIndex(of: $0) }.map { $0 + 1 } ?? 0) { index in
                    query.group = index == 0 ? nil : groups[index - 1]
                    query.stock = nil
                    query.paper = nil
                }.accessibilityLabel(L("胶片类型")).accessibilityIdentifier("filter.group")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        stockButton(nil)
                        ForEach(stocks) { stock in stockButton(stock) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                if let id = query.stock {
                    let film = FilmCatalog.recipe(id: id)
                    let used = Set(rolls.filter { FilmCatalog.recipe(id: $0.filmId).id == id }.map(\.recordedPaper))
                    if !film.papers.isEmpty && (used.count > 1 || query.paper != nil) {
                        HStack {
                            Text(film.papers == PaperCatalog.cine ? L("电影印片") : L("显影相纸"))
                            Spacer()
                            Picker(L("胶卷信息"), selection: $query.paper) {
                                Text(L("全部")).tag(nil as String?)
                                ForEach((film.papers + [""]).filter { used.contains($0) || query.paper == $0 }, id: \.self) { id in
                                    Text(id.isEmpty ? L("未记录") : PaperCatalog.name(id)).tag(Optional(id))
                                }
                            }.labelsHidden().accessibilityIdentifier("filter.paper")
                        }.frame(minHeight: 44)
                    }
                }
                let statuses: [AlbumQuery.Status] = [.all, .remaining, .saved]
                TransferHeading(text: L("导出状态")).padding(.top, 6)
                MarkSegment(labels: [L("全部"), L("未全部导出"), L("已全部导出")],
                            selected: statuses.firstIndex(of: query.status) ?? 0) { query.status = statuses[$0] }
                    .accessibilityIdentifier("filter.export")
                TransferHeading(text: L("排序")).padding(.top, 6)
                let orders = AlbumQuery.Order.allCases
                let current = orders.firstIndex(of: order) ?? 0
                let labels = orders.map(\.title)
                let width = labels.map { ($0 as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 11, weight: .semibold)]).width }.max() ?? 0
                ViewThatFits(in: .horizontal) {
                    MarkSegment(labels: labels, selected: current) { order = orders[$0] }
                        .frame(minWidth: ceil(width + 7) * 4 + 6)
                    VStack(spacing: 0) {
                        ForEach([0, 2], id: \.self) { start in
                            MarkSegment(labels: Array(labels[start..<(start + 2)]), selected: current - start) {
                                order = orders[start + $0]
                            }
                        }
                    }
                }.accessibilityIdentifier("filter.order")
                Toggle(L("日期范围"), isOn: Binding(get: { query.dates != nil }, set: { enabled in
                    let today = Calendar.current.startOfDay(for: Date())
                    query.dates = enabled ? today...today : nil
                    if enabled { query.month = 0 }
                })).accessibilityIdentifier("filter.range")
                if let dates = query.dates {
                    HStack {
                        DatePicker(L("开始日期"), selection: Binding(get: { dates.lowerBound }, set: {
                            query.dates = $0...max($0, dates.upperBound)
                        }), displayedComponents: .date)
                        Text("–")
                        DatePicker(L("结束日期"), selection: Binding(get: { dates.upperBound }, set: {
                            query.dates = min($0, dates.lowerBound)...$0
                        }), displayedComponents: .date)
                    }.labelsHidden()
                }
                HStack {
                    Toggle(L("已圈选"), isOn: $query.markedOnly).accessibilityIdentifier("filter.marked")
                    Toggle(L("选片夹"), isOn: Binding(get: { query.clippedOnly }, set: {
                        query.clippedOnly = $0
                        query.clipIDs = $0 ? Set(clip.keys.map(\.frame)) : []
                    })).accessibilityIdentifier("filter.clip")
                }
            }
            .font(.system(size: 15)).pickerStyle(.menu).tint(MarkII.lightGold)
            .toggleStyle(MarkSwitch())
            .task(id: model.albumRevision) {
                let snapshot = rolls
                let available = await Task.detached(priority: .userInitiated) {
                    var values = Set<Int>()
                    for roll in snapshot {
                        for frame in roll.frames {
                            values.insert(AlbumQuery.day(frame.shotAt, zone: frame.imprintZone) / 100)
                        }
                    }
                    return values.sorted(by: >)
                }.value
                if !Task.isCancelled { months = available }
            }
            .onChange(of: query.month) { _, month in if month != 0 { query.dates = nil }; Haptics.shared.tick() }
        } actions: {
            HStack {
                Button(action: cancel) { MarkAction(L("取消"), primary: false) }
                Button { apply(query, order) } label: {
                    MarkAction(L("查看 \(count) 卷") + " · " + L("\(total) 张"))
                }.accessibilityIdentifier("filter.apply")
            }
        }
    }

    private func stockButton(_ film: FilmRecipe?) -> some View {
        let on = query.stock == film?.id
        return Button { if !on { Haptics.shared.tick(); query.stock = film?.id; query.paper = nil } } label: {
            VStack(spacing: 6) {
                if let film {
                    Cassette(film: film, height: 44)
                } else {
                    Image(systemName: "square.grid.2x2").frame(height: 44)
                }
                Text(film?.name ?? L("全部")).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.65)
            }
            .foregroundStyle(on ? MarkII.lightGold : MarkII.paper)
            .frame(width: 94, height: 84)
            .background(.white.opacity(on ? 0.09 : 0.025), in: RoundedRectangle(cornerRadius: 8))
            .overlay { if on { RoundedRectangle(cornerRadius: 8).stroke(MarkII.gold) } }
        }.accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("filter.stock." + (film?.id ?? "all"))
    }
}

extension Roll {
    var stockRecipe: FilmRecipe { FilmCatalog.recipe(id: filmId) }

    // A processing fallback cannot establish which paper a historical roll used.
    var recordedPaper: String { stockRecipe.papers.contains(paperId) ? paperId : "" }
    var printStock: String {
        if stockRecipe.papers.isEmpty { return L("反转片直扫") }
        return recordedPaper.isEmpty ? L("未记录") : PaperCatalog.name(recordedPaper)
    }
    var stockLine: String { stockRecipe.name + " · " + printStock }
    var albumSubtitle: String { albumName == nil ? printStock + " · ISO " + String(iso) : stockLine }
    var titleFont: Font {
        albumName == nil ? .custom("Georgia-Bold", size: 16) : .system(size: 16, weight: .bold, design: .serif)
    }
}

struct RollDetails: View {
    @AppStorage(PhotoAssignment.preferenceKey) private var assignmentsEnabled = false
    let roll: Roll
    var frames: [Frame] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Cassette(film: roll.stockRecipe, height: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text(roll.albumTitle).font(roll.titleFont).foregroundStyle(MarkII.paper)
                    if roll.albumName != nil {
                        Text(roll.stockRecipe.name).font(.custom("Georgia-Bold", size: 13))
                    }
                    Text("ISO " + String(roll.iso) + "  ·  " + L("\(roll.shotCount) 格") + "  ·  " + roll.stockRecipe.process.label)
                        .font(HalfType.mono(12)).foregroundStyle(MarkII.silver)
                }
            }
            if assignmentsEnabled, let assignment = roll.photoAssignment {
                Label(assignment.title, systemImage: "ticket").foregroundStyle(MarkII.lightGold)
                if assignment.prompts.count == 1 {
                    Text(assignment.prompts[0]).font(.subheadline)
                } else {
                    ForEach(frames) { frame in
                        if frame.index > 0, let line = assignment.prompt(at: frame.index - 1) {
                            Text(line).font(.subheadline)
                        }
                    }
                }
            }
            if !roll.labelInk.isEmpty {
                RollTape(name: nil, ink: roll.labelInk, seed: roll.pickupSeed)
                    .frame(width: 180, height: 60)
                    .rotationEffect(.degrees(-1.5))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            MarkII.line.frame(height: 0.5)
            if roll.stockRecipe.papers.isEmpty {
                Text(roll.printStock).foregroundStyle(MarkII.lightGold)
            } else {
                LabeledContent(roll.stockRecipe.papers == PaperCatalog.cine ? L("电影印片") : L("显影相纸")) {
                    Text(roll.printStock).foregroundStyle(MarkII.lightGold)
                }
            }
            Text(roll.shootingRange(locale: .current)).font(.footnote.monospacedDigit()).foregroundStyle(MarkII.silver)
            LabeledContent(L("颗粒"), value: roll.grain.title)
            if roll.stockRecipe.process == .bw || !roll.cameraFilter.isEmpty {
                LabeledContent(L("滤镜"), value: CameraFilter(rawValue: roll.cameraFilter)?.title ?? L("未记录"))
            }
            LabeledContent(L("日期印"), value: roll.dateStamp ? L("开") : L("关"))
            ForEach(frames) { frame in
                MarkII.line.frame(height: 0.5)
                HStack {
                    Text(L("第 \(frame.index) 格"))
                    Spacer()
                    Text(frame.shotAt, format: .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute().second())
                        .environment(\.timeZone, frame.imprintZone)
                }
                HStack {
                    if let iso = frame.iso, iso.isFinite, iso > 0 { Text(String(format: "ISO %.0f", iso)) }
                    if let t = frame.shutter, t.isFinite, t > 0 {
                        Text(t < 0.5 ? String(format: "1/%.0f s", 1/t) : String(format: "%.2f s", t))
                    }
                    if let format = frame.captureFormat {
                        Text(verbatim: format.rawValue).foregroundStyle(MarkII.lightGold)
                    }
                }.font(HalfType.mono(12)).foregroundStyle(MarkII.silver)
                if let second = frame.secondExposure, let format = second.captureFormat {
                    HStack {
                        Text(verbatim: "MX 2/2")
                        if let iso = second.iso, iso.isFinite, iso > 0 { Text(String(format: "ISO %.0f", iso)) }
                        if let t = second.shutter, t.isFinite, t > 0 {
                            Text(t < 0.5 ? String(format: "1/%.0f s", 1/t) : String(format: "%.2f s", t))
                        }
                        Text(verbatim: format.rawValue).foregroundStyle(MarkII.lightGold)
                    }.font(HalfType.mono(12)).foregroundStyle(MarkII.silver)
                }
            }
            MarkII.line.frame(height: 0.5)
        }.font(.system(size: 14)).foregroundStyle(MarkII.paper)
    }
}

struct ArchivePanel: View {
    @Environment(AppModel.self) private var model
    let roll: Roll?
    let dismiss: () -> Void
    @State private var password = ""
    @State private var confirmation = ""
    @State private var source: URL?
    @State private var target: URL?
    @State private var importing = false
    @State private var busy = false
    @State private var message = ""
    @State private var finished = false

    var body: some View {
        MarkDrawer(busy: busy, cancel: dismiss) {
            VStack(alignment: .leading, spacing: 12) {
                Text(roll == nil ? L("恢复单卷归档") : L("单卷归档"))
                    .drawerHeading()
                TransferGroup {
                    if let roll {
                        HStack(spacing: 14) {
                            Cassette(film: FilmCatalog.recipe(id: roll.filmId), height: 45)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(roll.albumTitle).font(roll.titleFont)
                                Text(roll.albumSubtitle).font(.caption).foregroundStyle(MarkII.silver)
                                Text(L("\(roll.frames.count) 格")).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Button { Haptics.shared.chrome(); importing = true } label: {
                            TransferLink(title: source?.lastPathComponent ?? L("选择归档文件"))
                        }.accessibilityIdentifier("archive.pick")
                    }
                } footer: {
                    Text(roll == nil ? L("恢复为已显影胶卷，不覆盖本机胶卷。导出记录将重置。")
                                     : L("归档包含底片、成片和胶卷参数。请妥善保管密码，遗忘后无法恢复。"))
                }
                if !finished {
                    TransferGroup {
                        TransferField(L("归档密码"), text: $password)
                            .accessibilityIdentifier("archive.password")
                        if roll != nil {
                            TransferField(L("再次输入密码"), text: $confirmation)
                                .accessibilityIdentifier("archive.confirm")
                        }
                    } footer: {
                        if roll != nil {
                            Text(!confirmation.isEmpty && confirmation != password ? L("两次密码不一致") : L("请设置至少 8 位密码"))
                        }
                    }
                }
                if !message.isEmpty { Text(message).foregroundStyle(finished ? MarkII.lightGold : MarkII.paper) }
            }
        } actions: {
            HStack(spacing: 10) {
                if !finished && !busy {
                    Button { Haptics.shared.chrome(); dismiss() } label: { MarkAction(L("取消"), primary: false) }
                }
                if busy {
                    ProgressView().frame(maxWidth: .infinity)
                } else if finished {
                    Button { dismiss() } label: { MarkAction(L("完成")) }
                } else {
                    Button {
                        busy = true
                        message = ""
                        Haptics.shared.chrome()
                        Task { await run() }
                    } label: { MarkAction(roll == nil ? L("恢复胶卷") : L("保存到文件"), primary: valid && !model.exportBusy) }
                    .disabled(!valid || model.exportBusy)
                    .opacity(valid && !model.exportBusy ? 1 : 0.74)
                    .accessibilityIdentifier("archive.run")
                }
            }
        }
        .tint(MarkII.lightGold)
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "halfcam") ?? .data]) { result in
            switch result {
            case .success(let url):
                source = url
                message = ""
            case .failure:
                source = nil
                message = L("无法读取归档文件")
                Haptics.shared.failure()
            }
        }
        .sheet(isPresented: Binding(get: { target != nil }, set: { if !$0 { cleanup() } })) {
            if let target {
                ArchiveDestination(url: target) { saved in
                    if saved { success(L("归档已保存")) }
                    cleanup()
                }
            }
        }
        .onDisappear { if !busy { cleanup() } }
    }

    private var valid: Bool {
        guard password.utf8.count <= 1024 else { return false }
        if roll == nil { return source != nil && !password.isEmpty }
        return password.count >= 8 && password == confirmation
    }

    private func cleanup() {
        if let target { try? FileManager.default.removeItem(at: target.deletingLastPathComponent()) }
        target = nil
    }

    private func success(_ text: String) {
        Haptics.shared.latch()
        password = ""
        confirmation = ""
        message = text
        finished = true
    }

    private func run() async {
        defer { busy = false }
        do {
            if let roll {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                let url = dir.appendingPathComponent("HALF CAM - \(roll.id.uuidString.prefix(8)).halfcam")
                do {
                    try await model.archiveRoll(roll.id, password: password, to: url)
                    target = url
                } catch {
                    try? FileManager.default.removeItem(at: dir)
                    throw error
                }
            } else if let source {
                try await model.restoreArchive(source, password: password)
                success(L("胶卷已恢复到相册"))
            }
        } catch {
            Haptics.shared.failure()
            switch error {
            case RollArchive.Failure.duplicate: message = L("这卷已在本机，未覆盖")
            case RollArchive.Failure.write, CocoaError.fileWriteOutOfSpace: message = L("记录保存失败，请检查存储空间")
            default: message = roll == nil ? L("请检查密码和归档文件是否完整") : L("归档失败，请检查原件和存储空间")
            }
        }
    }
}

struct ArchiveDestination: UIViewControllerRepresentable {
    let url: URL
    let completion: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completion: (Bool) -> Void
        init(_ completion: @escaping (Bool) -> Void) { self.completion = completion }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(false) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completion(!urls.isEmpty)
        }
    }
}

struct RollOptions<Actions: View>: View {
    @Environment(AppModel.self) private var model
    let roll: Roll
    let close: () -> Void
    let archive: () -> Void
    let contact: () -> Void
    let pick: () -> Void
    @ViewBuilder var actions: Actions
    @State private var editing = false
    @State private var draft = ""
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        MarkDrawer(cancel: close) {
            VStack(alignment: .leading, spacing: 12) {
                if !editing { RollDetails(roll: roll) }
                if editing {
                    Text(L("胶卷命名")).drawerHeading()
                    TextField(L("留空恢复胶片名"), text: $draft)
                        .focused($focused).submitLabel(.done).onSubmit(save)
                        .modifier(TransferInset()).accessibilityIdentifier("album.name")
                    Text(failed ? L("记录保存失败，请检查存储空间") : L("最多 36 个字符，留空恢复胶片名。"))
                        .font(.system(size: 12)).foregroundStyle(MarkII.muted)
                } else {
                    VStack(spacing: 0) {
                        if !roll.isTutorial {
                            Button {
                                draft = roll.albumName ?? ""
                                editing = true
                                focused = true
                                Haptics.shared.chrome()
                            } label: { TransferLink(title: L("胶卷命名")) }
                        }
                        if !model.isOnboarding {
                            Button(action: pick) { TransferLink(title: L("加入选片夹")) }
                                .accessibilityIdentifier("clip.start")
                        }
                        Button { Haptics.shared.chrome(); contact() } label: { TransferLink(title: L("整卷接触印样"), tool: .contact) }
                            .accessibilityIdentifier("album.contact")
                            .disabled(model.exportBusy).opacity(model.exportBusy ? 0.45 : 1)
                        if !roll.isTutorial {
                            Button { Haptics.shared.chrome(); archive() } label: { TransferLink(title: L("单卷归档")) }
                                .disabled(model.exportBusy).opacity(model.exportBusy ? 0.45 : 1)
                        }
                    }
                }
            }
        } actions: {
            if !editing { actions }
            HStack(spacing: 10) {
                Button { Haptics.shared.chrome(); close() } label: { MarkAction(L("取消"), primary: false) }
                if editing { Button(action: save) { MarkAction(L("保存")) } }
            }
        }
    }

    private func save() {
        if model.renameAlbumRoll(roll.id, to: draft) {
            Haptics.shared.latch()
            close()
        } else {
            failed = true
            Haptics.shared.failure()
        }
    }
}
