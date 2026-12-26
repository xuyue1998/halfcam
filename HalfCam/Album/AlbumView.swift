import Photos
import StoreKit
import SwiftUI
import UIKit

// Let the lazy grid/strip request only the spreads it actually builds.
func filmPairs(_ frames: [Frame]) -> LazyMapCollection<Range<Int>, [Frame]> {
    (0..<((frames.count + 1) / 2)).lazy.map { page in
        let i = page * 2
        return Array(frames[i..<min(i + 2, frames.count)])
    }
}

extension Roll {
    // Add-only and limited access cannot distinguish hidden assets from deleted ones.
    func hasUnverifiedExports(fullAccess: Bool) -> Bool {
        frames.contains { frame in
            if frame.exported && !frame.exportedAssetIds.contains(where: { !$0.isEmpty }) { return true }
            return !fullAccess && (frame.exported || !frame.exportedAssetIds.isEmpty || !frame.exportedPairAssetIds.isEmpty)
        }
    }

    /// The date of the first and last exposures, independent of processing.
    func shootingRange(locale: Locale, calendar: Calendar = .current) -> String {
        guard let firstFrame = frames.first, let lastFrame = frames.last else { return "—" }
        let start = firstFrame.shotAt, end = lastFrame.secondExposure?.shotAt ?? lastFrame.shotAt
        var startCalendar = calendar, endCalendar = calendar
        if firstFrame.shotUTCOffset != nil { startCalendar.timeZone = firstFrame.imprintZone }
        if lastFrame.shotUTCOffset != nil { endCalendar.timeZone = lastFrame.imprintZone }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = startCalendar.timeZone
        format.dateFormat = "yyyy.MM.dd"
        let first = format.string(from: start)
        format.timeZone = endCalendar.timeZone
        let last = format.string(from: end)
        if first != last { return "\(first) – \(last)" }
        let seconds = start != end && startCalendar.isDate(start, equalTo: end, toGranularity: .minute)
        func clock(_ time: Date, _ calendar: Calendar) -> String {
            let hour = calendar.component(.hour, from: time)
            let minute = calendar.component(.minute, from: time)
            let second = calendar.component(.second, from: time)
            return seconds ? String(format: "%02d:%02d:%02d", hour, minute, second)
                           : String(format: "%02d:%02d", hour, minute)
        }
        let a = clock(start, startCalendar)
        let b = clock(end, endCalendar)
        return a == b ? "\(first) \(a)" : "\(first) \(a) – \(b)"
    }
}

// Cache the last result for this album presentation. Read the observable library
// before looking up the revision, even when a query is already cached.
private final class AlbumResults {
    private struct Key: Equatable {
        let revision: UInt64
        let excluded: UUID?
        let query: AlbumQuery
        let order: AlbumQuery.Order
        let year: Int
        let zone: TimeZone
    }
    private var last: Key?
    private var result: [Roll] = []

    func apply(_ all: [Roll], query: AlbumQuery, order: AlbumQuery.Order, revision: UInt64,
               excluded: UUID?, pending: (Roll) -> Bool) -> [Roll] {
        if query == AlbumQuery(), order == .developed { return all }
        let key = Key(revision: revision, excluded: excluded, query: query, order: order,
                      year: query.month == -1 ? Calendar(identifier: .gregorian).component(.year, from: Date()) : 0,
                      zone: .current)
        if last == key { return result }
        result = query.apply(all, order: order, alreadyNewestFirst: true, pending: pending)
        last = key
        return result
    }
}

private struct AlbumExperiments: DynamicProperty {
    @AppStorage("halfcam.album.photos") var photos = false
    @AppStorage("halfcam.album.favorites") var favorites = false

    var tabs: [AlbumMode] {
        var result: [AlbumMode] = [.rolls]
        if photos { result.append(.photos) }
        if favorites { result.append(.favorites) }
        return result
    }
}

struct AlbumTip: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var symbol: String {
        switch id {
        case "album.coach.single": "square.and.arrow.up"
        case "album.coach.select": "hand.tap"
        case "album.coach.browse": "arrow.left.and.right"
        case "album.coach.clip": "paperclip"
        case "album.coach.tools": "square.grid.2x2"
        default: "film"
        }
    }
    let text: String
    let id: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .foregroundStyle(MarkII.lightGold).frame(width: 26).padding(.trailing, 5)
                .contentTransition(.symbolEffect(.replace)).accessibilityHidden(true)
            Text(text).font(.footnote).lineSpacing(2).foregroundStyle(MarkII.paper)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id)
                .contentTransition(.opacity)
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.footnote).frame(width: 44, height: 44)
            }.buttonStyle(.plain).accessibilityLabel(L("关闭")).accessibilityIdentifier(id + ".close")
        }
        .padding(.leading, 12).padding(.vertical, 4)
        .background(MarkII.lightGold.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarkII.lightGold.opacity(0.17)))
        .animation(reduced ? nil : HalfMotion.optical, value: text)
        .padding(.horizontal, 16).padding(.vertical, 5)
    }
}

private struct RollDeparture: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let active: Bool
    static let duration = 0.29
    static let fade = 0.17

    func body(content: Content) -> some View {
        // The strip moves first. Keep the cassette and label in place until it clears.
        content
            .brightness(active && !reduced ? -0.12 : 0)
            .opacity(active ? 0 : 1)
            .animation(.easeInOut(duration: Self.fade).delay(reduced ? 0 : Self.duration - Self.fade), value: active)
            .accessibilityHidden(active)
    }
}

