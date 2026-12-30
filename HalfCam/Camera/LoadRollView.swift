import SwiftUI
import Vision

// One pending cassette per stock. Keep the same UUID from the first label
// through successful loading so the tear and placement never jump.
struct ShelfLabel: Codable, Equatable {
    let id: UUID
    let name: String
    let ink: [Data]

    static func key(_ stock: String) -> String { "halfcam.shelfLabel." + stock }

    static func restore(_ stock: String, defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: key(stock)),
              let value = try? PropertyListDecoder().decode(Self.self, from: data) else { return nil }
        return value
    }

    static func save(_ stock: String, id: UUID, name: String, ink: [Data],
                     defaults: UserDefaults = .standard) -> Self? {
        let title = Roll.normalizedName(name) ?? ""
        guard !title.isEmpty || !ink.isEmpty else {
            defaults.removeObject(forKey: key(stock))
            return nil
        }
        let value = Self(id: id, name: title, ink: ink)
        if let data = try? PropertyListEncoder().encode(value) { defaults.set(data, forKey: key(stock)) }
        return value
    }

    static func consume(_ stock: String, id: UUID, defaults: UserDefaults = .standard) {
        guard restore(stock, defaults: defaults)?.id == id else { return }
        defaults.removeObject(forKey: key(stock))
    }
}

struct LoadRollView: View {
    @Binding var insertion: RollInsertion?
    let close: () -> Void
    let onLoaded: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(PhotoAssignment.preferenceKey) private var assignmentsEnabled = false
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected = "kodak_portra_400"
    @State private var grain: GrainLevel = .medium
    @State private var dateStamp = false
    @State private var paperId = "kodak_portra_endura"
    @State private var cameraFilter = ""
    @State private var shelfLabels: [String: ShelfLabel] = [:]
    @State private var emptyID = UUID()
    private var draftID: UUID { shelfLabels[selected]?.id ?? emptyID }
    private var labelName: String { shelfLabels[selected]?.name ?? "" }
    private var labelInk: [Data] { shelfLabels[selected]?.ink ?? [] }
    @State private var editingLabel = false
    @State private var choosingAssignment = false
    @State private var assignment: PhotoAssignment?
    @State private var capacity = 12
    @State private var group: FilmGroup?
    @State private var previewIndex: Int?
    @State private var inserting = false
    @State private var authorizing = false
    @State private var insertionTask: Task<Void, Never>?
    @State private var sampleIndex: Int?
    @State private var adjusting = false
    @State private var comparing = false
    @State private var enlarged = false
    @State private var initialized = false
    @State private var samples: [URL] = []

    private static let shelf: [FilmRecipe] = {
        let first = ["kodak_gold_200", "kodak_portra_400", "fujifilm_xtra_400"]
        return first.map(FilmCatalog.recipe(id:)) + FilmGroup.allCases.flatMap {
            FilmCatalog.films(in: $0).filter { !first.contains($0.id) }
        }
    }()

    private var film: FilmRecipe { FilmCatalog.recipe(id: selected) }
    private var choices: [FilmRecipe] {
        guard let group else { return Self.shelf }
        return Self.shelf.filter { $0.group == group }
    }
    private var index: Int { choices.firstIndex { $0.id == selected } ?? 0 }
    private var covered: Bool { model.showPaywall || adjusting || comparing || enlarged || sampleIndex != nil || inserting || authorizing }

    var body: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            ZStack {
                VStack(spacing: 0) {
                    MarkHeader(title: L("装入胶卷"), close: close) {
                        LoadQuota()
                    }
                    if layout.split {
                        splitContent(layout)
                    } else {
                        if !layout.short { rack(layout) }
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 0) {
                                if layout.short { rack(layout) }
                                filmPreview(layout)
                                tuning(layout)
                            }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        commit(layout).reserveFeedbackSpace()
                    }
                }
                .padding(.horizontal, 0)
                .coveredByModal(covered)
                if adjusting {
                    MarkDrawer(cancel: { adjusting = false }) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("成像调校")).drawerHeading()
                            adjustments
                        }
                    } actions: {
                        Button { adjusting = false } label: { MarkAction(L("完成")) }
                    }
                }
                if comparing {
                    FilmComparison(original: film, paper: paperId, close: { comparing = false }) { choice, paper in
                        if group != nil { group = choice.group }
                        selectFilm(choice)
                        paperId = paper
                        comparing = false
                    }
                    .transition(.opacity)
                }
                if enlarged { labels }
                if sampleIndex != nil { FilmSampleLightbox(urls: samples, index: $sampleIndex) }
                if model.showPaywall {
                    PaywallView { requested in
                        if let requested, model.canUseCapacity(requested) { capacity = requested }
                    }
                }
            }
            .blocksFeedback(comparing || enlarged || sampleIndex != nil || inserting || authorizing || editingLabel)
            .modifier(FeedbackHost(loader: true))
        }
        .background { MarkSurface().ignoresSafeArea() }
        .foregroundStyle(MarkII.paper)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .environment(\.locale, model.language.locale)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            for stock in Self.shelf {
                guard let label = ShelfLabel.restore(stock.id) else { continue }
                if model.rolls.contains(where: { $0.id == label.id }) {
                    // A previous load committed before the draft could be cleared.
                    ShelfLabel.consume(stock.id, id: label.id)
                } else {
                    shelfLabels[stock.id] = label
                }
            }
            dateStamp = UserDefaults.standard.bool(forKey: "film.dateStamp")
            syncFilmDefaults()
            model.rolloverMonth()
            capacity = model.defaultCapacity
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                model.camera.refreshAuthorizationState()
                model.prepareRollIndex(whenIdle: true)
            } else {
                if phase == .background { insertionTask?.cancel() }
                model.cancelRollIndexPreparation()
            }
        }
        .onChange(of: model.tier) { _, _ in
            model.syncSkipGrant()
            if !model.canUseCapacity(capacity) { capacity = model.defaultCapacity }
        }
        .onDisappear { model.cancelRollIndexPreparation() }
        .onDisappear { insertionTask?.cancel() }
        .onChange(of: model.showDarkbox) { _, on in if on && !inserting && !model.showPaywall { close() } }
    }

    private func splitContent(_ layout: MarkLayout) -> some View {
        let panes = layout.wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return panes {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    rack(layout)
                    filmPreview(layout)
                }
                .frame(maxWidth: 580)
                .frame(maxWidth: .infinity)
            }.scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(width: layout.compactSpread ? layout.midX : nil,
                       height: layout.desk ? layout.upperPane : nil)
            if layout.desk { Color.clear.frame(height: 28) }
            else if layout.wide { MarkII.line.frame(width: 1) }
            else { MarkII.line.frame(height: 1) }
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    tuning(layout).padding(.top, layout.short ? 10 : 28)
                }.scrollBounceBehavior(.basedOnSize)
                commit(layout).reserveFeedbackSpace()
            }
            .frame(maxWidth: 570)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.15))
        }
    }

    private func previewSizes(_ layout: MarkLayout) -> (rack: CGFloat, samples: CGFloat) {
        if layout.desk { return (164, 80) }
        if layout.split { return layout.short ? (178, 84) : (248, 108) }
        if layout.short { return (162, 80) }
        // Give taller phones more room for both the cassette and the sample strip.
        let extra = min(1, max(0, (layout.size.height - 760) / 90))
        return (212 + 28 * extra, 94 + 14 * extra)
    }

    private func rack(_ layout: MarkLayout) -> some View {
        let compact = layout.size.height < 780 && !layout.wide || layout.desk
        let groupIndex = group.flatMap { FilmGroup.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        // Keep the shelf geometry independent of the preview and its loading state.
        let rackH = previewSizes(layout).rack
        return VStack(alignment: .leading, spacing: compact ? 3 : 7) {
            MarkSegment(labels: [L("全部")] + FilmGroup.allCases.map(\.title), selected: groupIndex) { i in
                group = i == 0 ? nil : FilmGroup.allCases[i - 1]
                if !choices.contains(where: { $0.id == selected }), let first = choices.first { selectFilm(first) }
            }
            CassetteRack(films: choices, index: index, height: rackH, spread: layout.split || layout.outer,
                         labels: shelfLabels, preview: $previewIndex) { next in
                if next.id == selected { Haptics.shared.latch(); enlarged = true }
                else { selectFilm(next) }
            }
            .id(group)
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, compact ? 5 : 12)
        .padding(.bottom, compact ? 3 : 7)
    }

    private func filmPreview(_ layout: MarkLayout) -> some View {
        let compact = layout.size.height < 780 && !layout.wide || layout.desk
        return VStack(alignment: .leading, spacing: compact ? 3 : 7) {
            Button { Haptics.shared.chrome(); comparing = true } label: {
                VStack(alignment: .leading, spacing: compact ? 3 : 5) {
                    let name = Text(film.name).font(.custom("Georgia-Bold", size: compact ? 17 : 19))
                    let iso = Text(verbatim: "ISO \(film.iso)").font(HalfType.mono(11, weight: .semibold))
                        .foregroundStyle(MarkII.lightGold)
                    let position = Text(verbatim: "\(MarkII.number((previewIndex ?? index) + 1)) / \(MarkII.number(choices.count))")
                        .font(HalfType.mono(10)).foregroundStyle(MarkII.muted)
                    if typeSize.isAccessibilitySize {
                        name.dynamicTypeSize(...DynamicTypeSize.accessibility1)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 7) { iso; position }
                    } else {
                        HStack(spacing: 7) {
                            name.lineLimit(1).minimumScaleFactor(0.70)
                            Spacer(minLength: 0)
                            iso
                            position
                        }
                    }
                    Text(LKey(film.subtitle)).font(.system(size: compact ? 13 : 14))
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 7) {
                        if !typeSize.isAccessibilitySize {
                            ComparisonPrint(key: film.proofKey(paperId), crop: CGRect(x: 360, y: 722, width: 720, height: 76))
                                .frame(width: 112, height: 12).clipShape(RoundedRectangle(cornerRadius: 2))
                                .accessibilityHidden(true)
                        }
                        if !samples.isEmpty {
                            Text(L("实拍样片")).font(.caption2.weight(.medium))
                                .foregroundStyle(MarkII.silver).lineLimit(typeSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.8)
                        }
                        Spacer(minLength: 2)
                        Text(L("同图对比") + "  ›").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(MarkII.lightGold).lineLimit(1).minimumScaleFactor(0.8)
                    }.frame(minHeight: 20)
                }.multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("load.compare")
            let h = previewSizes(layout).samples
            if samples.isEmpty && film.id != "hc3_kumi400" {
                Button { Haptics.shared.chrome(); comparing = true } label: {
                    ComparisonPrint(key: film.proofKey(paperId), crop: CGRect(x: 0, y: 0, width: 1200, height: 800))
                        .frame(width: h * 1.5, height: h).clipShape(RoundedRectangle(cornerRadius: 2))
                        .frame(maxWidth: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(L("同图对比"))
            } else if !samples.isEmpty {
                FilmSampleStrip(urls: samples, height: h) { sampleIndex = $0 }
                    .accessibilityElement(children: .contain).accessibilityLabel(L("实拍样片"))
            }
        }
        .padding(.horizontal, layout.margin)
        .padding(.bottom, compact ? 4 : 10)
    }

    private func tuning(_ layout: MarkLayout) -> some View {
        let compact = !layout.split && layout.size.height < 780
        let row: CGFloat = compact ? 46 : 50
        let optionHeight: CGFloat = layout.short ? 44 : (compact ? 48 : MarkSpacing.row)
        return VStack(spacing: 0) {
            if layout.size.width < 360 || layout.compactSpread {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("格数")).font(.footnote.weight(.medium)).foregroundStyle(MarkII.silver)
                    capacities
                }
            } else {
                item(L("格数"), height: row + 6) { capacities }
            }
            if layout.split && !layout.short && !layout.desk {
                Text(L("成像调校")).font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarkII.lightGold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, MarkSpacing.section).padding(.bottom, 4)
                adjustments
            } else {
                Button {
                    Haptics.shared.chrome()
                    adjusting = true
                } label: {
                    HStack(spacing: 12) {
                        Text(L("成像调校")).font(.subheadline.weight(.medium)).layoutPriority(1)
                        Spacer(minLength: 0)
                        Text(summary).font(.footnote).foregroundStyle(MarkII.silver)
                            .multilineTextAlignment(.trailing)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(MarkII.silver)
                    }
                    .padding(.vertical, 8).frame(minHeight: optionHeight).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("load.adjustments")
            }
            if assignmentsEnabled {
                Button { choosingAssignment = true } label: {
                    HStack {
                        Label(L("摄影委托"), systemImage: "ticket").font(.subheadline)
                        Spacer()
                        Text(assignment?.title ?? L("自由拍摄")).font(.footnote)
                            .foregroundStyle(assignment == nil ? MarkII.silver : MarkII.lightGold)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(MarkII.silver)
                    }.frame(minHeight: optionHeight).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("load.assignment")
                .sheet(isPresented: $choosingAssignment) { AssignmentSheet(selection: $assignment) }
            }
            Button { editingLabel = true } label: {
                HStack {
                    Label(L("胶卷标签"), systemImage: "pencil").font(.subheadline)
                    Spacer()
                    Text(labelName).lineLimit(1).font(.footnote).foregroundStyle(MarkII.silver)
                    if !labelInk.isEmpty { RollTape(name: nil, ink: labelInk, seed: draftID.paperSeed).frame(width: 90, height: 30).rotationEffect(.degrees(-2)) }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(MarkII.silver)
                }.frame(minHeight: optionHeight).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("load.label")
            .sheet(isPresented: $editingLabel) {
                let stock = selected
                let id = draftID
                LabelEditor(film: film, name: labelName, ink: labelInk, seed: id.paperSeed) { name, ink in
                    shelfLabels[stock] = ShelfLabel.save(stock, id: id, name: name, ink: ink)
                    emptyID = UUID()
                }
            }
        }
        .padding(.horizontal, layout.margin)
    }

    private var summary: String {
        var values = [film.papers.isEmpty ? L("反转片直扫") : PaperCatalog.name(paperId), grain.title]
        if film.process == .bw, let filter = CameraFilter(rawValue: cameraFilter), filter != .none {
            values.append(filter.title)
        }
        if dateStamp { values.append(L("日期印")) }
        return values.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var adjustments: some View {
        let row = MarkSpacing.row
        return VStack(spacing: 0) {
            if film.papers.count > 1 {
                item(film.papers == PaperCatalog.cine ? L("电影印片") : L("显影相纸"), height: row) {
                    MarkSegment(labels: film.papers.map(PaperCatalog.name), selected: film.papers.firstIndex(of: paperId) ?? 0) {
                        paperId = film.papers[$0]
                    }
                }
            }
            Text((film.papers.count == 1 ? PaperCatalog.name(paperId) + " · " : "") + film.printNote(paperId))
                .font(.system(size: 12)).foregroundStyle(MarkII.silver)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
            Divider().overlay(MarkII.line)
            item(L("颗粒"), height: row) {
                MarkSegment(labels: GrainLevel.allCases.map(\.title), selected: GrainLevel.allCases.firstIndex(of: grain) ?? 2) {
                    grain = GrainLevel.allCases[$0]
                }
            }
            if film.process == .bw {
                item(L("滤镜"), height: row) {
                    MarkSegment(labels: CameraFilter.allCases.map(\.title),
                                selected: CameraFilter.allCases.firstIndex { $0.rawValue == cameraFilter } ?? 0) {
                        cameraFilter = CameraFilter.allCases[$0].rawValue
                    }
                }
                if cameraFilter == CameraFilter.green.rawValue {
                    Text(L("W58 绿镜 · 绿叶更亮，红色更深。"))
                        .font(.footnote).foregroundStyle(MarkII.silver)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                }
            }
            Toggle(L("日期印"), isOn: $dateStamp).font(.subheadline.weight(.medium))
                .accessibilityIdentifier("load.dateStamp")
                .toggleStyle(MarkSwitch()).frame(minHeight: row)
        }
    }

    private func item<Content: View>(_ title: String, height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 7) {
            Text(title).font(.system(size: 14, weight: .medium))
                .lineLimit(2).minimumScaleFactor(0.73)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 56, alignment: .leading)
            content()
        }
        .frame(minHeight: height)
        .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.5) }
    }

    private var capacities: some View {
        HStack(spacing: 0) {
            ForEach(AppConst.capacities, id: \.self) { n in
                let on = capacity == n
                let allowed = model.canUseCapacity(n)
                Button {
                    guard !on else { return }
                    if allowed { capacity = n } else { model.openMembership(capacity: n) }
                    Haptics.shared.chrome()
                } label: {
                    VStack(spacing: 1) {
                        Text(verbatim: "\(n)").font(HalfType.mono(14, weight: .bold))
                        Text(allowed ? L("格") : (n <= 36 ? L("年卡") : L("买断")))
                            .font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(on ? MarkII.ink : allowed ? MarkII.silver : MarkII.lightGold)
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .foregroundStyle(on ? MarkII.ink : MarkII.paper)
                    .background(on ? MarkII.paper : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .frame(height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("load.capacity.\(n)")
            }
        }
        .padding(.horizontal, 3)
        .background(.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(MarkII.line))
    }

    private func commit(_ layout: MarkLayout) -> some View {
        let range = AppConst.waitRange(capacity: capacity)
        let wait = "\(range.lowerBound)–\(range.upperBound)"
        return VStack(spacing: 8) {
            Text(needsPermission ? L("打开相机权限") :
                 L("\(capacity / 2) 张对页") + "   ·   " + L("约 \(wait) 分钟取件"))
                .font(.system(size: 12)).foregroundStyle(needsPermission ? MarkII.lightGold : MarkII.silver)
                .multilineTextAlignment(.center)
            Button(action: tapInsert) { MarkAction(insertTitle, height: layout.short ? 46 : MarkSpacing.action) }
                .buttonStyle(.plain).disabled(inserting).accessibilityIdentifier("load.insert")
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, 9).padding(.bottom, layout.short ? 10 : 14)
        .background { MarkII.black.opacity(0.98).ignoresSafeArea(edges: .bottom) }
        .overlay(alignment: .top) { MarkII.line.frame(height: 0.5) }
    }

    private var needsPermission: Bool { model.camera.cameraDenied && model.canLoadRoll }

    private var insertTitle: String {
        if model.quotaExhausted { return L("本月额度已用完 · 查看会员") }
        if !model.canLoadRoll { return L("记录读取失败，请保留 App 并重试") }
        if needsPermission { return L("前往设置") }
        return L("装入 \(capacity) 格")
    }

    private func selectFilm(_ choice: FilmRecipe) {
        guard choice.id != selected else { return }
        selected = choice.id
        sampleIndex = nil
        syncFilmDefaults()
        Soundboard.shared.play("dial")
    }

    private func syncFilmDefaults() {
        let saved = UserDefaults.standard.dictionary(forKey: "film.settings." + film.id)
        paperId = (saved?["paper"] as? String).flatMap { film.papers.contains($0) ? $0 : nil } ?? film.defaultPaperId
        grain = (saved?["grain"] as? String).flatMap(GrainLevel.init(rawValue:)) ?? film.grain
        cameraFilter = film.process == .bw ? CameraFilter(rawValue: saved?["filter"] as? String ?? "")?.rawValue ?? "" : ""
        samples = FilmSamples.urls(for: selected)
    }

    private func tapInsert() {
        guard !inserting, !authorizing, previewIndex == nil else { return }
        model.rolloverMonth()
        if model.quotaExhausted || !model.canUseCapacity(capacity) {
            Haptics.shared.chrome()
            model.openMembership(capacity: capacity)
            return
        }
        guard model.canLoadRoll else { Haptics.shared.failure(); return }
        if needsPermission {
            Haptics.shared.chrome()
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            return
        }
        authorizing = true
        Haptics.shared.chrome()
        insertionTask = Task { @MainActor in
            defer { insertionTask = nil }
            let authorized = await model.camera.ensureAuthorized()
            authorizing = false
            guard !Task.isCancelled, authorized, !model.showDarkbox else { return }
            inserting = true
            model.prepareRollIndex()
            defer { model.cancelRollIndexPreparation() }
            let cassette = RollInsertion(film: film, name: labelName, ink: labelInk, seed: draftID.paperSeed)
            guard await RollInsertion.play($insertion, reduced: reduceMotion, cassette: cassette, active: {
                scenePhase != .background && !model.showDarkbox && model.currentRoll == nil
            }) else {
                insertion = nil
                inserting = false
                return
            }
            let commit = PerformanceTrace.begin("RollInsertionCommit")
            let loaded = await model.loadRoll(film: film, grain: grain, leak: .off, dateStamp: dateStamp,
                                 paperId: paperId, cameraFilter: cameraFilter, capacity: capacity, name: labelName, ink: labelInk,
                                 assignmentID: assignmentsEnabled ? assignment?.id : nil, needsLatchFeedback: insertion == nil, rollID: draftID)
            PerformanceTrace.end("RollInsertionCommit", commit)
            guard loaded else {
                inserting = false
                Haptics.shared.failure()
                insertion = nil
                return
            }
            ShelfLabel.consume(film.id, id: draftID)
            UserDefaults.standard.set(["paper": paperId, "grain": grain.rawValue, "filter": cameraFilter],
                                      forKey: "film.settings." + film.id)
            UserDefaults.standard.set(dateStamp, forKey: "film.dateStamp")
            onLoaded()
        }
    }

    private var labels: some View {
        VStack(spacing: 0) {
            MarkHeader(title: film.name, film: true, close: { enlarged = false }) { EmptyView() }
            TabView(selection: Binding(get: { selected }, set: { id in
                guard id != selected else { return }
                Haptics.shared.pair()
                selectFilm(FilmCatalog.recipe(id: id))
            })) {
                ForEach(choices) { choice in
                    GeometryReader { geo in
                        Cassette(film: choice, height: min(geo.size.width, geo.size.height * 0.83, 430))
                            .shelfLabel(shelfLabels[choice.id])
                            .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    }
                    .contentShape(Rectangle()).onTapGesture { Haptics.shared.latch(); enlarged = false }.tag(choice.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            Text(film.group.title + "    ·    ISO \(film.iso)    ·    " + film.process.label)
                .font(HalfType.mono(13)).foregroundStyle(MarkII.silver)
            Text(verbatim: "\(MarkII.number(index + 1)) / \(MarkII.number(choices.count))")
                .font(HalfType.mono(12)).padding(.vertical, 18)
        }
        .background { MarkSurface(material: .album).ignoresSafeArea() }
    }
}


private struct LoadQuota: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let limit = model.monthlyLimit
        let left = limit.map { max(0, $0 - model.loadsThisMonth) }
        let balance = left.map { L("余 \($0) 卷") } ?? L("不限卷")
        let detail = left.map { L("本月剩余 \($0) 卷") } ?? L("每月不限卷")
        return Button { Haptics.shared.chrome(); model.openMembership() } label: {
            HStack(spacing: 4) {
                Text(balance).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle((left ?? 2) <= 1 ? Color(hex: 0xffaa64) : MarkII.lightGold)
            .lineLimit(1).minimumScaleFactor(0.82)
            .padding(.horizontal, 9).frame(height: 27)
            .background(.black.opacity(0.34), in: Capsule())
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("会员"))
        .accessibilityValue(model.tier.title + " · " + detail)
        .accessibilityIdentifier("load.membership")
    }
}

struct RackGeometry {
    let filmCount: Int
    let spread: Bool
    let position: CGFloat
    var count: CGFloat { CGFloat(filmCount) }
    // Three visible centers keep the selected stock prominent across filters.
    var pitchFraction: CGFloat { spread ? 0.32 : 0.36 }

    func cassetteHeight(width: CGFloat, height: CGFloat) -> CGFloat {
        min(height * 0.92, width * pitchFraction * 1.36 * 485 / 410)
    }

    // Keep a continuous position across the seam. Only wrap the displayed slots.
    func distance(_ i: Int) -> CGFloat {
        let d = CGFloat(i) - position
        return d - (d / count).rounded() * count
    }

    func wrapped(_ value: CGFloat) -> Int {
        let n = Int(value.rounded()) % filmCount
        return n < 0 ? n + filmCount : n
    }

    // Measure velocity in slots per second, independent of window size and filter.
    func target(from origin: CGFloat, end: CGFloat, velocity: CGFloat, idle: TimeInterval) -> CGFloat {
        let limit: CGFloat = abs(end - origin) < 1.25 ? 0.24 : 1.25
        let glide = idle < 0.075 ? min(limit, max(-limit, velocity * 0.09)) : 0
        return (end + glide).rounded()
    }
}

private struct CassetteRack: View {
    let films: [FilmRecipe]
    let index: Int
    let height: CGFloat
    let spread: Bool
    let labels: [String: ShelfLabel]
    @Binding var preview: Int?
    var select: (FilmRecipe) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: CGFloat = 0
    @State private var origin: CGFloat?
    @State private var lastMotion: CFTimeInterval = 0
    @State private var snapping: DisplayCoast?

    private var rack: RackGeometry {
        RackGeometry(filmCount: films.count, spread: spread, position: position)
    }

    var body: some View {
        GeometryReader { geo in
            let pitch = max(1, geo.size.width * rack.pitchFraction)
            let size = rack.cassetteHeight(width: geo.size.width, height: height)
            ZStack {
                shelf
                ForEach(films.indices.filter { abs(rack.distance($0)) < 0.5 / rack.pitchFraction + 0.6 }, id: \.self) { i in
                    let dx = rack.distance(i)
                    let depth = abs(dx)
                    let opacity = min(1, max(0, rack.count / 2 - depth))
                    Button { choose(i) } label: {
                        Cassette(film: films[i], height: size)
                            .shelfLabel(labels[films[i].id])
                            .scaleEffect(1 - 0.34 * min(1, depth))
                            .colorMultiply(Color(white: 1 - 0.30 * min(1.5, depth)))
                            .offset(x: size * 410 / 485 * 0.08)
                            .frame(width: pitch, height: height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(opacity)
                    .allowsHitTesting(opacity > 0.1)
                    .accessibilityLabel(films[i].name)
                    .accessibilityHint(i == index ? L("查看卷标") : "")
                    .accessibilityAddTraits(i == index ? .isSelected : [])
                    .accessibilityIdentifier("load.stock." + films[i].id)
                    .accessibilityHidden(opacity < 0.1 || depth * rack.pitchFraction > 0.5)
                    .position(x: geo.size.width / 2 + dx * pitch, y: height / 2 + min(depth, 2) * 5)
                    .zIndex(4 - depth)
                }
            }
            .overlay(alignment: .bottom) {
                Image(systemName: "arrowtriangle.up.fill").resizable().frame(width: 12, height: 7)
                    .foregroundStyle(MarkII.lightGold).allowsHitTesting(false)
            }
            .contentShape(Rectangle()).clipped()
            .overlay {
                RackInput { x in
                    let slot = rack.wrapped(position + x / pitch)
                    guard abs(rack.distance(slot) - x / pitch) <= 0.5, abs(rack.distance(slot)) < rack.count / 2 else { return }
                    choose(slot)
                } pan: { pan($0, pitch: pitch) }
                .accessibilityHidden(true)
            }
        }
        .frame(height: height)
        .onChange(of: index, initial: true) { _, _ in reset() }
        .onDisappear { reset() }
    }

    private var shelf: some View {
        ZStack {
            EllipticalGradient(colors: [Color(hex: 0xb28b50).opacity(0.20), .clear],
                               center: .bottom, startRadiusFraction: 0, endRadiusFraction: 0.76)
            LinearGradient(colors: [.clear, .black.opacity(0.2)], startPoint: UnitPoint(x: 0.5, y: 0.85), endPoint: .bottom)
            Canvas { context, size in
                for x in stride(from: CGFloat.zero, to: size.width, by: 10) {
                    context.fill(Path(CGRect(x: x, y: size.height - 5, width: 1, height: 4)), with: .color(MarkII.paper.opacity(0.2)))
                }
                context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(MarkII.silver.opacity(0.35)))
            }
        }
        .allowsHitTesting(false)
    }

    private func choose(_ i: Int) {
        guard origin == nil else { return }
        if i == index && snapping == nil { select(films[i]) }
        else { settle((position + rack.distance(i)).rounded()) }
    }

    private func pan(_ gesture: UIPanGestureRecognizer, pitch: CGFloat) {
        switch gesture.state {
        case .began:
            InteractionMonitor.shared.begin(.rack)
            snapping?.cancel()
            snapping = nil
            origin = position
            fallthrough
        case .changed:
            guard let origin else { return }
            InteractionMonitor.shared.extend(.rack)
            let next = origin - gesture.translation(in: gesture.view).x / pitch
            if next != position { lastMotion = CACurrentMediaTime() }
            move(to: next)
        case .ended:
            guard let origin else { return }
            let end = origin - gesture.translation(in: gesture.view).x / pitch
            let velocity = -gesture.velocity(in: gesture.view).x / pitch
            settle(rack.target(from: origin, end: end, velocity: velocity, idle: CACurrentMediaTime() - lastMotion))
        case .cancelled, .failed:
            settle(position.rounded())
        default: break
        }
    }

    private func move(to next: CGFloat) {
        position = next
        let current = rack.wrapped(next)
        if current != (preview ?? index) { Haptics.shared.rackStep() }
        if preview != current { preview = current }
    }

    private func reset() {
        snapping?.cancel()
        snapping = nil
        origin = nil
        lastMotion = 0
        preview = nil
        position = CGFloat(index)
    }

    private func settle(_ target: CGFloat) {
        snapping?.cancel()
        origin = nil
        lastMotion = 0
        InteractionMonitor.shared.extend(.rack)
        let from = position
        let duration = reduceMotion ? 0 : 0.18 + min(0.15, abs(target - from) * 0.06)
        let driver = DisplayCoast()
        snapping = driver
        driver.start(duration: duration) { progress in
            if progress < 1 {
                let remaining = 1 - progress
                move(to: target + (from - target) * remaining * remaining * remaining)
                return
            }
            let next = rack.wrapped(target)
            position = CGFloat(next)
            preview = nil
            snapping = nil
            if next != index {
                Haptics.shared.detent()
                select(films[next])
            }
        }
    }
}

/// A single hit surface keeps tracking even as a moving cassette leaves the
/// shelf. Vertical pans remain available to the containing scroll view.
private struct RackInput: UIViewRepresentable {
    let tap: (CGFloat) -> Void
    let pan: (UIPanGestureRecognizer) -> Void

    func makeUIView(context: Context) -> InputView { InputView() }

    func updateUIView(_ view: InputView, context: Context) {
        view.input = self
    }

    final class InputView: UIView {
        var input: RackInput?

        override init(frame: CGRect) {
            super.init(frame: frame)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
            pan.maximumNumberOfTouches = 1
            addGestureRecognizer(pan)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        }

        required init?(coder: NSCoder) { nil }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: self)
            return abs(velocity.x) > abs(velocity.y)
        }

        @objc private func dragged(_ pan: UIPanGestureRecognizer) { input?.pan(pan) }
        @objc private func tapped(_ tap: UITapGestureRecognizer) { input?.tap(tap.location(in: self).x - bounds.midX) }
    }
}

/// The original archive format stores alternating x/y bytes in a 3:1 writing area.
struct LabelDrawing {
    private(set) var strokes: [Data]
    private(set) var current = Data()
    private var undoStack: [[Data]] = []
    private var redoStack: [[Data]] = []
    private var storedBytes: Int
    private(set) var truncated = false

    init(_ strokes: [Data]) {
        self.strokes = strokes
        storedBytes = strokes.reduce(0) { $0 + $1.count }
    }

    var visible: [Data] { current.isEmpty ? strokes : strokes + [current] }
    var canUndo: Bool { !undoStack.isEmpty || !strokes.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var full: Bool { truncated || strokes.count >= 128 || storedBytes + current.count >= 32768 }

    mutating func append(_ point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0, !full else { return }
        func byte(_ value: CGFloat, _ span: CGFloat) -> UInt8 {
            UInt8(min(255, max(0, value * 255 / span)).rounded())
        }
        let x = byte(point.x, size.width), y = byte(point.y, size.height)
        if current.count >= 2, current[current.count - 2] == x, current.last == y { return }
        guard current.count < 4096 else { truncated = true; return }
        current.append(x)
        current.append(y)
    }

    mutating func finish() {
        guard !current.isEmpty else { return }
        checkpoint()
        strokes.append(current)
        storedBytes += current.count
        current = Data()
        truncated = false
    }

    mutating func clear() {
        guard !strokes.isEmpty else { return }
        checkpoint()
        restore([])
    }

    mutating func undo() {
        guard canUndo else { return }
        redoStack.append(strokes)
        let previous = undoStack.popLast() ?? Array(strokes.dropLast())
        restore(previous)
    }

    mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(strokes)
        restore(next)
    }

    private mutating func checkpoint() {
        if undoStack.count == 128 { undoStack.removeFirst() }
        undoStack.append(strokes)
        redoStack.removeAll()
    }

    private mutating func restore(_ ink: [Data]) {
        strokes = ink
        storedBytes = ink.reduce(0) { $0 + $1.count }
        truncated = false
    }
}

extension LabelDrawing {
    mutating func appendOnTape(_ point: CGPoint, in size: CGSize) {
        let pad = TapeTear.writingRect(size)
        guard pad.contains(point) else {
            if !current.isEmpty { finish() }
            return
        }
        append(CGPoint(x: point.x - pad.minX, y: point.y - pad.minY), in: pad.size)
    }
}

private struct TapeEdge: Shape {
    let tear: TapeTear
    func path(in rect: CGRect) -> Path { Path(tear.outline(rect)) }
}

private struct TapePaper: View {
    let tear: TapeTear
    let ruled: Bool
    let empty: Bool
    var body: some View {
        Canvas { context, size in
            context.withCGContext { tear.drawPaper(in: $0, area: CGRect(origin: .zero, size: size)) }
            if ruled {
                let pad = TapeTear.writingRect(size)
                context.stroke(Path(pad), with: .color(Color(hex: 0x604b2c).opacity(empty ? 0.62 : 0.36)),
                               style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [4, 3]))
                var guide = Path()
                for row in [0.25, 0.50, 0.75] {
                    guide.move(to: CGPoint(x: pad.minX, y: pad.minY + pad.height * row))
                    guide.addLine(to: CGPoint(x: pad.maxX, y: pad.minY + pad.height * row))
                }
                context.stroke(guide, with: .color(Color(hex: 0x59472c).opacity(0.16)),
                               style: StrokeStyle(lineWidth: 0.55, dash: [1.5, 3.5]))
            }
        }
    }
}

struct RollTape: View {
    let name: String?
    let ink: [Data]
    let seed: UInt64
    var writing = false
    var curved = false

    private var pen: Color { Color(hex: 0x172f4b) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let tear = TapeTear(seed: seed, editing: writing)
            TapePaper(tear: tear, ruled: writing, empty: ink.isEmpty)
                .opacity(writing ? 1 : (curved ? 0.94 : 0.95))
                .overlay {
                    if ink.isEmpty, let name {
                        Text(verbatim: name).font(HalfType.tape(name, size: size.height * 0.52))
                            .lineLimit(1).minimumScaleFactor(0.58)
                            .foregroundStyle(pen).padding(.horizontal, size.width * TapeTear.margin)
                    } else {
                        Canvas { context, size in
                            let pad = writing ? TapeTear.writingRect(size) : CGRect(origin: .zero, size: size)
                            context.translateBy(x: pad.minX, y: pad.minY)
                            draw(in: &context, size: pad.size)
                        }
                    }
                }
                .overlay {
                    if curved {
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.28), location: 0),
                            .init(color: .black.opacity(0.08), location: 0.16),
                            .init(color: .white.opacity(0.075), location: 0.29),
                            .init(color: .black.opacity(0.025), location: 0.48),
                            .init(color: .black.opacity(0.18), location: 0.70),
                            .init(color: .black.opacity(0.36), location: 0.85),
                            .init(color: .black.opacity(0.57), location: 1)
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                }
                .clipShape(TapeEdge(tear: tear))
                .compositingGroup()
                .shadow(color: .black.opacity(curved ? 0 : 0.28), radius: 0.7, y: 0.65)
        }
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard !ink.isEmpty else { return }
        // Smooth across neighbouring samples without changing the archived points.
        var lines = Path(), dots: [CGPoint] = []
        for stroke in ink where stroke.count >= 2 {
            func point(_ index: Int) -> CGPoint {
                CGPoint(x: CGFloat(stroke[index]) * size.width / 255,
                        y: CGFloat(stroke[index + 1]) * size.height / 255)
            }
            var previous = point(0)
            guard stroke.count > 2 else { dots.append(previous); continue }
            lines.move(to: previous)
            for i in stride(from: 2, to: stroke.count - 1, by: 2) {
                let next = point(i)
                let middle = CGPoint(x: (previous.x + next.x) / 2, y: (previous.y + next.y) / 2)
                lines.addQuadCurve(to: middle, control: previous)
                previous = next
            }
            lines.addLine(to: previous)
        }
        let width = max(0.55, size.width * (writing ? 0.010 : 0.011))
        if !writing {
            // Centre a short inscription on small prints, keeping its aspect and margins.
            var bounds = lines.isEmpty ? CGRect.null : lines.boundingRect
            for dot in dots { bounds = bounds.union(CGRect(origin: dot, size: .zero)) }
            let scale = min(1.5, size.width * (1 - 2 * TapeTear.margin) / max(1, bounds.width),
                            size.height * 0.78 / max(1, bounds.height))
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -bounds.midX, y: -bounds.midY)
        }
        let nib = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        if writing {
            // Faint ink spread at writing size. Preserve contrast on small prints.
            context.stroke(lines, with: .color(pen.opacity(0.14)),
                           style: StrokeStyle(lineWidth: width + 0.6, lineCap: .round, lineJoin: .round))
        }
        context.stroke(lines, with: .color(pen.opacity(writing ? 0.91 : 1)), style: nib)
        for dot in dots {
            let rect = CGRect(x: dot.x - width / 2, y: dot.y - width / 2, width: width, height: width)
            context.fill(Path(ellipseIn: rect), with: .color(pen))
        }
    }
}