struct AlbumView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("halfcam.album.introSeen") private var introSeen = false
    @AppStorage("halfcam.album.rollToolsSeen") private var toolsSeen = false
    @AppStorage(FeatureOutline.preference) private var featureHints = true
    @State private var lessonTarget: UUID?
    private var experiments = AlbumExperiments()
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var results = AlbumResults()
    @State private var clip = SelectionClip()
    @State private var desk = false
    @State private var beforePicking: [ClipKey]?
    @State private var savedPages: [UUID: Int]?
    private var picking: Bool { beforePicking != nil }
    @State private var mode = AlbumMode.rolls
    @State private var visited: Set<AlbumMode> = [.rolls]
    @State private var gridRoll: Roll?
    @State private var initialFrame: UUID?
    @State private var sequence: AlbumSequence?
    @State private var origin: (id: UUID, point: UnitPoint)?
    @State private var immersive = false
    @State private var query = AlbumQuery()
    @AppStorage("halfcam.albumOrder") private var rollOrder = AlbumQuery.Order.developed
    @AppStorage("halfcam.photoOrder") private var photoOrder = AlbumQuery.Order.shot
    private var order: AlbumQuery.Order { mode == .rolls ? rollOrder : photoOrder }
    @State private var filtering = false
    @State private var visibleRoll: UUID?
    @State private var catalogRevision = 0
    @State private var savedPosition: UUID?
    @State private var archiveRoll: Roll?
    @State private var optionsRoll: Roll?
    @Environment(\.scenePhase) private var albumPhase
    @State private var pendingDelete: Roll?
    @State private var verifiedForDeletion: Roll?
    private struct DeletionCheck: Equatable {
        let roll: Roll
        let active: Bool
        let fullAccess: Bool
    }
    // Keep the existing cells mounted only while the committed deletion animates.
    @State private var departing: (id: UUID, rows: [Roll], receipt: FeedbackCenter.RollReceipt?)?
    @State private var deletionSize: (id: UUID, text: String)?
    @State private var selectedID: UUID?
    @State private var showingViewer = false
    @State private var openingStrip: UUID?
    @State private var batch: ExportBatch?
    @State private var contact: ContactSheet?

    private func reviewRoll(_ roll: Roll) {
        batch = ExportBatch(reviewing: roll, model: model)
    }

    private func closeContact() {
        MarkII.dismiss { contact = nil }
    }
    @GestureState(resetTransaction: Transaction(animation: HalfMotion.restore)) private var hatchY: CGFloat = 0

    init(focusID: UUID? = nil) {
        _selectedID = State(initialValue: focusID)
        _showingViewer = State(initialValue: focusID != nil)
    }

    private var archive: [Roll] { model.albumRolls.filter { !$0.frames.isEmpty } }

    var body: some View {
        let all = archive
        let photos = clip.keys.isEmpty ? [] : PerformanceTrace.measure("AlbumClipResolve") { clip.resolve(all) }
        let tabs = model.isOnboarding ? [AlbumMode.rolls] : experiments.tabs
        let rolls = departing?.rows ?? PerformanceTrace.measure("AlbumFilter") {
            results.apply(all, query: query, order: rollOrder, revision: model.albumRevision,
                          excluded: model.isOnboarding ? nil : model.guideRollID, pending: model.hasUnexportedPrints)
        }
        // Finishing the final export can remove the open roll from a filtered list.
        let selected = (showingViewer ? all : rolls).first { $0.id == selectedID } ?? rolls.first
        let viewed = sequence.map { path in all.first { $0.id == path.current.rollID } } ?? selected
        let blocked = optionsRoll != nil || archiveRoll != nil || filtering || pendingDelete != nil || batch != nil || contact != nil
        let canHintClip = mode == .rolls && !blocked && !desk && !showingViewer &&
            introSeen && lessonTarget == nil && toolsSeen && model.feedback.current == nil
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            ZStack {
                VStack(spacing: 0) {
                    MarkHeader(title: picking ? L("选片中") : L("相册"), closeTitle: picking ? L("取消") : L("合上"), closeID: "album.close", close: close) {
                        HStack(spacing: 0) {
                            if !all.isEmpty {
                                Button {
                                    Haptics.shared.chrome()
                                    filtering = true
                                } label: {
                                    MarkKnob(symbol: "line.3.horizontal.decrease")
                                        .overlay(alignment: .topTrailing) {
                                            if query != AlbumQuery() {
                                                Circle().fill(MarkII.gold).frame(width: 8, height: 8).padding(5)
                                            }
                                        }
                                }
                                .accessibilityLabel(L("筛选胶卷"))
                                .accessibilityIdentifier("album.filter")
                            }
                            Button {
                                InteractionMonitor.shared.begin(.settings)
                                Haptics.shared.chrome()
                                withAnimation(HalfMotion.panel) { model.showSettings = true }
                            } label: { MarkKnob(symbol: "gearshape") }
                            .buttonStyle(.plain).accessibilityLabel(L("设置"))
                            .accessibilityIdentifier("album.settings")
                        }.buttonStyle(.plain)
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(hatchDrag)
                    if !all.isEmpty && tabs.count > 1 && !picking {
                        MarkSegment(labels: tabs.map(\.title), selected: tabs.firstIndex(of: mode) ?? 0) { index in
                            guard tabs.indices.contains(index), tabs[index] != mode else { return }
                            let next = tabs[index]
                            visited.insert(next)
                            mode = next
                        }
                        .padding(.horizontal, 18)
                        .frame(maxWidth: 560).accessibilityIdentifier("album.mode")
                    }
                    if query != AlbumQuery(), !rolls.isEmpty {
                        Button { filtering = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                Text(query.summary).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .font(.footnote).foregroundStyle(MarkII.lightGold)
                            .padding(.horizontal, 18).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("album.filterSummary")
                    }
                    if picking {
                        ClipPickingBar(rolls: rolls.count, count: photos.count) {
                            Haptics.shared.latch()
                            beforePicking = nil
                            desk = !photos.isEmpty
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    } else if selected == nil && mode == .rolls && !all.isEmpty && !model.isOnboarding {
                        ClipRail(count: rolls.count, photos: photos, canHint: canHintClip) { Haptics.shared.latch(); desk = true }
                    }
                    if let selected {
                        // Keep each visited scroll view alive to preserve partial rows and horizontal offsets.
                        // The catalog uses rollOrder. AlbumMonth sorts frames independently by photoOrder.
                        ZStack(alignment: .top) {
                            VStack(spacing: 0) {
                                // This rail belongs to the roll page. Removing it on tab switches
                                // resizes the hidden scroll view and loses partially visible rows.
                                if !picking && !model.isOnboarding {
                                    ClipRail(count: rolls.count, photos: photos, canHint: canHintClip) { Haptics.shared.latch(); desk = true }
                                }
                                catalog(rolls, selected, layout)
                                    .environment(\.pickingClip, picking)
                            }
                            .albumPage(active: mode == .rolls)
                            ForEach(tabs.dropFirst(), id: \.self) { tab in
                                if visited.contains(tab) {
                                    PhotoTimeline(rolls: rolls, mode: tab, query: query, order: photoOrder,
                                                  revision: model.albumRevision, open: { path, point in
                                        origin = (path.current.id, UnitPoint(
                                            x: min(1, max(0, point.x / max(1, geo.size.width))),
                                            y: min(1, max(0, point.y / max(1, geo.size.height)))))
                                        Haptics.shared.latch()
                                        immersive = false
                                        sequence = path
                                        showingViewer = true
                                    }, review: { batch = $0 })
                                    .albumPage(active: mode == tab)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .clipped()
                    } else if query != AlbumQuery() {
                        Spacer()
                        Text(L("没有匹配的胶卷")).foregroundStyle(MarkII.silver)
                        Button(L("清除筛选")) { updateFilter(AlbumQuery(), order) }
                            .foregroundStyle(MarkII.lightGold).frame(minHeight: 44)
                        Spacer()
                    } else {
                        EmptyAlbum()
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .coveredByModal(showingViewer || desk)
                // Only animate the viewer. The list can change hints and selection on the same tap.
                .animation(nil, value: showingViewer)
                if desk {
                    ClipDesk(photos: photos, close: { desk = false }, pick: { startPicking() }) { photo in
                        let month = AlbumMonth(id: 0, items: photos.map(\.item))
                        sequence = AlbumSequence(months: [month], id: photo.frame.id, favorites: false)
                        immersive = false
                        origin = nil
                        showingViewer = sequence != nil
                    }.coveredByModal(showingViewer)
                }
                if showingViewer, let viewed {
                    PairViewer(roll: viewed, covered: blocked, sequence: sequence, immersive: $immersive,
                               page: model.lastAlbumPages[viewed.id] ?? 0, initialFrame: initialFrame, fromDesk: desk, advance: advance,
                               close: { showingViewer = false }, export: { batch = ExportBatch($0) })
                        .id(sequence == nil ? viewed.id : nil)
                        .accessibilityElement(children: .contain)
                        .accessibilityAddTraits(.isModal)
                        .transition(viewerTransition)
                        .zIndex(1)
                }
            }
            .background { MarkSurface(material: .album).ignoresSafeArea() }
            .opacity(reduceMotion ? 1 : 1 - min(0.16, Double(hatchY) / 1400))
            .offset(y: reduceMotion ? 0 : hatchY)
            .allowsHitTesting(departing == nil)
            .coveredByModal(blocked)
            .coordinateSpace(name: "album.surface")
            .animation(reduceMotion ? nil : HalfMotion.optical, value: showingViewer)
        }
        .overlay {
            if let roll = optionsRoll {
                RollOptions(roll: roll, close: { optionsRoll = nil }, archive: {
                    optionsRoll = nil
                    archiveRoll = roll
                }, contact: {
                    optionsRoll = nil
                    contact = ContactSheet(roll: roll, model: model)
                }, pick: {
                    optionsRoll = nil
                    startPicking()
                    visibleRoll = roll.id
                }) {
                    RollActions(roll: roll, primary: false, delete: {
                        optionsRoll = nil
                        pendingDelete = roll
                    }) {
                        optionsRoll = nil
                        reviewRoll(roll)
                    }
                }
            } else if let roll = archiveRoll {
                ArchivePanel(roll: roll) { archiveRoll = nil }
            } else if filtering {
                AlbumFilterPanel(rolls: all, query: query, order: order,
                                 cancel: { filtering = false }, apply: updateFilter)
            } else if let roll = pendingDelete {
                let live = all.first { $0.id == roll.id } ?? roll
                let remaining = ExportBatch(model: model, roll: live)
                let check = DeletionCheck(roll: live, active: albumPhase == .active,
                                          fullAccess: PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized)
                let checking = !check.active || (check.fullAccess && verifiedForDeletion != live)
                let unverified = live.hasUnverifiedExports(fullAccess: check.fullAccess)
                let caution = unverified ? "\n" + L("无法确认已导出的照片是否仍在系统相册中。删除前请先核对。") : ""
                let warning = remaining.map { batch in
                    "\n" + L("还有 \(batch.items.count) 张未导出（按对页和末尾单格计）。")
                } ?? ""
                ZStack {
                    if checking {
                        MarkDrawer(cancel: { pendingDelete = nil }) {
                            ProgressView(L("正在核对系统相册")).frame(maxWidth: .infinity)
                        } actions: {
                            Button { pendingDelete = nil } label: { MarkAction(L("取消"), primary: false) }
                                .accessibilityIdentifier("confirm.cancel")
                        }
                    } else {
                        ChromeConfirm(
                            title: L("删除这卷？"),
                            message: roll.albumTitle + (deletionSize.flatMap { $0.id == roll.id ? " · " + $0.text : nil } ?? "") + "\n" +
                                L("将从本机删除这卷的 \(live.frames.count) 格照片。已导出到系统相册的照片不受影响。") + warning + caution,
                            confirmTitle: L("删除"), destructive: true,
                            preferred: deletionAlternative(for: live, remaining: remaining, unverified: unverified),
                            confirm: {
                                guard albumPhase == .active, pendingDelete?.id == roll.id,
                                      model.rolls.first(where: { $0.id == roll.id }) == live,
                                      !check.fullAccess || (verifiedForDeletion == live &&
                                        PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized) else {
                                    verifiedForDeletion = nil
                                    pendingDelete = nil
                                    return
                                }
                                model.deleteAlbumRoll(roll.id)
                                if model.rolls.contains(where: { $0.id == roll.id }) {
                                    Haptics.shared.failure()
                                    if model.feedback.current?.kind.requiresAcknowledgement != true {
                                        model.feedback.post(L("未能删除，请稍后重试"), .failure)
                                    }
                                } else {
                                    let receipt: FeedbackCenter.RollReceipt?
                                    if model.pendingRollRemovals.contains(roll.id) {
                                        receipt = nil
                                        model.feedback.post(L("已移除胶卷，请在设置中重试清理文件"), .failure)
                                    } else {
                                        receipt = .init(title: live.albumTitle, count: L("\(live.frames.count) 格"))
                                    }
                                    departing = (roll.id, rolls, receipt)
                                }
                                pendingDelete = nil
                            },
                            cancel: { pendingDelete = nil }
                        )
                    }
                }
                .onDisappear { verifiedForDeletion = nil }
                .onChange(of: albumPhase) { _, phase in
                    if phase != .active { verifiedForDeletion = nil }
                }
                .task(id: check) {
                    if check.active, check.fullAccess, verifiedForDeletion == live { return }
                    verifiedForDeletion = nil
                    guard check.active, check.fullAccess else { return }
                    // A library-wide scan may predate this deletion. Check this roll afresh.
                    let audit = await Task.detached(priority: .userInitiated) {
                        ExportAudit.scan([live], fetch: PhotoExport.liveAssetIds)
                    }.value
                    guard !Task.isCancelled, pendingDelete?.id == live.id, albumPhase == .active,
                          PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
                    verifiedForDeletion = model.applyDeletionAudit(audit, to: live)
                }
                .task(id: roll.id) {
                    deletionSize = nil
                    let size = await model.rollStorage(roll.id)
                    if !Task.isCancelled, size > 0 { deletionSize = (roll.id, LibraryStorage.size(size)) }
                }
            } else if let contact {
                ContactSheetReview(sheet: contact, back: closeContact, dismiss: closeContact)
            } else if let batch {
                ExportReview(batch) {
                    MarkII.dismiss { self.batch = nil }
                }.transition(.identity)
            }
        }
        .environment(clip)
        .onChange(of: clip.keys) { _, keys in
            if query.clippedOnly && !picking { query.clipIDs = Set(keys.map(\.frame)) }
        }
        .onChange(of: picking) { _, active in
            if !active && query.clippedOnly { query.clipIDs = Set(clip.keys.map(\.frame)) }
        }
        .onChange(of: model.albumRevision, initial: true) { _, _ in
            if !model.isOnboarding && !all.isEmpty && photos.count != clip.keys.count {
                clip.replace(photos.map(\.id))
            }
        }
        .environment(\.albumFavoritesEnabled, experiments.favorites && !model.isOnboarding)
        .onChange(of: tabs) { _, available in
            visited.formIntersection(available)
            guard !available.contains(mode) else { return }
            mode = .rolls
            showingViewer = false
            sequence = nil
            immersive = false
            origin = nil
        }
        .onChange(of: showingViewer) { _, _ in model.feedback.discardSuccess() }
        .onAppear {
            if let id = model.tutorialDumpRollId ?? model.albumFocusID {
                model.albumFocusID = nil
                if let roll = rolls.first(where: { $0.id == id }) { open(roll, page: 0) }
            }
            if !model.isOnboarding, let id = model.albumLessonID {
                lessonTarget = id
                visibleRoll = id
                model.albumLessonID = nil
            }
        }
        .sheet(isPresented: Binding(get: { gridRoll != nil }, set: { if !$0 { gridRoll = nil } })) {
            if let roll = gridRoll {
                RollOverview(roll: roll, page: model.lastAlbumPages[roll.id] ?? 0) { page in
                    gridRoll = nil
                    open(roll, page: roll.isTutorial ? page / 2 : page,
                         frame: roll.isTutorial ? roll.frames[page].id : nil)
                }
                .environment(\.pickingClip, picking)
                .environment(\.albumHits, query.hits(roll))
                .environment(clip)
            }
        }
        .task(id: departing?.id) {
            guard let exit = departing else { return }
            try? await Task.sleep(for: .seconds(reduceMotion ? RollDeparture.fade : RollDeparture.duration))
            guard !Task.isCancelled, departing?.id == exit.id else { return }
            let neighbor = Self.neighbor(afterRemoving: exit.id, from: exit.rows)
            if let receipt = exit.receipt, albumPhase == .active, model.showAlbum {
                Haptics.shared.detent()
                model.feedback.post(L("已从本机移除"), .album, receipt: receipt)
            }
            withAnimation(reduceMotion ? nil : .timingCurve(0.22, 0.78, 0.28, 1, duration: 0.30)) {
                if selected?.id == exit.id { selectedID = neighbor }
                if visibleRoll == exit.id { visibleRoll = neighbor }
                departing = nil
            }
        }
        .task(id: albumPhase) {
            if albumPhase == .active { await model.reconcileExportedPrints() }
        }
        .foregroundStyle(MarkII.paper)
        .preferredColorScheme(.dark).statusBarHidden()
        .accessibilityAction(.escape) { if !blocked && !showingViewer { close() } }
    }

    private static func neighbor(afterRemoving id: UUID, from rows: [Roll]) -> UUID? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        return rows.dropFirst(index + 1).first?.id ?? rows.prefix(index).last?.id
    }

    private func startPicking() {
        withAnimation(reduceMotion ? nil : HalfMotion.drawer) {
            beforePicking = clip.keys
            mode = .rolls
            desk = false
        }
        Haptics.shared.latch()
    }

    private func cancelPicking() {
        if let beforePicking { clip.replace(beforePicking) }
        beforePicking = nil
    }

    private func updateFilter(_ newQuery: AlbumQuery, _ newOrder: AlbumQuery.Order) {
        let clearing = newQuery == AlbumQuery()
        let reordering = mode == .rolls && rollOrder != newOrder
        let resetCatalog = query != newQuery || reordering
        if query == AlbumQuery(), !clearing { savedPosition = visibleRoll ?? model.albumAnchor ?? archive.first?.id }
        if mode == .rolls { rollOrder = newOrder } else { photoOrder = newOrder }
        if let savedPages { model.lastAlbumPages = savedPages; self.savedPages = nil }
        if newQuery.byFrame {
            savedPages = model.lastAlbumPages
            var pages = model.lastAlbumPages
            for roll in archive {
                if let hits = newQuery.hits(roll), let slot = roll.frames.firstIndex(where: { hits.contains($0.id) }) {
                    pages[roll.id] = slot / 2
                }
            }
            model.lastAlbumPages = pages
        }
        query = newQuery
        filtering = false
        if resetCatalog {
            // A decelerating scroll view can retain a surviving row at the
            // opposite end of the new order, even after clearing its binding.
            catalogRevision &+= 1
            visibleRoll = clearing && !reordering ? savedPosition : nil
            if clearing { model.albumAnchor = visibleRoll }
        }
        if clearing { savedPosition = nil }
        Haptics.shared.latch()
    }

    private func deletionAlternative(for roll: Roll, remaining: ExportBatch?, unverified: Bool)
        -> (String, String, () -> Void)? {
        if let remaining {
            return (L("先导出"), "confirm.exportFirst", {
                pendingDelete = nil
                batch = remaining
            })
        }
        guard unverified, !roll.isTutorial else { return nil }
        return (L("先归档"), "confirm.archiveFirst", {
            pendingDelete = nil
            archiveRoll = roll
        })
    }

    private var backupCaption: String {
        let service = BackupService.shared
        guard service.enabled else { return L("底片保存在本机，请定期备份。") }
        if service.needsFolder { return L("请重新选择 iCloud 云盘文件夹") }
        if service.busy { return L("正在备份") }
        if service.failed { return L("上次备份失败") }
        if service.upload == .failed { return L("iCloud 上传异常，请检查「文件」") }
        if let count = service.pending, count > 0 { return L("待备份 \(count) 卷") }
        if let date = service.lastAutomatic {
            switch service.upload {
            case .failed: return L("iCloud 上传异常，请检查「文件」")
            case .waiting: return L("等待 iCloud 上传")
            case .unknown: return L("上传状态未知，请在「文件」确认")
            case .uploaded: return L("上次备份已上传") + " · " + TransferTime.stamp(date)
            }
        }
        return L("等待首次备份")
    }

    @ViewBuilder private func catalog(_ rolls: [Roll], _ selected: Roll, _ layout: MarkLayout) -> some View {
        let side = layout.compactSpread ? layout.midX : min(layout.size.width * 0.45, 426)
        let stacked = layout.tall && !layout.desk
        let width = (layout.wide ? side : min(layout.size.width, layout.split ? 1100 : 560)) - 36
        let listWidth = stacked ? (width - 22) / 2 : width
        let list = ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 22), count: stacked ? 2 : 1),
                          alignment: .leading, spacing: 14) {
                    ForEach(rolls) { roll in
                        entry(roll, selected: selected.id == roll.id, split: layout.split, width: listWidth)
                            .modifier(RollDeparture(active: departing?.id == roll.id))
                            .overlay(alignment: .top) {
                                if roll.id != rolls.first?.id && (!stacked || roll.id != rolls.dropFirst().first?.id) {
                                    VStack(spacing: 0) {
                                        Color.black.opacity(0.72).frame(height: 1)
                                        Color.white.opacity(0.15).frame(height: 0.5)
                                    }
                                    .offset(y: -10).allowsHitTesting(false)
                                }
                            }
                            .environment(\.albumPreviewPriority, roll.id == (visibleRoll ?? rolls.first?.id) ? .userInitiated : .medium)
                    }
                }
                .scrollTargetLayout()
                Text(backupCaption)
                    .font(.footnote).foregroundStyle(MarkII.silver)
                    .multilineTextAlignment(.center).padding(.vertical, 16)
            }
            .frame(width: max(1, width))
            .padding(.top, model.isOnboarding ? 20 : 4).padding(.bottom, 10)
            .frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize)
        .scrollPosition(id: $visibleRoll)
        .id(catalogRevision)
        .task(id: rolls.first?.id) {
            guard !showingViewer, let first = rolls.first else { return }
            let anchor = visibleRoll ?? (query == AlbumQuery() ? model.albumAnchor : nil)
            let roll = rolls.first { $0.id == anchor } ?? first
            let page = model.lastAlbumPages[roll.id] ?? 0
            await model.prepareAlbumStrip(roll, page: page)
        }
        .onAppear {
            if visibleRoll == nil, query == AlbumQuery(), let id = model.albumAnchor,
               id != rolls.first?.id, rolls.contains(where: { $0.id == id }) { visibleRoll = id }
        }
        .onChange(of: visibleRoll) { _, id in
            if query == AlbumQuery(), let id { model.albumAnchor = id }
        }
        let proofs = AlbumProofs(roll: selected, page: model.lastAlbumPages[selected.id] ?? 0,
                                 delete: { pendingDelete = selected }, open: { open(selected, page: $0) },
                                 contact: { contact = ContactSheet(roll: selected, model: model) },
                                 export: { reviewRoll(selected) })
            .environment(\.albumHits, query.hits(selected))
            .modifier(RollDeparture(active: departing?.id == selected.id))
            .id(selected.id)
        if layout.wide {
            HStack(spacing: 0) {
                list.frame(width: side)
                MarkII.line.frame(width: 1)
                proofs
            }
        } else if layout.tall {
            VStack(spacing: 0) {
                list.frame(height: layout.desk ? layout.upperPane : max(245, layout.size.height * 0.45 - 50))
                if layout.desk { Color.clear.frame(height: 28) }
                else { MarkII.line.frame(height: 1) }
                proofs
            }
        } else {
            list
        }
    }

    private func finishListTip() {
        introSeen = true
        lessonTarget = nil
    }

    @ViewBuilder private func listTip(_ roll: Roll, split: Bool) -> some View {
        if !model.isOnboarding && !picking && query == AlbumQuery() {
            if lessonTarget == roll.id || (lessonTarget == nil && !introSeen && roll.id == archive.first?.id) {
                AlbumTip(text: L("冲洗好的照片按胶卷存放。点下方的照片，打开这张对页。"),
                         id: "album.coach.list", dismiss: finishListTip)
            } else if featureHints && !toolsSeen && !roll.isTutorial && roll.id == archive.first(where: { !$0.isTutorial })?.id {
                AlbumTip(text: split ? L("在整卷预览下方，可以查看接触印样，或一次导出整卷照片。") :
                            L("点方格图标浏览整卷。点「…」可导出整卷，或查看整卷接触印样。"),
                         id: "album.coach.tools") { toolsSeen = true }
            }
        }
    }

    private func entry(_ roll: Roll, selected: Bool, split: Bool, width: CGFloat) -> some View {
        let film = FilmCatalog.recipe(id: roll.filmId)
        let active = split && selected
        let focus: () -> Void = {
            if split {
                if !selected { Haptics.shared.tick() }
                selectedID = roll.id
            } else {
                open(roll, page: model.lastAlbumPages[roll.id] ?? 0)
            }
        }
        return VStack(spacing: 10) {
            listTip(roll, split: split)
            HStack(spacing: 0) {
                rollHeader(roll, film: film, active: active, focus: focus)
                if !split || roll.isTutorial {
                    Button { gridRoll = roll } label: { MarkKnob(symbol: "square.grid.2x2") }
                        .accessibilityLabel(L("整卷浏览")).accessibilityIdentifier("album.overview")
                }
                if !picking && (!roll.isTutorial || !split) {
                    Button {
                        Haptics.shared.chrome()
                        if !roll.isTutorial { toolsSeen = true }
                        optionsRoll = roll
                    } label: {
                        MarkKnob(symbol: "ellipsis").opacity(0.86)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(L("胶卷选项")).accessibilityValue(roll.albumTitle)
                    .accessibilityIdentifier("album.rollMenu")
                }
            }
            let withdrawing = departing?.id == roll.id && !reduceMotion
            contactStrip(roll, width: width)
                .offset(x: withdrawing ? -min(width * 0.62, 220) : 0)
                .animation(.timingCurve(0.36, 0, 0.68, 1, duration: 0.23), value: withdrawing)
                .opacity(withdrawing ? 0 : 1)
                .animation(.easeIn(duration: 0.15).delay(0.08), value: withdrawing)
                .clipped()
        }
        .padding(.bottom, 8)
    }

    private func rollHeader(_ roll: Roll, film: FilmRecipe, active: Bool, focus: @escaping () -> Void) -> some View {
        let counts = model.printCounts(in: roll)
        let exported = counts.total > 0 && counts.pending == 0
        return HStack(spacing: 8) {
            Cassette(film: film, height: 44).labeledCassette(name: roll.albumName, ink: roll.labelInk, seed: roll.pickupSeed)
            VStack(alignment: .leading, spacing: 3) {
                Text(roll.albumTitle).font(roll.titleFont)
                    .tracking(0.5).foregroundStyle(active ? MarkII.lightGold : MarkII.paper)
                let stacked = typeSize.isAccessibilitySize
                let details = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 5))
                details {
                    if roll.albumName != nil {
                        Text(film.name).lineLimit(stacked ? 2 : 1)
                        if !stacked { Text("·") }
                    }
                    if let first = roll.frames.first {
                        Text(first.shotAt, format: .dateTime.year(.twoDigits).month(.twoDigits).day(.twoDigits))
                            .environment(\.timeZone, first.imprintZone)
                            .layoutPriority(1)
                    }
                    if !stacked { Text("·") }
                    if let hits = query.hits(roll) {
                        Text("\(hits.count) / " + L("\(roll.frames.count) 格")).foregroundStyle(MarkII.lightGold).layoutPriority(1)
                    } else {
                        Text(L("\(roll.frames.count) 格")).layoutPriority(1)
                    }
                }
                .font(.footnote).foregroundStyle(MarkII.silver)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ExportSeal(complete: exported, visible: mode == .rolls && batch == nil && !showingViewer && contact == nil)
            if active {
                Image(systemName: "arrow.right").foregroundStyle(MarkII.lightGold)
            }
        }
        .lineLimit(2).minimumScaleFactor(0.86)
        .padding(.vertical, 2)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .onTapGesture(perform: focus)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { focus() }
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("album.openRoll")
    }

    // A hot thumbnail can draw immediately, without a load task and a second
    // state update to pin the same image. Misses keep FrameStill's cancellation.
    @ViewBuilder private func stripPreview(_ roll: Roll, _ frame: Frame) -> some View {
        if let image = model.cachedPreview(roll: roll, frame: frame) {
            Color.black.overlay {
                Image(uiImage: image).renderingMode(.original).resizable().scaledToFill()
            }.clipped()
        } else {
            FrameStill(roll: roll, frame: frame, kind: .preview)
        }
    }

    // The catalog already knows the exact film size. Avoid a geometry pass
    // and the viewer's selection, zoom and lesson layers for every thumbnail.
    private func stripThumbnail(_ roll: Roll, _ pair: [Frame], size: CGSize, hits: Set<UUID>?) -> some View {
        let film = FilmGeometry(count: pair.count, bordered: true)
        return ZStack(alignment: .topLeading) {
            FilmBorder(marks: FilmEdgeMarks(roll: roll, frames: pair), compact: true)
            ForEach(Array(pair.enumerated()), id: \.element.id) { slot, frame in
                let rect = film.photo(slot, in: size)
                stripPreview(roll, frame)
                    .frame(width: rect.width, height: rect.height)
                    .opacity(hits?.contains(frame.id) == false ? 0.32 : 1)
                    .overlay(alignment: .bottom) {
                        if hits?.contains(frame.id) == true {
                            Capsule().fill(MarkII.lightGold).frame(width: 16, height: 3).padding(3).shadow(radius: 1)
                        }
                    }
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func contactStrip(_ roll: Roll, width: CGFloat) -> some View {
        let hits = query.hits(roll)
        let pieces = filmPairs(roll.frames)
        let cell = max(1, width / (width > 430 ? 6 : 4.5))
        let h = cell / FilmGeometry(count: 1, bordered: true).aspect
        return ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(pieces.indices, id: \.self) { page in
                        let pair = pieces[page]
                        Button {
                            openingStrip = roll.id
                            open(roll, page: page)
                        } label: {
                            stripThumbnail(roll, pair, size: CGSize(width: cell * CGFloat(pair.count), height: h), hits: hits)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(page)
                            .accessibilityLabel(L("第 \(page + 1) 页"))
                            .accessibilityIdentifier("album.page.\(page + 1)")
                            .contextMenu { if !picking && !model.isOnboarding { ClipMenu(roll: roll, frames: pair) } }
                            .overlay { ClipTargets(roll: roll, frames: pair) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: model.lastAlbumPages[roll.id], initial: true) { old, page in
                // Fresh strips start at zero. A tapped pair is already visible.
                guard departing?.id != roll.id, openingStrip != roll.id,
                      old != page || (page ?? 0) > 0 else { return }
                reader.scrollTo(page ?? 0, anchor: .center)
            }
        }
        .frame(height: h).background(.clear)
    }

    private var viewerTransition: AnyTransition {
        guard !reduceMotion, model.albumFocusID == nil else { return .identity }
        if let sequence {
            // After paging or removing a favorite the original tile is no longer a valid destination.
            guard let origin, origin.id == sequence.current.id,
                  !sequence.favorites || model.albumRolls.contains(where: {
                      $0.id == sequence.current.rollID && $0.frames.contains { $0.id == origin.id && $0.favorite == true }
                  }) else { return .opacity }
            return .scale(scale: 0.91, anchor: origin.point).combined(with: .opacity)
        }
        return .opacity
    }

    private func advance(_ delta: Int) -> AlbumCursor? {
        guard var path = sequence else { return nil }
        let item = path.current
        let keep = !path.favorites || model.albumRoll(id: item.rollID)?
            .frames.first(where: { $0.id == item.id })?.favorite == true
        guard path.move(delta, keepingCurrent: keep),
              let next = model.albumRoll(id: path.current.rollID),
              next.frames.indices.contains(path.current.slot),
              next.frames[path.current.slot].id == path.current.id else { return nil }
        var target = AlbumCursor(count: next.frames.count, page: path.current.slot / 2)
        target.zoom(path.current.slot % 2)
        sequence = path
        return target
    }

    private func open(_ roll: Roll, page: Int, frame: UUID? = nil) {
        initialFrame = frame
        sequence = nil
        immersive = false
        if !showingViewer { Haptics.shared.latch() }
        selectedID = roll.id
        model.lastAlbumPages[roll.id] = page
        withAnimation(reduceMotion ? nil : HalfMotion.optical) {
            showingViewer = true
        } completion: {
            openingStrip = nil
            if !model.isOnboarding { finishListTip() }
        }
    }

    private var hatchDrag: some Gesture {
        HalfMotion.pull($hatchY) { close(velocity: $0) }
    }

    private func close() { close(velocity: 0) }

    private func close(velocity: CGFloat) {
        if showingViewer {
            if model.tutorialDumpRollId != nil { model.guideMenu = true } else { showingViewer = false }
        } else {
            if desk { desk = false; return }
            if picking { cancelPicking(); return }
            if let savedPages { model.lastAlbumPages = savedPages }
            withAnimation(reduceMotion ? nil : HalfMotion.close(velocity)) { model.showAlbum = false }
        }
    }
}

private struct EmptyAlbum: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let inLab = model.darkboxRolls.contains { $0.id != model.currentRollId }
        let full = model.currentRoll?.isFull == true
        let action = inLab ? L("打开暗房") : (full ? L("回去倒片") : (model.currentRoll == nil ? L("去装一卷") : L("继续拍摄")))
        VStack(spacing: 20) {
            VStack(spacing: 5) {
                holes
                HStack(spacing: 4) {
                    ForEach(0..<2, id: \.self) { _ in
                        LinearGradient(colors: [Color(hex: 0x5f3e23), Color(hex: 0x321f18)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .frame(width: 74, height: 99)
                    }
                }
                holes
            }
            .padding(.vertical, 6).padding(.horizontal, 3)
            .background(Color(uiColor: FilmEdgeMarks.base))
            .shadow(color: .black.opacity(0.6), radius: 5, y: 5)
            .rotationEffect(.degrees(-5)).padding(.bottom, 10)
            .accessibilityHidden(true)
            Text(L("还没有显影的照片")).font(HalfType.serif(21))
            Text(inLab ? L("暗房里有胶卷，取件后照片会出现在这里。") :
                 (full ? L("已拍满，请转动左上倒片钮") : L("拍完第一卷，在暗房取件。")))
                .font(.system(size: 14)).foregroundStyle(MarkII.silver)
            Button {
                if inLab || model.currentRoll != nil { Haptics.shared.latch() }
                model.showAlbum = false
                if inLab { model.showDarkbox = true }
                else if model.currentRoll == nil { model.pendingLoadRoll = true }
            } label: {
                MarkAction(action).frame(maxWidth: 236)
            }
            .buttonStyle(.plain).padding(.top, 6).accessibilityIdentifier("album.empty")
        }
        .padding(22).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var holes: some View {
        HStack(spacing: 11) {
            ForEach(0..<8, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 2).fill(MarkII.paper.opacity(0.75)).frame(width: 8, height: 11)
            }
        }
    }
}

private struct RollActions: View {
    @Environment(AppModel.self) private var model
    let roll: Roll
    let primary: Bool
    let delete: () -> Void
    let export: () -> Void

    var body: some View {
        let (count, total) = model.printCounts(in: roll)
        let singles = count == 0 ? roll.frames.lazy.filter(\.pendingSinglePrint).count : 0
        let title = count == 0 ? L("已全部导出") :
            (count == total ? L("导出整卷") : L("导出剩余")) + " · " + L("\(count) 张")
        let height: CGFloat = primary ? 48 : 44
        return HStack(spacing: 10) {
            Button(action: export) {
                MarkAction(title, primary: primary && count != 0, height: height)
            }
            .disabled(count == 0).opacity(count == 0 ? 0.65 : 1)
            .accessibilityIdentifier("album.exportRoll")

            if singles > 0 {
                Button(action: export) {
                    MarkAction(L("导出单格"), primary: false, height: height)
                }
                .accessibilityValue(L("\(singles) 张"))
                .accessibilityIdentifier("album.exportSingles")
            }

            if roll.id != model.guideRollID {
                Button {
                    Haptics.shared.chrome()
                    delete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(MarkII.silver)
                        .frame(width: height, height: height)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(MarkII.line, lineWidth: 0.7))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L("删除"))
                .accessibilityValue(roll.albumTitle)
                .accessibilityIdentifier("album.deleteRoll")
            }
        }
        .buttonStyle(.plain)
        .disabled(model.exportBusy)
        .opacity(model.exportBusy ? 0.54 : 1)
    }
}

private struct AlbumProofs: View {
    @Environment(AppModel.self) private var model
    let roll: Roll
    let page: Int
    let delete: () -> Void
    let open: (Int) -> Void
    let contact: () -> Void
    let export: () -> Void

    var body: some View {
        let count = roll.frames.count
        let stats = [count >= 2 ? L("\(count / 2) 张对页") : nil, count.isMultiple(of: 2) ? nil : L("1 张单格")]
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    Text(roll.albumTitle)
                        .font(roll.titleFont)
                        .foregroundStyle(MarkII.lightGold)
                    Spacer(minLength: 1)
                    Text(stats.compactMap { $0 }.joined(separator: " · ")).font(.system(size: 13))
                }
                Text(roll.albumSubtitle).font(.custom("Georgia", size: 13)).foregroundStyle(MarkII.silver)
                Text(roll.shootingRange(locale: model.language.locale))
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(MarkII.silver)
            }.lineLimit(1).minimumScaleFactor(0.65)
            ProofGrid(roll: roll, page: page, open: open)
            HStack(spacing: 10) {
                Button { Haptics.shared.chrome(); contact() } label: {
                    MarkKnob(symbol: "rectangle.grid.3x3")
                }
                .buttonStyle(.plain).disabled(model.exportBusy)
                .accessibilityLabel(L("整卷接触印样")).accessibilityIdentifier("proofs.contact")
                RollActions(roll: roll, primary: true, delete: delete, export: export)
            }.frame(maxWidth: 430)
        }
        .padding(.horizontal, 19).padding(.vertical, 16)
    }
}

private struct ProofGrid: View {
    @Environment(AppModel.self) private var model
    let roll: Roll
    let page: Int
    var compact = false
    var singles = false
    let open: (Int) -> Void

    var body: some View {
        let pairs = singles ? roll.frames.indices.lazy.map { [roll.frames[$0]] } : filmPairs(roll.frames)
        GeometryReader { geo in
            let columns = singles ? 2 : max(2, Int((geo.size.width + 12) / (compact ? 130 : 178)))
            let cell = max(44, (geo.size.width - CGFloat(columns - 1) * 14) / CGFloat(columns))
            let height = cell / FilmGeometry(count: singles ? 1 : 2, bordered: true).aspect
            let rows = ceil(Double(pairs.count) / Double(columns))
            let total = CGFloat(rows) * (height + (compact ? 14 : 37)) - 14
            ScrollViewReader { reader in
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell)), count: columns), spacing: 14) {
                        ForEach(pairs.indices, id: \.self) { i in
                            let frames = pairs[i]
                            let active = !singles && i == page
                            Button { open(i) } label: {
                                VStack(spacing: 5) {
                                    FilmStrip(roll: roll, frames: frames, compact: true)
                                        .frame(width: singles ? cell : cell * CGFloat(frames.count) / 2, height: height)
                                        .overlay {
                                            if active {
                                                Rectangle().strokeBorder(MarkII.lightGold, lineWidth: 1.5)
                                            }
                                        }
                                    if !compact {
                                        let range = frames.map { MarkII.number($0.index) }.joined(separator: " – ")
                                        Text(range + (model.isPairDumped(frames) ? " · " + L("已导出") : ""))
                                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                                            .foregroundStyle(active ? MarkII.lightGold : MarkII.silver)
                                            .frame(height: 18).lineLimit(1).minimumScaleFactor(0.7)
                                    }
                                }
                                .frame(width: cell).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(i)
                            .accessibilityLabel(singles ? L("第 \(i + 1) 格") : L("第 \(i + 1) 页"))
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityIdentifier("album.proof.\(i + 1)")
                            .overlay(alignment: .top) {
                                ClipTargets(roll: roll, frames: frames)
                                    .frame(width: singles ? cell : cell * CGFloat(frames.count) / 2, height: height)
                            }
                        }
                    }
                    .frame(minHeight: compact ? max(total, geo.size.height) : nil)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: page, initial: true) { _, i in
                    reader.scrollTo(i, anchor: .center)
                }
            }
            .id(roll.id)
        }
    }
}

/// A spread can retain a selected half independently of the enlarged frame.
/// Crossing the spread boundary clears that selection. Reaching an end does not.
struct AlbumCursor: Equatable {
    let count: Int
    private(set) var page: Int
    private(set) var selected: Int?
    private(set) var enlarged: Int?

    init(count: Int, page: Int) {
        self.count = count
        self.page = max(0, min(page, (count - 1) / 2))
    }

    var index: Int { enlarged ?? page }
    var total: Int { enlarged == nil ? (count + 1) / 2 : count }
    var target: Int? { enlarged ?? selected }
    var range: Range<Int> { (page * 2)..<min(count, page * 2 + 2) }

    mutating func select(_ slot: Int) {
        let frame = page * 2 + slot
        guard range.count > 1, range.contains(frame) else { return }
        selected = selected == frame ? nil : frame
    }

    mutating func zoom(_ slot: Int? = nil) {
        if enlarged != nil { enlarged = nil; return }
        let frame = slot.map { page * 2 + $0 } ?? selected ?? page * 2
        if range.contains(frame) { enlarged = frame }
    }

    mutating func jump(_ position: Int) {
        guard (0..<((count + 1) / 2)).contains(position) else { return }
        enlarged = nil
        if page != position { selected = nil }
        page = position
    }

    mutating func turn(_ delta: Int) {
        let next = index + delta
        guard (0..<total).contains(next) else { return }
        if enlarged != nil {
            enlarged = next
            if page != next / 2 { selected = nil }
            page = next / 2
        } else {
            jump(next)
        }
    }
}

// Keep the four-lamp animation local so it never redraws the album photos.
private struct StereoEntryLamps: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let visible: Bool
    @State private var step = 0

    var body: some View {
        let playing = visible && !reduceMotion
        StereoLenses(active: StereoMovie.sequence[playing ? step : 0])
            .task(id: playing) {
                guard playing else { return }
                step = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    step = (step + 1) % StereoMovie.sequence.count
                }
            }
    }
}

private struct StereoEntry: View {
    let visible: Bool