struct CassetteTapePlacement: Equatable {
    // Cylinder coordinates in the 592 × 700 cassette artwork. The printed
    // sleeve ends at y = 605 + 33 cos(angle), just above the metal rim.
    let baseline: CGFloat
    let offset: CGFloat
    let slope: CGFloat

    init(seed: UInt64) {
        var rng = SeededRandom(seed ^ 0xCA55E77E)
        let height = rng.unit()
        offset = (rng.unit() - 0.5) * 0.38
        slope = (rng.unit() - 0.5) * 1.12
        let bottomLimit = min(475, 489 - 89 * abs(slope))
        baseline = 402 + (bottomLimit - 402) * height
    }

    func point(_ t: CGFloat) -> CGPoint {
        let angle = 2.35 * t + offset
        return CGPoint(x: 178 * (1 + sin(angle)), y: 33 * cos(angle) + 178 * slope * t)
    }
}

extension View {
    @ViewBuilder fileprivate func shelfLabel(_ label: ShelfLabel?) -> some View {
        if let label {
            labeledCassette(name: label.name, ink: label.ink, seed: label.id.paperSeed)
        } else {
            self
        }
    }

    func labeledCassette(name: String?, ink: [Data], seed: UInt64) -> some View {
        overlay {
            if name?.isEmpty == false || !ink.isEmpty {
                GeometryReader { geo in
                    // Match the 592 × 700 cylinder in render_mark_ii_cassettes.py.
                    let radius = geo.size.width * 178 / 592
                    let width = radius * 2
                    let height = width / 3.3
                    let placement = CassetteTapePlacement(seed: seed)
                    let padding = radius * 0.30
                    Canvas { context, size in
                        guard let label = context.resolveSymbol(id: 0), radius > 0 else { return }
                        // Project both the handwriting and paper through the same arc.
                        // Shear each strip between its endpoints to keep strokes continuous.
                        let count = 20
                        let scale = context.environment.displayScale
                        func point(_ index: Int) -> CGPoint {
                            let t = CGFloat(index) / CGFloat(count) - 0.5
                            let p = placement.point(t)
                            let x = p.x * radius / 178
                            return CGPoint(x: (x * scale).rounded() / scale, y: padding + p.y * radius / 178)
                        }
                        let step = width / CGFloat(count)
                        for i in 0..<count {
                            let a = point(i), b = point(i + 1)
                            var strip = context
                            guard b.x > a.x else { continue }
                            let bounds = CGRect(x: a.x, y: 0, width: b.x - a.x, height: size.height)
                            strip.clip(to: Path(bounds), style: FillStyle(antialiased: false))
                            strip.concatenate(CGAffineTransform(a: (b.x - a.x) / step, b: (b.y - a.y) / step,
                                                               c: 0, d: 1, tx: a.x, ty: a.y))
                            strip.draw(label, at: CGPoint(x: -CGFloat(i) * step, y: 0), anchor: .topLeading)
                        }
                    } symbols: {
                        RollTape(name: name, ink: ink, seed: seed, curved: true)
                            .frame(width: width, height: height).drawingGroup().tag(0)
                    }
                    .frame(width: width, height: height + 2 * padding + radius * 0.2)
                    .drawingGroup()
                    .shadow(color: .black.opacity(0.25), radius: 0.45, y: 0.45)
                    .position(x: geo.size.width * 209 / 592, y: geo.size.height * placement.baseline / 700 + height / 2 + radius * 0.1)
                }.allowsHitTesting(false)
            }
        }
    }
}