    var body: some View {
        HStack(spacing: 12) {
            StereoEntryLamps(visible: visible)
            MarkToolTitle(L("四目立体冲印"), tool: .stereo)
                .font(.subheadline.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(MarkII.silver)
        .padding(.horizontal, 12)
        .frame(maxWidth: 420, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(L("免费预览照片摇摆效果"))
    }
}

private struct ExportSeal: View {
    let complete: Bool
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pending = false
    @State private var pressed = false

    var body: some View {
        ZStack {
            if complete {
                Text(L("已导出"))
                    .font(.system(size: 11, weight: .bold, design: .serif))
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .padding(.horizontal, 5)
                    .frame(width: 49, height: 21)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(lineWidth: 1)
                        RoundedRectangle(cornerRadius: 1.5).strokeBorder(lineWidth: 0.5).padding(2)
                    }
                    .foregroundStyle(MarkII.lightGold.opacity(0.91))
                    .overlay {
                        Canvas { context, size in
                            var rng = SeededRandom(328)
                            var wear = Path()
                            for _ in 0..<48 {
                                wear.addEllipse(in: CGRect(x: size.width * rng.unit(), y: size.height * rng.unit(),
                                                           width: 0.4 + rng.unit(), height: 0.55))
                            }
                            context.fill(wear, with: .color(.black.opacity(0.59)))
                        }.blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .rotationEffect(.degrees(-3))
                    .scaleEffect(reduced ? 1 : pending ? 1.32 : pressed ? 0.94 : 1)
                    .opacity(pending ? 0 : 1)
                    .fixedSize()
            } else {
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .onChange(of: complete) { _, done in pending = done }
        // The export sheet covers the roll until the user returns to the list.
        .task(id: visible && pending) {
            guard visible, pending else { return }
            try? await Task.sleep(for: .milliseconds(130))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.12)) { pending = false; pressed = true }
        }
        .task(id: pressed) {
            guard pressed else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            if visible {
                Soundboard.shared.play("stamp")
                Haptics.shared.thud()
            }
            withAnimation(HalfMotion.mechanical) { pressed = false }
        }
        .allowsHitTesting(false)
    }
}

private extension View {
    @ViewBuilder func albumOverview(enabled: Bool, action: @escaping () -> Void) -> some View {
        if enabled {
            onTapGesture(perform: action)
                .accessibilityHint(L("整卷浏览"))
                .accessibilityAction { action() }
        } else { self }
    }
}

private struct PairViewer: View {
    @Environment(\.coverCameraInset) private var coverInset
    @Environment(\.albumFavoritesEnabled) private var favoritesEnabled
    @Environment(\.printSpace) private var printSpace
    private var transferring: Bool { printSpace != nil && !reducePickupMotion }
    @Environment(\.scenePhase) private var scenePhase
    let covered: Bool
    @Environment(AppModel.self) private var model
    let roll: Roll
    let close: () -> Void
    let export: (PrintSelection) -> Void
    @State private var overview = false
    @State private var cursor: AlbumCursor
    @State private var scale: CGFloat = 1
    @State private var showCoach = false
    @AppStorage("halfcam.album.browseSeen") private var browseSeen = false
    @Binding private var immersive: Bool
    let sequence: AlbumSequence?
    let fromDesk: Bool
    let advance: (Int) -> AlbumCursor?
    @State private var showingDetails = false
    @State private var pickup = false
    @Namespace private var pickupSpace
    @Environment(\.accessibilityReduceMotion) private var reducePickupMotion
    @State private var stereoFrame: Frame?

    init(roll: Roll, covered: Bool, sequence: AlbumSequence?, immersive: Binding<Bool>, page: Int, initialFrame: UUID?, fromDesk: Bool, advance: @escaping (Int) -> AlbumCursor?, close: @escaping () -> Void, export: @escaping (PrintSelection) -> Void) {
        self.roll = roll
        self.close = close
        self.export = export
        self.covered = covered
        self.sequence = sequence
        self.fromDesk = fromDesk
        self.advance = advance
        _immersive = immersive
        let slot = sequence?.current.slot ?? initialFrame.flatMap { id in roll.frames.firstIndex { $0.id == id } }
        var initial = AlbumCursor(count: roll.frames.count, page: slot.map { $0 / 2 } ?? page)
        if let slot {
            if fromDesk && sequence == nil { initial.select(slot % 2) }
            else { initial.zoom(slot % 2) }
        }
        _cursor = State(initialValue: initial)
    }

    private var frames: [Frame] { Array(roll.frames[cursor.range]) }
    private var zooming: Bool { cursor.enlarged != nil }
    // Explicitly opening a spread switches to roll navigation until returning to the source frame.
    private var browsingTimeline: Bool {
        zooming && sequence?.current.slot == cursor.enlarged
    }
    private var position: Int { browsingTimeline ? sequence?.index ?? 0 : cursor.index }
    private var total: Int { browsingTimeline ? sequence?.items.count ?? 0 : cursor.total }
    private var backTitle: String {
        if zooming && !browsingTimeline { return L("对页") }
        if fromDesk { return L("选片夹") }
        if let sequence { return sequence.favorites ? L("精选") : L("照片") }
        return guide ? L("暂停") : L("相册")
    }
    private func turn(_ delta: Int) {
        guard (0..<total).contains(position + delta) else { return }
        if browsingTimeline {
            if let target = advance(delta) { cursor = target; scale = 1 }
        } else {
            cursor.turn(delta)
        }
    }
    private var showBrowseTip: Bool {
        !roll.isTutorial && !browseSeen && total > 1 && cursor.selected == nil
    }

    // Let the first print and its pickup bag settle before showing selection tips.
    private var backupTakesPriority: Bool {
        model.backupOfferID == roll.id && sequence == nil && !fromDesk
    }

    private var practicingSelection: Bool {
        !backupTakesPriority && showCoach && !guide && !zooming && !immersive && !fromDesk && sequence == nil && frames.count == 2
    }

    private var coachVisible: Bool {
        !backupTakesPriority && !guide && sequence == nil && !fromDesk && !overview &&
        ((showCoach && frames.count == 2) || showBrowseTip) && !transferring && !immersive && !zooming && !covered && !pickup && !showingDetails &&
        stereoFrame == nil && scenePhase == .active && model.feedback.current == nil &&
        !model.showPaywall && !model.showSettings && !model.showDarkroom
    }
    private var guide: Bool { model.tutorialDumpRollId == roll.id }
    // Use the persisted Photos asset shared by both frames, including after a relaunch.
    private var teachingExport: Bool { guide && !model.isPairDumped(roll.frames) }
    @State private var explainExport = false

    private var target: PrintSelection {
        if teachingExport { return PrintSelection(roll: roll, frames: roll.frames, saved: false) }
        let photos = cursor.target.map { [roll.frames[$0]] } ?? frames
        return PrintSelection(roll: roll, frames: photos, saved: model.isPairDumped(photos))
    }

    var body: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            let title = guide && !zooming ? (teachingExport ? L("你的第一张半格照片") : L("教学完成")) : roll.albumTitle
            VStack(spacing: 0) {
                if !immersive {
                    MarkHeader(title: title, closeTitle: backTitle,
                               closeID: "viewer.back", film: !guide || zooming, plateAction: guide ? nil : showDetails, close: back) {
                        HStack(spacing: 0) {
                            if !guide {
                                Button { immersive = true } label: { MarkKnob(symbol: "arrow.up.left.and.arrow.down.right") }
                                    .accessibilityLabel(L("全屏查看")).accessibilityIdentifier("viewer.fullscreen")
                            }
                            if !teachingExport {
                            Button { zoom() } label: {
                                MarkKnob(symbol: zooming ? "minus.magnifyingglass" : "plus.magnifyingglass")
                            }
                            .accessibilityLabel(zooming ? L("还原对页") : L("放大单格"))
                            .accessibilityIdentifier("viewer.zoom")
                            }
                        }
                    }
                    .opacity(transferring ? 0 : 1)
                    .animation(reducePickupMotion ? nil : HalfMotion.optical.delay(0.06), value: transferring)
                }
                // Keep the pickup bag anchored to the control rail when the first swipe retires the hint.
                if coachVisible && showBrowseTip {
                    albumLesson.transition(reducePickupMotion ? .identity : .opacity)
                }
                if immersive {
                    image(layout)
                        .overlay(alignment: .topTrailing) {
                            Button { immersive = false } label: { MarkKnob(symbol: "arrow.down.right.and.arrow.up.left") }
                                .accessibilityLabel(L("返回")).accessibilityIdentifier("viewer.exitFullScreen").padding(8)
                                .padding(.trailing, coverInset)
                        }
                } else {
                    if teachingExport { image(layout).allowsHitTesting(false).accessibilityHidden(true) }
                    else { stage(layout) }
                }
                if guide && !zooming && !transferring {
                    guideMessage.transition(reducePickupMotion ? .identity : .opacity.combined(with: .offset(y: 8)))
                }
                if coachVisible && !showBrowseTip {
                    albumLesson.transition(reducePickupMotion ? .identity : .opacity)
                }
                if zooming { stereoEntry(target.frames, layout: layout, current: true) }
                if !immersive {
                    controls(layout).reserveFeedbackSpace()
                        .opacity(transferring ? 0 : 1)
                        .animation(reducePickupMotion ? nil : HalfMotion.optical.delay(0.06), value: transferring)
                }
            }
            .background { MarkSurface(material: .album).ignoresSafeArea() }
        }
        .buttonStyle(.plain)
        .onChange(of: cursor) { old, next in
            if old.index == next.index && old.selected != next.selected && old.enlarged == next.enlarged {
                Haptics.shared.tick()
            }
            if old.page != next.page {
                if sequence == nil { model.lastAlbumPages[roll.id] = next.page }
            }
            scale = 1
            if !guide && !zooming && sequence == nil {
                if old.page != next.page && !roll.isTutorial { browseSeen = true }
                if showCoach && old.selected != nil && next.selected == nil && old.page == next.page && old.enlarged == nil {
                    finishSelectionTip()
                }
            }
        }
        .sheet(isPresented: $overview) {
            RollOverview(roll: roll, page: cursor.page) { page in
                cursor.jump(roll.isTutorial ? page / 2 : page)
                if roll.isTutorial { cursor.zoom(page % 2) }
                overview = false
            }
        }
        .onAppear { showCoach = !guide && !model.hasSeenExportHint }
        .accessibilityAction(.escape) {
            if !showingDetails && stereoFrame == nil && !pickup { back() }
        }
        .blocksFeedback(immersive || pickup || stereoFrame != nil)
        .sheet(isPresented: $pickup) {
            PickupReview(roll: roll)
                .pickupDestination(pickupSpace, enabled: !reducePickupMotion && cursor.page == 0 && cursor.selected == nil)
        }
        .coveredByModal(showingDetails)
        .overlay {
            if showingDetails {
                MarkDrawer(cancel: { showingDetails = false }) {
                    VStack(spacing: 14) {
                        RollDetails(roll: roll, frames: target.frames)
                        Button { showingDetails = false; pickup = true } label: { PickupBag(roll: roll, compact: true) }
                    }
                } actions: {
                    Button { Haptics.shared.chrome(); showingDetails = false } label: {
                        MarkAction(L("合上"), primary: false)
                    }
                }
            }
        }
        .coveredByModal(stereoFrame != nil)
        .overlay {
            if let stereoFrame {
                StereoPrinter(roll: roll, frame: stereoFrame) { self.stereoFrame = nil }
            }
        }
        .modifier(BackupOffer(rollID: roll.id, idlePage: canOfferBackup ? cursor.page : nil))
    }

    private var canOfferBackup: Bool {
        model.backupOfferID == roll.id && !roll.isTutorial && !guide && sequence == nil && !fromDesk &&
        !transferring && !immersive && cursor.target == nil &&
        !covered && !overview && !pickup && !showingDetails && stereoFrame == nil &&
        !model.showDarkroom && !model.showSettings && !model.showPaywall && !model.exportBusy &&
        scenePhase == .active && model.feedback.current == nil
    }

    private func showDetails() {
        Haptics.shared.chrome()
        showingDetails = true
    }

    @ViewBuilder private func stage(_ layout: MarkLayout) -> some View {
        let proofs = ProofGrid(roll: roll, page: cursor.page, compact: true, open: { cursor.jump($0) })
        if layout.wide && (!layout.compactSpread || zooming || frames.count == 1) {
            HStack(spacing: 0) {
                image(layout).frame(width: layout.compactSpread ? layout.midX : layout.size.width * 0.652)
                proofs.padding(22).background(Color.black.opacity(0.17))
            }
        } else if layout.desk {
            VStack(spacing: 28) {
                image(layout).frame(height: layout.upperPane)
                proofs.padding(18)
                    .frame(maxHeight: .infinity)
                    .background(Color.black.opacity(0.19))
            }
        } else if layout.tall {
            VStack(spacing: 0) {
                image(layout)
                proofs.padding(18)
                    .frame(height: layout.size.height * 0.247)
                    .background(Color.black.opacity(0.19))
            }
        } else {
            image(layout).offset(x: layout.compactSpread ? layout.midX - layout.size.width / 2 : 0)
        }
    }

    // Compose the same vertical layout for a neighbour and the committed page.
    // The pickup bag belongs to page zero and travels with its print.
    private func spread(_ page: Int, photos: [Frame], layout: MarkLayout, current: Bool) -> some View {
        let selected = current ? cursor.selected.map { roll.frames[$0] } : nil
        return VStack(spacing: 0) {
            FilmStrip(roll: roll, frames: photos, selected: selected?.id, kind: .display,
                      lesson: current && practicingSelection && !showBrowseTip,
                      choose: { if immersive { immersive = false } else { cursor.select($0) } },
                      enlarge: { zoom($0) }, movingCover: current && page == 0)
                .padding(.horizontal, layout.split ? 16 : 8)
                .padding(.vertical, 12)
            if !practicingSelection && !immersive && !guide && page == 0 && selected == nil && layout.size.height >= 560 {
                PickupEntry(roll: roll, current: current) { pickup = true }
                    .pickupSource(pickupSpace, enabled: current && !reducePickupMotion)
            }
            if !practicingSelection {
                stereoEntry(selected.map { [$0] } ?? photos, layout: layout, current: current)
            }
        }
    }

    @ViewBuilder private func stereoEntry(_ photos: [Frame], layout: MarkLayout, current: Bool) -> some View {
        if !immersive, !guide, photos.count == 1, let frame = photos.first, frame.posFileName != nil {
            Button {
                model.rolloverMonth()
                Haptics.shared.chrome()
                stereoFrame = frame
            } label: {
                StereoEntry(visible: current && scenePhase == .active && !covered && !showingDetails &&
                            !pickup && stereoFrame == nil && !model.exportBusy &&
                            !model.showPaywall && !model.showSettings && !model.showDarkroom)
                    .overlay {
                        FeatureOutline("stereo", eligible: current && !roll.isTutorial && !coachVisible &&
                                       !covered && !showingDetails && !pickup && stereoFrame == nil &&
                                       !model.exportBusy && !model.showPaywall && !model.showDarkroom &&
                                       !transferring && model.feedback.current == nil)
                    }
            }
            .padding(.horizontal, layout.size.width > 354 ? 17 : 11)
            .padding(.bottom, layout.short ? 4 : 10)
            .disabled(model.exportBusy)
            .opacity(model.exportBusy ? 0.55 : 1)
            .accessibilityIdentifier("viewer.stereo")
        }
    }

    @ViewBuilder private func neighbor(_ delta: Int, layout: MarkLayout) -> some View {
        let next = position + delta
        if !covered, !overview, !pickup, !showingDetails, stereoFrame == nil, scenePhase == .active,
           (0..<total).contains(next) {
            if browsingTimeline, let sequence {
                let item = sequence.items[next]
                if let source = item.rollID == roll.id ? roll : model.albumRoll(id: item.rollID),
                   source.frames.indices.contains(item.slot), source.frames[item.slot].id == item.id {
                    stillPreview(source, source.frames[item.slot])
                }
            } else if zooming {
                stillPreview(roll, roll.frames[next])
            } else {
                spread(next, photos: filmPairs(roll.frames)[next], layout: layout, current: false)
            }
        }
    }

    private func stillPreview(_ source: Roll, _ frame: Frame) -> some View {
        GeometryReader { geo in
            let bordered = fromDesk && sequence != nil
            let size = FilmGeometry(count: 1, bordered: bordered).fitted(in: geo.size)
            FilmStrip(roll: source, frames: [frame], bordered: bordered, kind: .display)
                .frame(width: size.width, height: size.height)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    private func image(_ layout: MarkLayout) -> some View {
        PhotoPager(position: position, count: total, enabled: scale <= 1.01 && !covered && !transferring,
                   turn: turn, previous: neighbor(-1, layout: layout), next: neighbor(1, layout: layout)) {
            if let i = cursor.enlarged {
                MagnifiedStill(roll: roll, frame: roll.frames[i], bordered: fromDesk && sequence != nil, scale: $scale, restore: { if guide { zoom() } else { immersive.toggle() } })
                    .id(roll.frames[i].id)
            } else {
                spread(cursor.page, photos: frames, layout: layout, current: true)
                    .id(cursor.page)
            }
        }
        .id(zooming)
        .contextMenu {
            if !guide { ClipMenu(roll: roll, frames: cursor.enlarged.map { [roll.frames[$0]] } ?? frames) }
        }
    }

    private func finishSelectionTip() {
        model.markExportHint()
        withAnimation(reducePickupMotion ? nil : HalfMotion.paper) { showCoach = false }
    }

    @ViewBuilder private var albumLesson: some View {
        if showBrowseTip {
            AlbumTip(text: L("左右滑动翻页，双击照片放大。点下方页码可以浏览整卷。"),
                     id: "album.coach.browse") { browseSeen = true }
        } else if let selected = cursor.selected {
            AlbumTip(text: selected.isMultiple(of: 2) ?
                        L("已选左边，可单独导出。再点一次左边，就能恢复对页。") :
                        L("已选右边，可单独导出。再点一次右边，就能恢复对页。"),
                     id: "album.coach.single", dismiss: finishSelectionTip)
        } else {
            AlbumTip(text: L("双击照片可以放大。试着轻点左边的照片，看看导出按钮的变化。"),
                     id: "album.coach.select", dismiss: finishSelectionTip)
        }
    }

    private var guideMessage: some View {
        VStack(spacing: 7) {
            if teachingExport {
                HStack(spacing: 9) {
                    Text(verbatim: "06 / 06").font(HalfType.mono(11))
                    Text(L("你的第一张对页")).font(.subheadline.bold())
                }.foregroundStyle(MarkII.lightGold)
                lessonText(L("左边是第一次拍的，右边是第二次。拼在一起的照片叫「**对页**」。"))
                lessonText(L("点「**导出对页**」，把整张照片存进手机相册。"))
                    .fontWeight(.semibold).foregroundStyle(MarkII.paper)
                    .opacity(explainExport || reducePickupMotion ? 1 : 0)
                    .accessibilityHidden(!explainExport && !reducePickupMotion)
            } else {
                Label(L("已保存到手机相册"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(MarkII.lightGold).accessibilityIdentifier("guide.saved")
                lessonText(L("这张照片也保存在 **App 相册**里，随时可以回来查看和导出。"))
                Button { Haptics.shared.latch(); model.exploreGuideAlbum() } label: {
                    MarkAction(L("教我找照片"))
                }.frame(maxWidth: 460).disabled(model.exportBusy).accessibilityIdentifier("viewer.exploreAlbum")
                if model.firstFormalRoll {
                    Button { Haptics.shared.latch(); model.completeOnboarding(loadNext: true) } label: {
                        MarkAction(L("装入第一卷胶卷"), primary: false)
                    }.frame(maxWidth: 460).disabled(model.exportBusy).accessibilityIdentifier("viewer.loadFirst")
                }
            }
        }
        .font(.footnote).multilineTextAlignment(.center).foregroundStyle(MarkII.silver)
        .padding(.horizontal, 17).padding(.vertical, 6)
        .task(id: teachingExport) {
            guard teachingExport, !explainExport else { return }
            if reducePickupMotion { explainExport = true; return }
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            withAnimation(HalfMotion.paper) { explainExport = true }
        }
    }

    private func controls(_ layout: MarkLayout) -> some View {
        let print = target
        return HStack(spacing: 7) {
            if guide && !zooming {
                Button { Haptics.shared.latch(); model.completeOnboarding() } label: {
                    MarkAction(teachingExport ? L("暂不导出") : L("返回相机"), primary: false)
                }
                .disabled(model.exportBusy)
                .accessibilityIdentifier("viewer.finish")
            } else {
                HStack(spacing: 0) {
                    arrow(-1)
                    VStack(spacing: 4) {
                        HStack(spacing: 4) {
                            if !browsingTimeline { Image(systemName: "square.grid.2x2").font(.system(size: 10)) }
                            Text("\(MarkII.number(position + 1)) / \(MarkII.number(total))")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .accessibilityIdentifier("viewer.count")
                        }
                        if print.saved && !(fromDesk && browsingTimeline) {
                            Text(L("已导出")).font(.system(size: 11)).foregroundStyle(MarkII.gold)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.60)
                    .frame(width: layout.size.width > 354 ? 76 : 64)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                    .albumOverview(enabled: !browsingTimeline) {
                        if showBrowseTip { browseSeen = true }
                        overview = true
                    }
                    .accessibilityAdjustableAction { direction in
                        turn(direction == .increment ? 1 : -1)
                    }
                    arrow(1)
                }
                .fixedSize()
                Spacer(minLength: 0)
            }
            if !guide && favoritesEnabled {
                let starred = print.frames.allSatisfy { $0.favorite == true }
                Button {
                    model.toggleFavorites(rollID: roll.id, frames: print.frames)
                    if print.frames.count == 2 {
                        model.feedback.post(starred ? L("两格已移出精选") : L("已收藏两格"), .album)
                    }
                    Haptics.shared.tick()
                } label: {
                    Image(systemName: starred ? "heart.fill" : "heart")
                        .foregroundStyle(starred ? MarkII.lightGold : MarkII.paper)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(print.frames.count == 2
                    ? (starred ? L("移出两格") : L("收藏两格"))
                    : (starred ? L("移出精选") : L("加入精选")))
                .accessibilityValue(print.frameTitle).accessibilityIdentifier("viewer.favorite")
            }
            if fromDesk && browsingTimeline {
                Button {
                    let slot = cursor.enlarged
                    zoom()
                    if let slot, cursor.selected != slot { cursor.select(slot % 2) }
                } label: { MarkAction(L("查看原卷"), primary: false) }
                    .frame(maxWidth: 204).accessibilityIdentifier("viewer.clipOriginal")
            } else if !guide || teachingExport || zooming || cursor.selected != nil {
                Button { export(print) } label: {
                    MarkAction(print.title, primary: !guide || zooming || teachingExport)
                        .contentTransition(.opacity)
                        .animation(reducePickupMotion ? nil : HalfMotion.optical, value: print.title)
                }
                    .overlay {
                        if (teachingExport && explainExport && !covered && !transferring) || (coachVisible && cursor.selected != nil) { TutorialOutline() }
                    }
                    .frame(maxWidth: 204).disabled(model.exportBusy)
                    .opacity(model.exportBusy ? 0.55 : 1)
                    .accessibilityIdentifier("viewer.export")
            }
        }
        // Keep the page controls and export action within the same rail.
        .dynamicTypeSize(...(layout.size.width < 430 ? DynamicTypeSize.xxLarge : .accessibility1))
        .frame(maxWidth: 900)
        .padding(.horizontal, layout.size.width > 354 ? 17 : 11)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.032).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { MarkII.line.frame(height: 0.5) }
    }

    private func arrow(_ delta: Int) -> some View {
        let canMove = (0..<total).contains(position + delta)
        return Button { Haptics.shared.tick(); turn(delta) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 50).contentShape(Rectangle())
        }
        .disabled(!canMove).opacity(canMove ? 1 : 0.26)
        .accessibilityLabel(delta < 0 ? (zooming ? L("上一格") : L("上一对")) : (zooming ? L("下一格") : L("下一对")))
        .accessibilityIdentifier(delta < 0 ? "viewer.previous" : "viewer.next")
    }

    private func zoom(_ slot: Int? = nil) {
        let previous = cursor.enlarged
        withAnimation(reducePickupMotion ? nil : HalfMotion.optical) { cursor.zoom(slot) }
        if cursor.enlarged != previous { Haptics.shared.detent() }
    }

    private func back() {
        if immersive { immersive = false }
        else if zooming && !browsingTimeline { zoom() }
        else if guide { model.guideMenu = true }
        else { close() }
    }
}

// Only the image plane moves. Keep decoding, controls and the committed selection
// outside the gesture's per-frame updates.
private struct PhotoPager<Photo: View, Neighbor: View>: View {
    let position: Int
    let count: Int
    let enabled: Bool
    let turn: (Int) -> Void
    let previous: Neighbor
    let next: Neighbor
    @ViewBuilder let photo: () -> Photo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var touching = false
    @State private var shift: CGFloat = 0
    @State private var origin: CGFloat?
    @State private var glide: DisplayCoast?

    // Only this modifier reads the offset on every display tick.
    private struct PageOffset: ViewModifier {
        @Binding var x: CGFloat
        func body(content: Content) -> some View { content.offset(x: x) }
    }

    var body: some View {
        GeometryReader { geo in
            let stride = geo.size.width + 10
            let plane = ZStack {
                previous.environment(\.albumPreviewPriority, .medium)
                    .offset(x: -stride).allowsHitTesting(false).accessibilityHidden(true)
                next.environment(\.albumPreviewPriority, .medium)
                    .offset(x: stride).allowsHitTesting(false).accessibilityHidden(true)
                photo()
            }
            .frame(width: geo.size.width, height: geo.size.height)

            plane.modifier(PageOffset(x: $shift))
                .clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(drag(stride))
                .onChange(of: touching) { _, down in
                    if !down && origin != nil { settle(0, stride, speed: 0) }
                }
                .onChange(of: geo.size.width) { _, _ in reset() }
                .onChange(of: enabled) { _, active in if !active { reset() } }
                .onDisappear { reset() }
        }
    }

    private func reset() {
        glide?.cancel()
        glide = nil
        origin = nil
        shift = 0
    }

    private func drag(_ stride: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 7, coordinateSpace: .global)
            .updating($touching) { _, down, _ in down = true }
            .onChanged { value in
                let dx = value.translation.width
                guard enabled, origin != nil || abs(dx) > abs(value.translation.height) * 1.2 else { return }
                if origin == nil {
                    InteractionMonitor.shared.begin(.page)
                    glide?.cancel()
                    glide = nil
                    origin = shift
                } else {
                    InteractionMonitor.shared.extend(.page)
                }
                let distance = (origin ?? 0) + dx
                let edge = distance > 0 ? position == 0 : position == count - 1
                shift = edge ? distance / (3 + abs(distance) / 38) : min(stride, max(-stride, distance))
            }
            .onEnded { value in
                guard enabled, origin != nil else { return }
                let speed = value.velocity.width
                let flick = abs(speed) > 440 && abs(value.translation.width) > 12
                let delta = (flick ? speed : shift) < 0 ? 1 : -1
                let commit = flick || (abs(shift) >= stride * 0.26 && speed * shift >= -200 * abs(shift))
                let valid = (0..<count).contains(position + delta) && shift * CGFloat(delta) <= 0
                settle(commit && valid ? delta : 0, stride, speed: abs(speed))
            }
    }

    private func settle(_ delta: Int, _ stride: CGFloat, speed: CGFloat) {
        // Rebase the three visible pages without moving their on-screen pixels.
        let distance = shift + CGFloat(delta) * stride
        let duration = reduceMotion ? 0.08 : min(0.24, max(0.10, 3 * abs(distance) / max(3600, speed)))
        origin = nil
        glide?.cancel()
        shift = distance
        if delta != 0 { turn(delta) }
        guard distance != 0 else { glide = nil; return }
        InteractionMonitor.shared.extend(.page)
        let driver = DisplayCoast()
        glide = driver
        driver.start(duration: duration) { progress in
            let t = 1 - progress
            shift = distance * t * t * t
            if progress == 1 { glide = nil }
        }
    }
}

private struct MagnifiedStill: View {
    @Environment(AppModel.self) private var model
    let roll: Roll
    let frame: Frame
    let bordered: Bool
    @Binding var scale: CGFloat
    let restore: () -> Void
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            let geometry = FilmGeometry(count: 1, bordered: bordered)
            let size = geometry.fitted(in: geo.size)
            let photo = geometry.photo(0, in: size)
            ZStack {
                if let image {
                    ZoomPhoto(image: image, scale: $scale, restore: restore)
                        .accessibilityLabel(L("第 \(frame.index) 格"))
                } else {
                    FrameStill(roll: roll, frame: frame, kind: .display)
                }
            }
            .frame(width: photo.width, height: photo.height)
            .clipped()
            .frame(width: size.width, height: size.height)
            .background {
                if bordered { FilmBorder(marks: FilmEdgeMarks(roll: roll, frames: [frame])) }
            }
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .task(id: frame.id) {
            guard let name = frame.posFileName else { return }
            let key = "\(roll.id.uuidString)/zoom/\(name)"
            let url = model.positiveURL(rollId: roll.id, fileName: name)
            // The zoom view owns the full decode. Keep ordinary spreads in
            // the display cache instead of evicting them for a transient zoom.
            let loaded = await ImageStore.shared.loadDisplay(key: key, url: url, maxSide: 2560, cacheResult: false)
            if !Task.isCancelled { image = loaded }
        }
        .onDisappear { image = nil }
    }
}

struct ZoomPhoto: UIViewRepresentable {
    var image: UIImage
    @Binding var scale: CGFloat

    let restore: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(scale: $scale, restore: restore) }

    func makeUIView(context: Context) -> PhotoScroll {
        let scroll = PhotoScroll()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.photo.image = image
        scroll.photo.contentMode = .scaleAspectFill
        scroll.photo.clipsToBounds = true
        scroll.photo.isAccessibilityElement = true
        scroll.addSubview(scroll.photo)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(tap)
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap(_:)))
        single.require(toFail: tap)
        scroll.addGestureRecognizer(single)
        return scroll
    }