// Only the strokes go to Vision. Printed text, guide lines and paper grain stay out.
private actor RollNameReader {
    static let shared = RollNameReader()

    func read(_ ink: [Data], locale: Locale) -> String? {
        guard !ink.isEmpty, !Task.isCancelled else { return nil }
        let language: String
        switch locale.language.languageCode?.identifier {
        case "zh": language = locale.language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
        case "ja": language = "ja-JP"
        case "ko": language = "ko-KR"
        default: language = "en-US"
        }
        let path = CGMutablePath()
        for stroke in ink where stroke.count >= 2 {
            func point(_ i: Int) -> CGPoint {
                CGPoint(x: CGFloat(stroke[i]) * 3, y: CGFloat(stroke[i+1]))
            }
            var previous = point(0)
            path.move(to: previous)
            if stroke.count == 2 { path.addLine(to: previous) }
            for i in stride(from: 2, to: stroke.count - 1, by: 2) {
                let next = point(i)
                path.addQuadCurve(to: CGPoint(x: (previous.x + next.x)/2, y: (previous.y + next.y)/2), control: previous)
                previous = next
            }
            path.addLine(to: previous)
        }
        let box = path.boundingBoxOfPath
        guard box.height >= 16, box.width >= 12 else { return nil }
        let w = Int(ceil(box.width)) + 64, h = Int(ceil(box.height)) + 64
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 32 - box.minX, y: CGFloat(h) - 32 + box.minY)
        c.scaleBy(x: 1, y: -1)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.setLineWidth(8)
        c.addPath(path)
        c.strokePath()
        guard let image = c.makeImage() else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = language == "en-US" ? [language] : [language,"en-US"]
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
            guard let results = request.results else { return nil }
            let words = results.sorted { $0.boundingBox.minX < $1.boundingBox.minX }.compactMap { $0.topCandidates(1).first }
            guard !words.isEmpty, words.allSatisfy({ $0.confidence >= 0.4 }) else { return nil }
            let text = words.map(\.string).joined(separator: language == "en-US" ? " " : "")
            return Roll.normalizedName(text)
        } catch { return nil }
    }
}