    func updateUIView(_ scroll: PhotoScroll, context: Context) {
        context.coordinator.scale = $scale
        if scroll.photo.image !== image { scroll.photo.image = image }
        if !scroll.isZooming && abs(scroll.zoomScale - scale) > 0.01 {
            scroll.setZoomScale(scale, animated: !Haptics.reduceMotion)
        }
    }

    final class PhotoScroll: UIScrollView {
        let photo = UIImageView()
        private var fittedSize: CGSize = .zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !isZooming, bounds.size != fittedSize else { return }
            fittedSize = bounds.size
            let savedScale = zoomScale
            setZoomScale(1, animated: false)
            photo.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
            setZoomScale(savedScale, animated: false)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var scale: Binding<CGFloat>
        let restore: () -> Void
        init(scale: Binding<CGFloat>, restore: @escaping () -> Void) {
            self.scale = scale
            self.restore = restore
        }
        @objc func singleTap(_ recognizer: UITapGestureRecognizer) {
            restore()
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? PhotoScroll)?.photo
        }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let value = scrollView.zoomScale
            // A gesture owns its scale. The external button updates after layout.
            if scrollView.isZooming {
                DispatchQueue.main.async { self.scale.wrappedValue = value }
            }
        }
        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scroll = recognizer.view as? PhotoScroll else { return }
            let next: CGFloat = scroll.zoomScale > 1.1 ? 1 : 2.5
            scale.wrappedValue = next
            if next == 1 {
                scroll.setZoomScale(1, animated: !Haptics.reduceMotion)
            } else {
                let point = recognizer.location(in: scroll.photo)
                let size = CGSize(width: scroll.bounds.width / next, height: scroll.bounds.height / next)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                      width: size.width, height: size.height), animated: !Haptics.reduceMotion)
            }
        }
    }
}

func filmRebate(_ index: Int) -> String {
    let n = max(1, (index + 1) / 2)
    return index % 2 == 1 ? "\(n)" : "\(n)A"
}

private struct AlbumPreviewPriority: EnvironmentKey {
    static let defaultValue = TaskPriority.userInitiated
}

private extension EnvironmentValues {
    var albumPreviewPriority: TaskPriority {
        get { self[AlbumPreviewPriority.self] }
        set { self[AlbumPreviewPriority.self] = newValue }
    }
}

struct FrameStill: View {
    @Environment(\.albumPreviewPriority) private var priority
    enum Kind {
        case preview, display, negative
    }

    @Environment(AppModel.self) private var model
    var roll: Roll
    var frame: Frame
    var kind: Kind
    var empty: Color = Color(white: 0.12)
    @State private var image: UIImage?
    @State private var pinnedToken: String?

    var body: some View {
        Color.black
            .overlay {
                if let shown = (pinnedToken == token ? image : nil) ?? cached ?? placeholder {
                    Image(uiImage: shown)
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFill()
                } else {
                    empty
                }
            }
            .clipped()
            .task(id: token, priority: priority) {
                if let hit = cached {
                    pin(hit)
                    return
                }
                image = nil
                let loaded: UIImage?
                switch kind {
                case .preview:
                    loaded = await model.loadPreview(roll: roll, frame: frame, priority: priority)
                case .display:
                    loaded = await model.loadDisplay(roll: roll, frame: frame)
                case .negative:
                    loaded = await model.loadNegative(roll: roll, frame: frame)
                }
                guard !Task.isCancelled, let loaded else { return }
                pin(loaded)
            }
            .onDisappear { image = nil }
    }

    private var token: String {
        "\(kind)-\(roll.id.uuidString)-\(frame.id.uuidString)-\(frame.thumbFileName ?? frame.posFileName ?? "")-\(frame.developed)"
    }

    // A thumbnail can bridge a cache miss but must never satisfy the display request.
    private var placeholder: UIImage? {
        guard kind == .display else { return nil }
        return model.cachedPreview(roll: roll, frame: frame)
    }

    private var cached: UIImage? {
        switch kind {
        case .preview: model.cachedPreview(roll: roll, frame: frame)
        case .display: model.cachedDisplay(roll: roll, frame: frame)
        case .negative: model.cachedNegative(roll: roll, frame: frame)
        }
    }

    private func pin(_ loaded: UIImage) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            pinnedToken = token
            image = loaded
        }
    }
}

struct SettingsPanel: View {
    @Environment(\.dynamicTypeSize) private var settingsSize

    private var accountLayout: AnyLayout {
        settingsSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
    }
    private var experiments = AlbumExperiments()
    @AppStorage(PhotoAssignment.preferenceKey) private var assignmentsEnabled = false
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: HalfMotion.restore)) private var dragY: CGFloat = 0
    @State private var batch: ExportBatch?
    @State private var storage = LibraryStorage()
    @State private var measuredStorage = false
    @State private var clearingPreviews = false
    @State private var restoring = false
    @State private var backups = false
    @State private var diagnostics = ""
    @State private var reviewingRelease = false
    @State private var assemblyPreview: MembershipTier?
    private enum GuidePreview: String, Identifiable {
        case introduction, returning
        var id: String { rawValue }
    }
    @State private var guidePreview: GuidePreview?
    @State private var previewBackup = false
    @State private var copiedReport = false
    private enum SectionPage: String {
        case handbook, history, shooting, sound, output, storage, experiments, about
        var title: String {
            switch self {
            case .handbook: L("使用说明书")
            case .history: L("机身信息")
            case .shooting: L("拍摄")
            case .sound: L("声音与触感")
            case .output: L("显影与导出")
            case .storage: L("本机占用")
            case .experiments: L("实验功能")
            case .about: L("关于")
            }
        }
    }
    @State private var page: SectionPage?
    @State private var serviceBody: MembershipTier?

    var body: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            VStack(spacing: 0) {
                MarkHeader(title: page?.title ?? L("机身设置"), closeTitle: page == nil ? L("合上") : L("返回"), close: dismiss) { EmptyView() }
                    .contentShape(Rectangle()).simultaneousGesture(drag)
                if let page {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            // Keep the eight detail hierarchies out of the home screen's view type.
                            AnyView(detail(page))
                        }
                        .frame(maxWidth: 540)
                        .padding(layout.margin)
                        .frame(maxWidth: .infinity)
                    }.scrollBounceBehavior(.basedOnSize)
                } else if layout.split {
                    let panes = layout.desk ? AnyLayout(VStackLayout(spacing: 28))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
                    panes {
                        ScrollView(showsIndicators: false) { camera.padding(layout.desk ? 15 : 22) }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(width: layout.compactSpread ? layout.midX : nil,
                                   height: layout.desk ? layout.upperPane : nil)
                        if !layout.desk { MarkII.line.frame(width: 1) }
                        ScrollView(showsIndicators: false) { librarySettings.padding(22) }
                            .scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(maxWidth: 1040)
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) { camera; librarySettings }
                            .frame(maxWidth: 540)
                            .padding(.horizontal, 21).padding(.top, 17).padding(.bottom, 28)
                            .frame(maxWidth: .infinity)
                    }.scrollBounceBehavior(.basedOnSize)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { MarkSurface().ignoresSafeArea() }
            .opacity(reduceMotion ? 1 : 1 - min(0.16, Double(dragY) / 1400))
            .offset(y: reduceMotion ? 0 : dragY)
            .coveredByModal(batch != nil || restoring || serviceBody != nil || previewBackup)
        }
        .foregroundStyle(MarkII.paper).font(.subheadline)
        .buttonStyle(.plain).toggleStyle(MarkSwitch())
        .overlay {
            if previewBackup {
                BackupOfferDrawer(previewOnly: true) { previewBackup = false }
            } else if let serviceBody {
                RefinishBody(tier: serviceBody) { self.serviceBody = nil }
            } else if restoring {
                ArchivePanel(roll: nil) {
                    restoring = false
                    Task { storage = await model.libraryStorage() }
                }
            } else if let batch {
                ExportReview(batch) {
                    MarkII.dismiss { self.batch = nil }
                }.transition(.identity)
            }
        }
        .preferredColorScheme(.dark).statusBarHidden()
        .blocksFeedback(backups)
        .fullScreenCover(isPresented: $backups, onDismiss: {
            Task { storage = await model.libraryStorage() }
        }) { BackupPanel() }

        .task {
            // Don't lay out a temporary “0 bytes” label or resize the row mid-slide.
            async let measured = model.libraryStorage()
            if !reduceMotion { try? await Task.sleep(for: .seconds(HalfMotion.panelDuration)) }
            let result = await measured
            guard !Task.isCancelled else { return }
            storage = result
            measuredStorage = true
        }
        .onChange(of: model.tier) { _, _ in serviceBody = nil }
        .onChange(of: model.bodyHistory.serial(model.tier)) { _, _ in serviceBody = nil }
        .onChange(of: model.syncBodyHistory) { _, _ in serviceBody = nil }
        .accessibilityAction(.escape) {
            if serviceBody != nil { serviceBody = nil }
            else if batch == nil && !restoring { dismiss() }
        }
    }

    private var drag: some Gesture {
        HalfMotion.pull($dragY) { dismiss(velocity: $0) }
    }

    private func dismiss() { dismiss(velocity: 0) }

    private func dismiss(velocity: CGFloat) {
        if page != nil { page = nil; return }
        withAnimation(reduceMotion ? nil : HalfMotion.close(velocity)) { model.showSettings = false }
    }

    @ViewBuilder private func detail(_ page: SectionPage) -> some View {
        switch page {
        case .handbook: FieldGuide()
        case .history: BodyService(serviceBody: $serviceBody).id(model.tier)
        case .shooting: shootingSettings
        case .sound: soundSettings
        case .output: outputSettings
        case .storage: storageInfo
        case .experiments:
            option(L("摄影委托"), note: L("装卷时可选整卷主题或半格接龙。关闭后保留已选题目。"),
                   id: "assignments", on: assignmentsEnabled) { assignmentsEnabled = $0 }
            option(L("照片"), note: L("在相册中按时间浏览不同胶卷的照片。"),
                   id: "albumPhotos", on: experiments.photos) { experiments.photos = $0 }
            option(L("精选"), note: L("轻点爱心收藏照片，在相册中集中查看。关闭后保留收藏。"),
                   id: "albumFavorites", on: experiments.favorites) { experiments.favorites = $0 }
        case .about:
            about
        }
    }

    private var account: some View {
        let left = model.monthlyLimit.map { max(0, $0 - model.loadsThisMonth) }
        let total = model.monthlyLimit.map { L("每月 \($0) 卷") } ?? L("每月不限卷")
        let balance = left.map { L("本月剩余 \($0) 卷") } ?? L("本月已装 \(model.loadsThisMonth) 卷")
        return Button { Haptics.shared.chrome(); model.openMembership() } label: {
            accountLayout {
                VStack(alignment: .leading, spacing: 8) {
                    Text("HALF CAM   " + model.tier.title)
                        .font(.system(size: 16, weight: .semibold, design: .serif))
                    Text(total + " · " + balance).font(.system(size: 12))
                        .foregroundStyle((left ?? 2) <= 1 ? Color(hex: 0xffb06e) : MarkII.silver)
                }
                if !settingsSize.isAccessibilitySize { Spacer(minLength: 0) }
                VStack(alignment: settingsSize.isAccessibilitySize ? .leading : .trailing, spacing: 9) {
                    HStack(spacing: 6) {
                        Text(L("会员"))
                        Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                    }.font(.subheadline.weight(.medium))
                        .foregroundStyle(MarkII.silver)
                    Text(L("加急券 \(model.skipTickets) 张")).font(.system(size: 12))
                }
            }
            .lineLimit(2).minimumScaleFactor(0.84)
            .padding(12).frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("settings.membership")
    }

    private func sectionLink(_ destination: SectionPage, value: String? = nil) -> some View {
        row {
            Button {
                Haptics.shared.chrome()
                page = destination
            } label: { actionLabel(destination.title, value: value) }
            .accessibilityIdentifier("settings.section.\(destination.rawValue)")
        }
    }

    private var soundSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            option(L("机械音效"), id: "sound", on: model.soundOn) {
                model.soundOn = $0
                model.applyFeel()
                if $0 { Soundboard.shared.play("lever") }
            }
            if model.soundOn {
                option(L("暗房水声"), id: "water", on: model.ambientSound) {
                    model.ambientSound = $0
                    model.applyFeel()
                }
            }
            row {
                HStack {
                    Text(L("触感"))
                    Spacer(minLength: 3)
                    MarkSegment(labels: [L("关"), L("轻"), L("标准")],
                                selected: model.hapticOn ? (model.softHaptics ? 1 : 2) : 0) { choice in
                        model.hapticOn = choice != 0
                        model.softHaptics = choice == 1
                        model.applyFeel()
                    }.frame(maxWidth: 182)
                }
            }
        }
    }

    private var camera: some View {
        VStack(alignment: .leading, spacing: 0) {
            account
            Button {
                Haptics.shared.chrome()
                page = .history
            } label: {
                let layout = settingsSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Text(L("机身信息"))
                    HStack(spacing: 12) {
                        if !settingsSize.isAccessibilitySize { Spacer(minLength: 0) }
                        ShutterRegister(count: model.bodyHistory.shots(model.tier))
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(MarkII.silver)
                    }
                }
                .padding(.vertical, 8).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(L("机身信息") + " " + L("累计快门"))
            .accessibilityValue(String(model.bodyHistory.shots(model.tier)))
            .accessibilityIdentifier("settings.bodyHistory")
            MarkII.line.frame(height: 0.55)
            sectionLink(.shooting, value: CaptureLocation.shared.blocked ? L("定位受限") : nil)
            sectionLink(.sound)
            sectionLink(.output)
        }
    }

    private var shootingSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            option(L("严格模式"), note: model.strictMode ? L("拍满后才能卸卷") : L("可提前卸卷，剩余格数作废"),
                   id: "strict", on: model.strictMode, update: model.setStrictMode)
            option(L("取景网格"), id: "grid", on: model.showsGrid) { model.showsGrid = $0 }
            if model.camera.macroAvailable {
                option(L("自动微距"), id: "macro", on: model.autoMacro, update: model.setAutoMacro)
            }
            if model.camera.proRAWSupported {
                option("Apple ProRAW", note: L("保留更多影像细节，占用更多存储空间，保存稍慢。\niOS 27 及以上版本显影时，兼容的 ProRAW 照片会自动使用 RAW 9。"), id: "raw",
                       on: model.proRAW, update: model.setProRAW)
            }
            let location = CaptureLocation.shared
            option(L("记录拍摄位置"), note: location.blocked ? L("请在系统设置中允许定位并开启精确位置。") : L("单格保留位置，两格相距不超过 100 米时对页保留左格位置。"),
                   id: "location", on: location.enabled, update: location.setEnabled)
            if location.blocked, let url = URL(string: UIApplication.openSettingsURLString) {
                row { Link(L("打开系统设置"), destination: url) }
            }
        }
    }

    private var outputSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            option(L("显影后自动导出"), note: model.autoExportPrints ? L("自动导出保留片边，仅适用于之后显影的胶卷，体验卷除外。") : nil,
                   id: "autoExport", on: model.autoExportPrints, update: model.setAutoExportPrints)
            let count = model.unexportedFrameCount
            row {
                Button { batch = ExportBatch(model: model) } label: {
                    actionLabel(count > 0 ? L("导出剩余照片") : L("已全部导出"), value: count > 0 ? L("\(count) 张") : "✓",
                                showArrow: count > 0)
                }
                .disabled(count == 0 || model.exportBusy)
                .opacity(count == 0 || model.exportBusy ? 0.55 : 1)
                .accessibilityIdentifier("settings.export")
            }
        }
    }

    private var librarySettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            label(L("存储与备份"))
            sectionLink(.storage, value: measuredStorage ? LibraryStorage.size(storage.total) : nil)
            row {
                Button { Haptics.shared.chrome(); backups = true } label: {
                    actionLabel(L("备份与迁移"), value: BackupService.shared.enabled ? "iCloud" : nil)
                }
                .accessibilityIdentifier("settings.backups")
            }
            row {
                Button { Haptics.shared.chrome(); restoring = true } label: {
                    actionLabel(L("恢复单卷归档"))
                }
                .accessibilityIdentifier("settings.restoreArchive")
                .disabled(model.exportBusy)
            }
            label(L("通用"))
            sectionLink(.handbook)
            preferences
            sectionLink(.experiments)
            sectionLink(.about)
        }
    }

    private var preferences: some View {
        Group {
            row {
                Menu {
                    Picker(L("语言"), selection: Binding(get: { model.language }, set: { language in
                        guard language != model.language else { return }
                        Haptics.shared.tick()
                        model.setLanguage(language)
                    })) {
                        ForEach(AppLanguage.allCases) { item in Text(item.menuTitle).tag(item) }
                    }
                } label: {
                    HStack {
                        Text(L("语言"))
                        Spacer()
                        Text(model.language.menuTitle).font(.system(size: 14))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11))
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .tint(MarkII.paper).accessibilityIdentifier("settings.language")
            }
            row {
                Button { Haptics.shared.latch(); model.startOrResumeGuide() } label: {
                    actionLabel(model.guidePaused || model.guideRollID != nil ? L("继续引导") : L("新手引导"))
                }
                .disabled(!model.canStartGuide)
                .accessibilityIdentifier("settings.guide")
            }
            row {
                Button {
                    Haptics.shared.chrome()
                    Task { await model.membership.restore() }
                } label: {
                    actionLabel(model.membership.restoring ? L("正在恢复") : L("恢复购买"))
                }
                .disabled(model.membership.purchasing)
                .accessibilityIdentifier("settings.restore")
            }
        }
    }

    private var storageInfo: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("本机占用"))
                Spacer()
                if measuredStorage {
                    Text(model.rolls.isEmpty && storage.previews == 0 ? L("暂无胶卷") : LibraryStorage.size(storage.total)).monospacedDigit()
                } else {
                    ProgressView()
                }
            }
            if storage.originals + storage.prints > 0 && storage.total > 0 {
                GeometryReader { geo in
                    let unit = geo.size.width / CGFloat(storage.total)
                    HStack(spacing: 0) {
                        Rectangle().fill(MarkII.brass).frame(width: unit * CGFloat(storage.originals))
                        Rectangle().fill(MarkII.steel).frame(width: unit * CGFloat(storage.prints))
                        Color.white.opacity(0.15)
                    }
                }
                .frame(height: 5).clipShape(Capsule()).accessibilityHidden(true)
                HStack(spacing: 14) {
                    storageKey(L("底片原件"), bytes: storage.originals, color: MarkII.gold)
                    storageKey(L("显影成片"), bytes: storage.prints, color: MarkII.silver)
                }
            }
            if !model.pendingRollRemovals.isEmpty {
                Button {
                    model.retryRollCleanup()
                    if model.pendingRollRemovals.isEmpty { Haptics.shared.latch() }
                    else { Haptics.shared.failure() }
                    Task { storage = await model.libraryStorage() }
                } label: {
                    MarkAction(L("重试清理已删除胶卷的文件"), primary: false)
                }
                .disabled(clearingPreviews)
                .accessibilityIdentifier("settings.retryRollCleanup")
            }
            if storage.previews > 0 {
                MarkII.line.frame(height: 0.55).padding(.top, 5)
                let size = LibraryStorage.size(storage.previews)
                Button {
                    clearingPreviews = true
                    Haptics.shared.chrome()
                    Task {
                        storage = await model.libraryStorage(clearPreviews: true)
                        clearingPreviews = false
                    }
                } label: {
                    HStack {
                        Text(L("清理预览缓存"))
                        Spacer()
                        if clearingPreviews { ProgressView() } else { Text(size).monospacedDigit() }
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(MarkII.lightGold)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .disabled(clearingPreviews)
                .accessibilityIdentifier("settings.clearPreviews")
            }
            if storage.removed > 0 {
                Text(L("已释放") + " " + LibraryStorage.size(storage.removed))
                    .font(.system(size: 13)).foregroundStyle(MarkII.lightGold)
            }
            if storage.previews > 0 && storage.removed == 0 && !clearingPreviews {
                Text(L("保留底片和成片，预览可重新生成。"))
                    .font(.system(size: 12)).foregroundStyle(MarkII.muted)
            }
        }.padding(.vertical, 16)
        .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.55) }
    }

    private func storageKey(_ title: String, bytes: Int64, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title + "  " + LibraryStorage.size(bytes)).monospacedDigit()
        }
        .font(.system(size: 12)).foregroundStyle(MarkII.silver)
    }

    private var diagnosticTools: some View {
        VStack(alignment: .leading, spacing: 0) {
            DisclosureGroup(L("显影诊断")) {
                Text(verbatim: diagnostics).font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .task { diagnostics = await Task.detached { DevelopDiagnostics.report() }.value }
                Button {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": diagnostics]],
                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                    Haptics.shared.chrome()
                    copiedReport = true
                } label: {
                    Text(copiedReport ? L("诊断信息已复制") : L("复制显影诊断信息"))
                        .frame(minHeight: 44)
                }
                .disabled(diagnostics.isEmpty)
                .task(id: copiedReport) {
                    guard copiedReport else { return }
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { copiedReport = false }
                }
            }
            .foregroundStyle(MarkII.silver).font(.system(size: 13)).tint(MarkII.silver)
            .padding(.vertical, 6)
        }.padding(.top, 8)
    }

    private var lab: some View {
        DisclosureGroup(L("测试")) {
            Button { guidePreview = .introduction } label: { actionLabel(L("预览首次安装引导")) }
                .accessibilityIdentifier("settings.preview.introduction")
            Button { guidePreview = .returning } label: { actionLabel(L("预览老用户引导")) }
                .accessibilityIdentifier("settings.preview.returning")
            Button { previewBackup = true } label: { actionLabel(L("预览备份弹窗")) }
                .accessibilityIdentifier("settings.preview.backup")
            ForEach([MembershipTier.yearly, .lifetime]) { tier in
                Button { assemblyPreview = tier } label: {
                    actionLabel(tier == .yearly ? L("试播年卡动画") : L("试播买断动画"))
                }
                .accessibilityIdentifier("settings.preview.\(tier.rawValue)")
            }
            Button { model.addSkipTickets(3) } label: {
                actionLabel(L("加 3 张加急券"))
            }
            Text(L("只加本机余数，不走商店")).font(.system(size: 12))
            let choice = model.membership.debugTier.flatMap { MembershipTier.allCases.firstIndex(of: $0) }
            MarkSegment(labels: [L("跟商店")] + MembershipTier.allCases.map(\.title),
                        selected: choice.map { $0 + 1 } ?? 0) { index in
                model.membership.setDebugTier(index == 0 ? nil : MembershipTier.allCases[index - 1])
                model.syncSkipGrant()
            }
            Text(L("立刻切档。跟商店 = 真实购买，只在测试包生效")).font(.system(size: 12))
        }
        .sheet(item: $guidePreview) { preview in
            GuideIntroduction(previewOnly: true, returning: preview == .returning,
                              begin: { guidePreview = nil }, skip: { guidePreview = nil })
        }
        .fullScreenCover(item: $assemblyPreview) { tier in
            MembershipThanks(tier: tier, title: L("\(tier.title)已开通"), returnTitle: L("返回"),
                             showRenewal: false) { assemblyPreview = nil }
                .foregroundStyle(MarkII.paper).buttonStyle(.plain).statusBarHidden()
                .modifier(MarkWindow())
        }
        .padding(.vertical, 7).font(.system(size: 13)).foregroundStyle(MarkII.silver).tint(MarkII.silver)
    }

    private var about: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 7) {
                Text(verbatim: "HALF CAM").font(.title2.weight(.black)).tracking(1)
                Text(verbatim: "Mark II   /   \(version) (\(build))")
                    .font(.footnote.monospaced()).foregroundStyle(MarkII.silver)
            }
            .frame(maxWidth: .infinity).padding(.top, 8).padding(.bottom, 26)
            row {
                Button { reviewingRelease = true } label: {
                    AboutRow(title: L("更新记录"), icon: "clock.arrow.circlepath")
                }
                .sheet(isPresented: $reviewingRelease) { ReleaseNotes(reviewing: true) }
            }
            row { UsageConsent() }
            row {
                Link(destination: Legal.page) {
                    AboutRow(title: L("法律信息 · 隐私政策"), icon: "doc.text", external: true)
                }
            }
            diagnosticTools.padding(.top, 16)
            if AppLab.enabled { lab }
            Text(L("点机身铭牌也能打开设置。"))
                .font(.footnote).foregroundStyle(MarkII.muted).padding(.vertical, 18)
        }
        .buttonStyle(.plain)
    }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content().frame(maxWidth: .infinity, minHeight: MarkSpacing.row, alignment: .leading)
            .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.55) }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold))
            .foregroundStyle(MarkII.lightGold).padding(.top, MarkSpacing.section).padding(.bottom, 5)
    }

    private func actionLabel(_ title: String, value: String? = nil, showArrow: Bool = true) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 0)
            if let value { Text(value).font(.system(size: 13)).foregroundStyle(MarkII.silver) }
            if showArrow { Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(MarkII.silver) }
        }
        .padding(.vertical, 6).frame(minHeight: 44).contentShape(Rectangle())
    }

    private func option(_ title: String, note: String? = nil, id: String, on: Bool,
                        update: @escaping (Bool) -> Void) -> some View {
        row {
            Toggle(isOn: Binding(get: { on }, set: update)) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                    if let note {
                        Text(note).font(.system(size: 12)).lineSpacing(2).foregroundStyle(MarkII.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, note == nil ? 0 : 7)
            .accessibilityIdentifier("settings.\(id)")
        }
    }
}