private struct LabelEditor: View {
    @State private var suggestion: String?
    private var pendingInk: [Data] {
        name.isEmpty && !typing && drawing.current.isEmpty ? drawing.strokes : []
    }

    @Environment(\.dismiss) private var dismiss
    let film: FilmRecipe
    @State private var name: String
    @State private var drawing: LabelDrawing
    @FocusState private var typing: Bool
    let seed: UInt64
    let apply: (String, [Data]) -> Void

    init(film: FilmRecipe, name: String, ink: [Data], seed: UInt64, apply: @escaping (String, [Data]) -> Void) {
        self.film = film
        _name = State(initialValue: name)
        _drawing = State(initialValue: LabelDrawing(ink))
        self.seed = seed
        self.apply = apply
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 560
            let margin: CGFloat = geo.size.width < 360 ? 16 : 22
            VStack(spacing: 0) {
                SheetHeader(title: L("胶卷标签"), closeTitle: L("取消"), draggable: false, close: { dismiss() }) {
                    Button {
                        drawing.finish()
                        apply(Roll.normalizedName(name) ?? "", drawing.strokes)
                        Haptics.shared.latch()
                        dismiss()
                    } label: {
                        Text(L("完成")).font(.subheadline.bold()).foregroundStyle(MarkII.lightGold)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("label.done")
                }
                VStack(spacing: compact ? 8 : 16) {
                    if !compact {
                        Spacer(minLength: 0)
                        preview(height: min(222, geo.size.height * 0.29))
                        Spacer(minLength: 0)
                    }
                    if geo.size.height >= 340 {
                        writingPad
                            .frame(maxWidth: min(540, max(210, (geo.size.height - 255) * 3)))
                        tools
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(MarkII.silver)
                        TextField(suggestion == nil ? L("卷名（可选，可搜索）") : L("手动输入"), text: $name)
                            .frame(minWidth: 74)
                            .focused($typing).submitLabel(.done).onSubmit { typing = false }
                            .onChange(of: name) { _, value in
                                if value.count > 36 { name = String(value.prefix(36)) }
                            }
                            .accessibilityIdentifier("label.name")
                        if let suggestion, !pendingInk.isEmpty {
                            Button {
                                name = suggestion
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "text.viewfinder")
                                    Text(verbatim: suggestion).lineLimit(1)
                                    Text(L("用作卷名")).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .font(.subheadline).foregroundStyle(MarkII.lightGold)
                                .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("label.useSuggestion")
                        } else if typing || !name.isEmpty {
                            Text(verbatim: "\(name.count)/36").font(.caption.monospacedDigit())
                                .foregroundStyle(MarkII.silver)
                        }
                    }
                    .padding(.horizontal, 14).frame(minHeight: 50)
                    .background(.black.opacity(0.36), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarkII.line))
                }
                .frame(maxWidth: 540)
                .padding(.horizontal, margin).padding(.vertical, compact ? 10 : 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .background { MarkSurface().ignoresSafeArea().onTapGesture { typing = false } }
        .foregroundStyle(MarkII.paper).buttonStyle(.plain).tint(MarkII.lightGold)
        .presentationDetents([.large]).presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)
        .task(id: pendingInk) { [ink = pendingInk] in
            suggestion = nil
            guard !ink.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            let result = await RollNameReader.shared.read(ink, locale: L10n.shared.locale)
            guard !Task.isCancelled, ink == pendingInk else { return }
            suggestion = result
        }
    }

    private func preview(height: CGFloat) -> some View {
        VStack(spacing: 10) {
            Cassette(film: film, height: height)
                .labeledCassette(name: Roll.normalizedName(name), ink: drawing.visible, seed: seed)
                .offset(x: height * 0.07)
                .shadow(color: .black.opacity(0.58), radius: 12, y: 9)
                .background {
                    EllipticalGradient(colors: [film.pack.opacity(0.17), .clear], center: .center,
                                       startRadiusFraction: 0, endRadiusFraction: 0.55)
                        .frame(width: height * 1.85, height: height * 1.35)
                }
            HStack(spacing: 10) {
                Text(film.name).font(.custom("Georgia-Bold", size: 16))
                Text(verbatim: "ISO \(film.iso)").font(HalfType.mono(11)).foregroundStyle(MarkII.silver)
            }.lineLimit(1).minimumScaleFactor(0.8)
        }.onTapGesture { typing = false }
    }

    private var writingPad: some View {
        GeometryReader { geo in
            RollTape(name: nil, ink: drawing.visible, seed: seed, writing: true)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { event in
                        drawing.appendOnTape(event.location, in: geo.size)
                    }
                    .onEnded { event in
                        drawing.appendOnTape(event.location, in: geo.size)
                        drawing.finish()
                        typing = false
                    })
        }
        .aspectRatio(3, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("手写标签"))
        .accessibilityHint(L("在虚线框内书写"))
        .accessibilityIdentifier("label.pad")
    }