private struct ShutterRegister: View {
    let count: Int
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 21

    var body: some View {
        let raw = String(count)
        let padding = max(0, 6 - raw.count)
        let digits = Array(String(repeating: "0", count: padding) + raw)
        // The register expands past six digits rather than rolling over.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 1.5) {
                ForEach(digits.indices, id: \.self) { i in
                    Text(verbatim: String(digits[i]))
                        .font(.system(size: size, weight: .semibold, design: .monospaced))
                        .foregroundStyle(i < padding ? MarkII.muted.opacity(0.68) : MarkII.paper)
                        .frame(width: size * 0.87, height: size * 1.42)
                        .background(LinearGradient(colors: [Color(hex: 0x131311), Color(hex: 0x403d37),
                                                            Color(hex: 0x292824), Color(hex: 0x121210)],
                                                   startPoint: .top, endPoint: .bottom))
                        .overlay { Rectangle().fill(.black.opacity(0.22)).frame(height: 0.65) }
                }
            }.fixedSize()
            Text(verbatim: raw).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.55)
                .padding(.horizontal, 5)
        }
        .padding(3)
        .background(.black, in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(MarkII.line))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

private extension MembershipTier {
    var finishName: String {
        switch self {
        case .free: L("银色")
        case .yearly: L("黄铜")
        case .lifetime: L("黑金")
        }
    }
}

// Decide the direction before the enclosing settings scroll view starts moving.
private struct ClothPan: UIViewRepresentable {
    let drag: (UIPanGestureRecognizer) -> Void

    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) { view.drag = drag }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var drag: ((UIPanGestureRecognizer) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(moved))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)
        }

        required init?(coder: NSCoder) { nil }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let delta = pan.translation(in: self)
            return abs(delta.x) > abs(delta.y)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer && isDescendant(of: scroll)
        }

        @objc private func moved(_ pan: UIPanGestureRecognizer) { drag?(pan) }
    }
}

private struct BodyCloth: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var point: CGPoint?
    let tier: MembershipTier
    let plate: Bool

    var body: some View {
        ClothPan { pan in
            let location = pan.location(in: pan.view)
            point = pan.state == .began || pan.state == .changed ? location : nil
            guard pan.state == .ended, let size = pan.view?.bounds.size else { return }
            let delta = pan.translation(in: pan.view)
            let dx = abs(delta.x)
            guard model.tier == tier, dx >= 32, dx > abs(delta.y),
                  size.width > 0, size.height > 0 else { return }
            let start = location.x - delta.x
            let low = max(0, min(start, location.x))
            let high = min(size.width, max(start, location.x))
            guard high - low >= 32 else { return }
            var regions: [BodySurface] = []
            if plate { regions = [.plate] }
            else {
                if min(high, size.width / 2) - low >= 26 { regions.append(.shutter) }
                if high - max(low, size.width / 2) >= 26 { regions.append(.wheel) }
            }
            regions.removeAll { model.bodyHistory.finish(tier, surface: $0).dust <= 0 }
            guard !regions.isEmpty else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                for region in regions { model.bodyHistory.wipe(region, on: tier) }
            }
            let speed = min(1, abs(pan.velocity(in: pan.view).x) / 1100)
            Soundboard.shared.play("cloth", rate: Float(0.86 + 0.25 * speed))
            Haptics.shared.cloth()
        }
        .overlay {
            if let point, !reduceMotion {
                Circle().fill(RadialGradient(colors: [MarkII.paper.opacity(0.18), .clear],
                                              center: .center, startRadius: 0, endRadius: 38))
                    .frame(width: 76, height: 76).position(point)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct BodyInspector: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var factory: Bool
    @State private var detail = 0

    @State private var enlarged = false
    @State private var cleaning: MembershipTier?
    @State private var acknowledged = false
    private var tier: MembershipTier { model.tier }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                selector
                Button { enlarged = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(L("放大查看"))
                .accessibilityIdentifier("body.enlarge")
            }
            preview.onTapGesture { enlarged = true }
            comparison
        }
        .fullScreenCover(isPresented: $enlarged) {
            VStack(spacing: 6) {
                MarkHeader(title: L("机身信息"), closeID: "body.close", close: { enlarged = false }) { EmptyView() }
                GeometryReader { bounds in
                    ScrollView {
                        VStack(spacing: 6) {
                            selector.padding(.horizontal, 16)
                            preview
                            comparison
                            if !factory { cleaningControls }
                        }
                        .frame(maxWidth: 620)
                        .frame(maxWidth: .infinity, minHeight: bounds.size.height)
                    }.scrollBounceBehavior(.basedOnSize)
                }
            }
            .coveredByModal(cleaning != nil)
            .overlay {
                if let cleaning { cleanConfirmation(cleaning) }
            }
            .onDisappear { cleaning = nil }
            .buttonStyle(.plain)
            .foregroundStyle(MarkII.paper)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { MarkSurface().ignoresSafeArea() }
            .preferredColorScheme(.dark)
            .statusBarHidden()
        }
    }

    @ViewBuilder private var cleaningControls: some View {
        let finish = model.bodyHistory.finish(tier)
        if finish.dust > 0 {
            Text(L("在特写上横向轻擦，可单独清洁快门、拨轮或铭牌。"))
                .font(.footnote).foregroundStyle(MarkII.silver)
                .multilineTextAlignment(.center).padding(.horizontal)
            Button {
                acknowledged = false
                cleaning = tier
            } label: {
                Label(L("清洁机身"), systemImage: "paintbrush")
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .foregroundStyle(MarkII.lightGold)
            .accessibilityHint(L("清除浮尘和油印，保留磨损与氧化。"))
            .accessibilityIdentifier("body.clean")
        } else if finish.level > 0 {
            Text(L("机身已洁净，无需擦拭。"))
                .font(.footnote).foregroundStyle(MarkII.silver)
                .accessibilityIdentifier("body.clean.done")
        }
    }

    private func cleanConfirmation(_ target: MembershipTier) -> some View {
        let allowed = acknowledged && !factory && target == tier && model.bodyHistory.finish(target).dust > 0
        return MarkDrawer(cancel: { cleaning = nil }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("清洁机身")).drawerHeading()
                Text(L("清除浮尘和油印，保留磨损与氧化。"))
                    .font(.subheadline).foregroundStyle(MarkII.silver)
                Button { acknowledged.toggle() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: acknowledged ? "checkmark.square.fill" : "square")
                            .font(.title3).foregroundStyle(MarkII.lightGold).accessibilityHidden(true)
                        Text(L("确认清洁整台机身")).multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityValue(acknowledged ? L("开") : L("关"))
                .accessibilityAddTraits(.isToggle)
                .accessibilityIdentifier("clean.acknowledge")
            }
        } actions: {
            HStack(spacing: 10) {
                Button { cleaning = nil } label: { MarkAction(L("取消"), primary: false) }
                    .accessibilityIdentifier("clean.cancel")
                Button {
                    guard allowed else { return }
                    cleaning = nil
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.32)) {
                        model.bodyHistory.clean(target)
                    }
                    Soundboard.shared.play("cloth", rate: 0.94)
                    Haptics.shared.cloth()
                    UIAccessibility.post(notification: .announcement, argument: L("已清除浮尘和油印，保留使用痕迹"))
                } label: { MarkAction(L("清洁机身")) }
                .disabled(!allowed).opacity(allowed ? 1 : 0.36)
                .accessibilityIdentifier("clean.confirm")
            }
        }
    }

    private var selector: some View {
        MarkSegment(labels: [L("快门与拨轮"), L("铭牌")], selected: detail) {
            detail = $0
        }.accessibilityIdentifier("body.details")
    }

    private var preview: some View {
        Color.clear.aspectRatio(2.3, contentMode: .fit)
            .overlay {
                CameraView(previewTrim: tier, inspectionDetail: detail == 0 ? .controls : .plate,
                           factoryPreview: factory)
                    .id(factory)
                    .transition(.opacity)
                    .overlay(RadialGradient(colors: [.clear, .black.opacity(0.28)],
                                            center: .center, startRadius: 56, endRadius: 240))
            }
            .overlay {
                if !factory && model.bodyHistory.finish(tier).dust > 0 {
                    BodyCloth(tier: tier, plate: detail == 1)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MarkII.line).allowsHitTesting(false))
            .accessibilityHidden(true)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var comparison: some View {
        if model.bodyHistory.finish(tier).level > 0 {
            Button {
                Haptics.shared.tick()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { factory.toggle() }
            } label: {
                HStack(spacing: 8) {
                    if factory {
                        Text(L("出厂状态")).font(.caption.weight(.medium))
                            .foregroundStyle(MarkII.paper)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(MarkII.line, in: RoundedRectangle(cornerRadius: 4))
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "rectangle.on.rectangle").accessibilityHidden(true)
                    }
                    Text(factory ? L("查看当前机身") : L("对比出厂状态"))
                }
                .font(.subheadline).foregroundStyle(MarkII.lightGold)
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityValue(factory ? L("出厂状态") : tier.finishName)
            .accessibilityIdentifier("body.compare")
        } else {
            Text(L("前 36 次快门保持出厂外观。"))
                .font(.footnote).foregroundStyle(MarkII.silver).frame(minHeight: 44)
        }
    }
}

private struct BodyLogbook: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    let tier: MembershipTier
    private var history: BodyHistory { model.bodyHistory }

    private var firstShot: String {
        guard let date = history.firstShot(tier) else {
            return history.shots(tier) == 0 ? "—" : L("未记录")
        }
        return date.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(locale))
    }

    private func reading(_ title: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).fixedSize().foregroundStyle(MarkII.silver)
                Spacer(minLength: 8)
                Text(verbatim: value).monospacedDigit().fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(MarkII.silver)
                Text(verbatim: value).monospacedDigit()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 8).accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            reading(L("首次快门"), firstShot)
            // The current body's total is already displayed in the mechanical register.
            if tier != model.tier { reading(L("累计快门"), String(history.shots(tier))) }
            reading(L("累计过片"), String(history.advances(tier)))
            reading(L("完成双曝"), String(history.doubles(tier)))
            if history.serviced(tier) {
                reading(L("翻新后快门"), String(history.wear(tier)))
            }
        }.font(.subheadline)
    }
}

private struct BodyIdentity: View {
    @Environment(AppModel.self) private var model
    let tier: MembershipTier

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tier.finishName).font(.subheadline.weight(.medium))
                .foregroundStyle(tier == model.tier ? MarkII.lightGold : MarkII.silver)
            Text(verbatim: model.bodyHistory.serial(tier)).font(HalfType.mono(11))
                .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(MarkII.silver)
                .accessibilityLabel(L("机身编号") + " " + model.bodyHistory.serial(tier))
        }
    }
}

private struct BodyService: View {
    @Environment(AppModel.self) private var model
    @Binding var serviceBody: MembershipTier?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var factory = false
    private enum Focus { case register, service }
    @AccessibilityFocusState private var focus: Focus?

    private func register(_ tier: MembershipTier, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("累计快门（次）")).font(.footnote).foregroundStyle(MarkII.silver)
                .frame(maxWidth: .infinity, alignment: .trailing)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    BodyIdentity(tier: tier).fixedSize()
                    Spacer(minLength: 0)
                    ShutterRegister(count: count).fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    BodyIdentity(tier: tier)
                    ShutterRegister(count: count)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("机身信息") + " " + tier.finishName + " " + L("累计快门"))
        .accessibilityValue(String(count) + ", " + L("机身编号") + " " + model.bodyHistory.serial(tier))
        .accessibilityIdentifier("settings.shutterCount")
    }

    var body: some View {
        let tier = model.tier
        VStack(spacing: 0) {
            register(tier, count: model.bodyHistory.shots(tier))
                .padding(.vertical, 12)
                .accessibilityFocused($focus, equals: .register)
            BodyInspector(factory: $factory)
            MarkII.line.frame(height: 1)
            BodyLogbook(tier: tier).padding(.top, 4)
            Text(L("过片和双曝从支持记录的版本开始统计。"))
                .font(.footnote).foregroundStyle(MarkII.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
            BodyRecords()
            MarkII.line.frame(height: 1)
            BodySyncControl()
            if model.bodyHistory.finish(tier).level > 0 {
                MarkII.line.frame(height: 1)
                Button(L("翻新当前机身")) { serviceBody = tier }
                    .font(.subheadline).foregroundStyle(MarkII.silver)
                    .frame(minHeight: 44).padding(.bottom, 4).disabled(factory).opacity(factory ? 0.38 : 1)
                    .accessibilityFocused($focus, equals: .service)
                    .accessibilityIdentifier("settings.refinish")
            }
        }
        .padding(.horizontal, 12)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MarkII.line))
        .padding(.top, 10)
        .onChange(of: model.bodyHistory.finish(tier).level > 0) { _, worn in
            if !worn { factory = false }
        }
        .onChange(of: serviceBody) { _, next in
            if next == nil {
                focus = model.bodyHistory.finish(tier).level > 0 ? .service : .register
            }
        }
    }
}

private struct BodySyncControl: View {
    @Environment(AppModel.self) private var model

    private var explanation: String {
        if model.bodySyncIssue { return L("机身记录同步暂停，新的使用记录仍保存在本机。") }
        if !model.bodyCloudAvailable { return L("登录 iCloud 并开启 iCloud 云盘后可同步机身记录。") }
        if model.syncBodyHistory { return L("翻新会同步到其他设备。关闭同步后仅显示本机记录。") }
        return L("合并同一 iCloud 账户下的机身编号、计数与磨损，不含照片。")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(L("同步机身记录到 iCloud"), isOn: Binding(
                get: { model.syncBodyHistory }, set: { model.setBodySync($0) }
            ))
            .disabled(!model.bodyCloudAvailable && !model.syncBodyHistory)
            .accessibilityIdentifier("settings.bodySync")
            Text(explanation).font(.footnote).foregroundStyle(MarkII.silver)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 12)
    }
}

private struct BodyRecords: View {
    @Environment(AppModel.self) private var model
    @State private var open = false

    var body: some View {
        let history = model.bodyHistory
        MarkII.line.frame(height: 1)
        DisclosureGroup(isExpanded: $open) {
            ForEach(MembershipTier.allCases.filter { $0 != model.tier }) { tier in
                VStack(alignment: .leading, spacing: 4) {
                    BodyIdentity(tier: tier).padding(.top, 10)
                    BodyLogbook(tier: tier)
                    MarkII.line.frame(height: 1)
                }
            }
            HStack {
                Text(L("全部机身累计快门"))
                Spacer()
                Text(verbatim: String(history.total)).monospacedDigit()
            }.padding(.vertical, 10).accessibilityElement(children: .combine)
        } label: {
            Text(L("其他机身记录")).frame(minHeight: 44)
        }
        .font(.subheadline).tint(MarkII.silver)
    }
}

private struct RefinishBody: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppModel.self) private var model
    let tier: MembershipTier
    let dismiss: () -> Void
    @State private var acknowledged = false

    private var canRefinish: Bool {
        acknowledged && model.tier == tier && model.bodyHistory.finish(tier).level > 0
    }

    var body: some View {
        MarkDrawer(cancel: dismiss) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("翻新当前机身")).drawerHeading()
                Text(verbatim: model.bodyHistory.serial(tier)).font(HalfType.mono(14))
                    .foregroundStyle(MarkII.lightGold)
                Text(L("保留编号和累计记录。磨损清除后无法恢复。")).font(.subheadline).foregroundStyle(MarkII.silver)
                if model.syncBodyHistory {
                    Text(L("此操作也会清除其他同步设备上这台机身的磨损。"))
                        .font(.footnote).foregroundStyle(MarkII.lightGold)
                }
                Button {
                    acknowledged.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: acknowledged ? "checkmark.square.fill" : "square")
                            .font(.title3).foregroundStyle(MarkII.lightGold)
                        Text(L("确认清除当前机身的磨损")).multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                }
                .accessibilityLabel(L("确认清除当前机身的磨损"))
                .accessibilityValue(acknowledged ? L("开") : L("关"))
                .accessibilityAddTraits(.isToggle)
                .accessibilityIdentifier("refinish.acknowledge")
            }
        } actions: {
            let actions = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            actions {
                Button(action: dismiss) { MarkAction(L("取消"), primary: false) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("refinish.cancel")
                Button(role: .destructive) {
                    guard canRefinish else { return }
                    model.bodyHistory.polish(tier)
                    dismiss()
                    model.feedback.post(L("已翻新，累计记录已保留"), .album)
                } label: { MarkAction(L("翻新当前机身"), destructive: true) }
                .disabled(!canRefinish).opacity(canRefinish ? 1 : 0.36)
                .accessibilityIdentifier("refinish.confirm")
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }
}

private extension View {
    func albumPage(active: Bool) -> some View {
        opacity(active ? 1 : 0)
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
    }
}

private enum AlbumMode: Hashable {
    case rolls, photos, favorites
    var title: String {
        switch self {
        case .rolls: L("胶卷")
        case .photos: L("照片")
        case .favorites: L("精选")
        }
    }
}

private struct RollOverview: View {
    @Environment(\.dismiss) private var dismiss
    let roll: Roll
    let page: Int
    let open: (Int) -> Void

    var body: some View {
        VStack(spacing: 12) {
            SheetHeader(title: roll.albumTitle, close: { dismiss() }) {
                Text(L("\(roll.frames.count) 格")).font(.footnote.monospacedDigit())
            }
            ProofGrid(roll: roll, page: page, singles: roll.isTutorial, open: open)
                .padding(.horizontal, 18).padding(.bottom, 12)
        }
        .foregroundStyle(MarkII.paper)
        .background { MarkSurface(material: .album).ignoresSafeArea() }
        .presentationDetents(roll.isTutorial ? [.medium, .large] : [.large])
        .preferredColorScheme(.dark)
    }
}

// Store positions, never decoded images. Resolve against the current roll on tap.
struct AlbumMonth: Identifiable, Sendable {
    struct Item: Identifiable, Sendable {
        let id: UUID
        let rollID: UUID
        let slot: Int
        let date: Date
    }
    let id: Int
    let items: [Item]

    static func build(_ rolls: [Roll], favorites: Bool, ascending: Bool, developed: Bool, included: Set<UUID>? = nil) -> [Self] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let local = TimeZone.current
        var sections = [Int: [Item]]()
        // A burst of frames usually shares a local day. The time-zone offset
        // must be applied before bucketing, including for pre-1970 dates.
        var monthByDay = [Double: Int]()
        for roll in rolls {
            if Task.isCancelled { return [] }
            for (slot, frame) in roll.frames.enumerated() where !favorites || frame.favorite == true {
                if included?.contains(frame.id) == false { continue }
                let date = developed ? (roll.developedAt ?? roll.loadedAt) : frame.shotAt
                let offset = developed ? local.secondsFromGMT(for: date) :
                    (frame.shotUTCOffset ?? local.secondsFromGMT(for: date))
                let localDate = date.addingTimeInterval(Double(offset))
                let day = floor(localDate.timeIntervalSince1970 / 86400)
                let month: Int
                if let hit = monthByDay[day] {
                    month = hit
                } else {
                    let parts = calendar.dateComponents([.year, .month], from: localDate)
                    month = (parts.year ?? 0) * 100 + (parts.month ?? 0)
                    monthByDay[day] = month
                }
                sections[month, default: []].append(Item(id: frame.id, rollID: roll.id, slot: slot, date: date))
            }
        }
        return sections.keys.sorted { ascending ? $0 < $1 : $0 > $1 }.map { month in
            let items = sections[month, default: []].sorted { ascending ? $0.date < $1.date : $0.date > $1.date }
            return Self(id: month, items: items)
        }
    }
}

// Freeze the displayed order, never the photos or their mutable favorite/export flags.
struct AlbumSequence {
    private(set) var items: [AlbumMonth.Item]
    private(set) var index: Int
    let favorites: Bool
    var current: AlbumMonth.Item { items[index] }

    init?(months: [AlbumMonth], id: UUID, favorites: Bool) {
        let items = months.flatMap(\.items)
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        self.items = items
        self.index = index
        self.favorites = favorites
    }

    mutating func move(_ delta: Int, keepingCurrent: Bool) -> Bool {
        guard delta == -1 || delta == 1, items.indices.contains(index + delta) else { return false }
        if favorites && !keepingCurrent {
            items.remove(at: index)
            if delta < 0 { index -= 1 }
        } else { index += delta }
        return true
    }
}

private struct PhotoTimeline: View {
    @Environment(\.albumFavoritesEnabled) private var favoritesEnabled
    let rolls: [Roll]
    let mode: AlbumMode
    let query: AlbumQuery
    let order: AlbumQuery.Order
    let revision: UInt64
    let open: (AlbumSequence, CGPoint) -> Void
    let review: (ExportBatch) -> Void
    private struct Key: Equatable {
        let revision: UInt64
        let mode: AlbumMode
        let query: AlbumQuery
        let order: AlbumQuery.Order
    }
    @State private var months = [AlbumMonth]()
    @State private var canExport = false
    @State private var loaded: Key?
    private var key: Key { Key(revision: revision, mode: mode, query: query, order: order) }

    var body: some View {
        let lookup = Dictionary(rolls.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(spacing: 0) {
            if mode == .favorites && !months.isEmpty {
                Button {
                    if let batch = ExportBatch(favorites: rolls, included: Set(months.flatMap { $0.items.map(\.id) })) { review(batch) }
                } label: {
                    Label(L("导出未保存的精选"), systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }
                .foregroundStyle(MarkII.lightGold)
                .disabled(!canExport || loaded != key)
                .opacity(canExport ? 1 : 0.5)
                .accessibilityIdentifier("album.exportFavorites")
            }
            if loaded == nil {
                Spacer()
                ProgressView()
                Spacer()
            } else if months.isEmpty {
                Spacer()
                Label(L("轻点爱心，将照片加入精选"), systemImage: "heart")
                    .foregroundStyle(MarkII.silver).font(.callout).padding()
                Spacer()
            } else {
                // Only explicit month jumps should reposition this grid.
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 98, maximum: 156), spacing: 3)], spacing: 3) {
                            ForEach(months) { month in
                                Section {
                                    ForEach(month.items) { item in
                                        if let roll = lookup[item.rollID], roll.frames.indices.contains(item.slot),
                                           roll.frames[item.slot].id == item.id {
                                            tile(roll, item.slot).id(item.id)
                                        }
                                    }
                                } header: {
                                    monthHeading(month, reader: reader).id(month.id)
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                }
                .accessibilityIdentifier("album.timeline")
            }
        }
        .task(id: key) {
            let request = key
            let snapshot = rolls
            let included = query.byFrame ? Set(rolls.flatMap { query.hits($0) ?? [] }) : nil
            let work = Task.detached(priority: .userInitiated) {
                PerformanceTrace.measure("AlbumTimeline") {
                    AlbumMonth.build(snapshot, favorites: request.mode == .favorites,
                                     ascending: request.order == .shotAscending || request.order == .developedAscending,
                                     developed: request.order == .developed || request.order == .developedAscending, included: included)
                }
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            months = result
            canExport = request.mode == .favorites && result.contains { month in
                month.items.contains { item in
                    guard let roll = lookup[item.rollID], roll.frames.indices.contains(item.slot) else { return false }
                    return roll.frames[item.slot].pendingFavorite
                }
            }
            loaded = request
        }
    }

    private func monthHeading(_ month: AlbumMonth, reader: ScrollViewProxy) -> some View {
        let label = String(format: "%04d.%02d", month.id / 100, month.id % 100)
        return HStack {
            if months.count > 1 {
                Menu {
                    ForEach(months) { destination in
                        Button(String(format: "%04d.%02d", destination.id / 100, destination.id % 100)) {
                            reader.scrollTo(destination.id, anchor: .top)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(label)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.frame(minHeight: 44)
                }
                .accessibilityIdentifier("album.jumpMonth")
            } else { Text(label) }
            Spacer()
            Text(L("\(month.items.count) 格")).foregroundStyle(MarkII.silver).font(.footnote)
        }
        .font(.subheadline.monospacedDigit().weight(.medium))
        .padding(.horizontal, 8).frame(minHeight: 44)
    }

    private func tile(_ roll: Roll, _ slot: Int) -> some View {
        let frame = roll.frames[slot]
        return Color.black.aspectRatio(0.75, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    Button {
                        if let path = AlbumSequence(months: months, id: frame.id, favorites: mode == .favorites) {
                            let rect = geometry.frame(in: .named("album.surface"))
                            open(path, CGPoint(x: rect.midX, y: rect.midY))
                        }
                    } label: {
                        Color.black.overlay { FrameStill(roll: roll, frame: frame, kind: .preview) }
                            .overlay(alignment: .bottomLeading) {
                                if favoritesEnabled && frame.favorite == true {
                                    Image(systemName: "heart.fill").font(.caption).padding(7).shadow(radius: 2)
                                }
                            }.clipped().contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(roll.albumTitle + " · " + L("第 \(frame.index) 格"))
                    .accessibilityIdentifier("album.photo.\(frame.index)")
                }
            }
    }
}

struct AboutRow: View {
    let title: String
    let icon: String
    var external = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(MarkII.lightGold)
                .accessibilityHidden(true)
            Text(title).foregroundStyle(MarkII.paper).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: external ? "arrow.up.right" : "chevron.right")
                .font(.caption).foregroundStyle(MarkII.silver).accessibilityHidden(true)
        }
        .font(.body).padding(.vertical, 8).frame(minHeight: MarkSpacing.row)
        .contentShape(Rectangle())
    }
}