    private var tools: some View {
        HStack(spacing: 0) {
            Text(drawing.full ? L("笔迹已满，请撤销或清空后继续。") : L("在虚线框内书写"))
                .font(.footnote).foregroundStyle(drawing.full ? MarkII.lightGold : MarkII.silver)
                .frame(maxWidth: .infinity, alignment: .leading)
            tool("arrow.uturn.backward", L("撤销"), drawing.canUndo) { drawing.undo() }
            tool("arrow.uturn.forward", L("重做"), drawing.canRedo) { drawing.redo() }
            if name.isEmpty {
                tool("eraser", L("清空笔迹"), !drawing.strokes.isEmpty) { drawing.clear() }
            } else {
                Menu {
                    if !drawing.strokes.isEmpty {
                        Button(L("清空笔迹")) { drawing.clear() }
                    }
                    Button(L("清空标签"), role: .destructive) {
                        name = ""
                        drawing.clear()
                        typing = false
                    }
                } label: {
                    Image(systemName: "eraser").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(L("清空标签")).accessibilityIdentifier("label.clearAll")
                .disabled(!drawing.current.isEmpty)
            }
        }
    }

    private func tool(_ symbol: String, _ title: String, _ enabled: Bool,
                      action: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.tick()
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .disabled(!enabled || !drawing.current.isEmpty)
        .opacity(enabled ? 1 : 0.34)
    }
}
