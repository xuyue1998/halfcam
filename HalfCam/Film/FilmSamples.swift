import SwiftUI
import UIKit

enum FilmSamples {
    private struct Manifest: Decodable {
        struct Roll: Decodable {
            let contributors: [String: String]?
        }
        let rolls: [String: Roll]
    }

    private static let manifest: Manifest? = {
        guard let url = Bundle.main.resourceURL?
            .appendingPathComponent("samples/manifest.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }()

    static func contributor(for url: URL) -> String? {
        let filmId = url.deletingLastPathComponent().lastPathComponent
        guard let value = manifest?.rolls[filmId]?.contributors?[url.lastPathComponent]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    static func urls(for filmId: String) -> [URL] {
        let resolved = FilmCatalog.recipe(id: filmId).id
        guard resolved != "hc3_kumi400" else { return [] }
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("samples", isDirectory: true) else {
            return []
        }
        let folder = root.appendingPathComponent(resolved, isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return files
            .filter { ["jpg", "jpeg", "png", "heic"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

extension FilmRecipe {
    func proofKey(_ paper: String) -> String { id + "--" + (papers.isEmpty ? "scan" : paper) }
}

// Reference prints use the stock's default grain, independent of the user's roll.
struct FilmComparison: View {
    let original: FilmRecipe
    let paper: String
    let close: () -> Void
    let apply: (FilmRecipe, String) -> Void
    @State private var candidate: FilmRecipe
    @State private var stock: String
    @State private var detail: Detail = .portrait

    init(original: FilmRecipe, paper: String, close: @escaping () -> Void, apply: @escaping (FilmRecipe, String) -> Void) {
        self.original = original
        self.paper = paper
        self.close = close
        self.apply = apply
        let alternate = original.papers.first { $0 != paper }
        let other = alternate == nil ? FilmCatalog.films(in: original.group).first { $0.id != original.id } : nil
        _candidate = State(initialValue: other ?? original)
        _stock = State(initialValue: alternate ?? other?.defaultPaperId ?? paper)
    }

    private enum Detail: CaseIterable {
        case portrait, city, room, light, whole
        var title: String {
            switch self {
            case .portrait: L("肤色")
            case .city: L("城市")
            case .room: L("窗边")
            case .light: L("灯光")
            case .whole: L("全图")
            }
        }

        // Coordinates in the common 1200 × 800 test chart.
        var crop: CGRect {
            switch self {
            case .portrait: CGRect(x: 0, y: 120, width: 480, height: 600)
            case .city: CGRect(x: 650, y: 0, width: 360, height: 360)
            case .room: CGRect(x: 770, y: 360, width: 360, height: 360)
            case .light: CGRect(x: 1080, y: 720, width: 120, height: 80)
            case .whole: CGRect(x: 0, y: 0, width: 1200, height: 800)
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            VStack(spacing: 0) {
                MarkHeader(L("同图对比"), close: close)
                if layout.split {
                    let flow = layout.wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                    flow {
                        ScrollView(showsIndicators: false) { proofs(layout) }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .frame(width: layout.compactSpread ? layout.midX : nil,
                                   height: layout.desk ? layout.upperPane : nil)
                        if layout.desk { Color.clear.frame(height: 28) }
                        VStack(spacing: 0) {
                            ScrollView(showsIndicators: false) { settings(layout) }
                                .scrollBounceBehavior(.basedOnSize)
                            applyButton
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black.opacity(0.15))
                    }
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            proofs(layout)
                            settings(layout)
                        }
                    }.scrollBounceBehavior(.basedOnSize)
                    applyButton
                }
            }
        }
        .background { MarkSurface().ignoresSafeArea() }.tint(MarkII.lightGold)
    }

    private func proofs(_ layout: MarkLayout) -> some View {
        VStack(spacing: layout.short || layout.desk ? 8 : 14) {
            MarkSegment(labels: Detail.allCases.map(\.title), selected: Detail.allCases.firstIndex(of: detail) ?? 0) {
                detail = Detail.allCases[$0]
            }
            HStack(alignment: .top, spacing: 9) {
                proof(original, paper, label: L("当前搭配"))
                proof(candidate, stock, label: L("试选搭配"))
            }
            .frame(maxWidth: layout.split ? (layout.desk ? 360 : 540) : (layout.short ? 286 : 390))
        }
        .padding(.top, layout.short || layout.desk ? 8 : 16)
        .padding(.horizontal, layout.margin)
    }

    private func settings(_ layout: MarkLayout) -> some View {
        VStack(spacing: 0) {
            choices
            Divider().overlay(MarkII.line)
            HStack(alignment: .top, spacing: 12) {
                notes(original, paper)
                notes(candidate, stock)
            }
            .padding(.vertical, 12)
            Text(L("样片采用各卷默认颗粒，未加黑白滤镜。灯点为模拟强光。"))
                .font(.system(size: 12)).foregroundStyle(MarkII.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 8)
        }.padding(.horizontal, layout.margin).padding(.top, layout.split ? 18 : 8)
    }

    private var applyButton: some View {
        Button { Haptics.shared.latch(); apply(candidate, stock) } label: { MarkAction(L("选用右侧搭配")) }
            .buttonStyle(.plain).padding(.horizontal, 20).padding(.vertical, 10)
            .accessibilityIdentifier("compare.apply")
    }

    @ViewBuilder private var choices: some View {
        Menu {
            ForEach(FilmGroup.allCases) { group in
                Section(group.title) {
                    ForEach(FilmCatalog.films(in: group)) { film in
                        Button(film.name) {
                            guard film.id != candidate.id else { return }
                            Haptics.shared.tick()
                            if !film.papers.contains(stock) { stock = film.defaultPaperId }
                            candidate = film
                        }
                    }
                }
            }
        } label: {
            selector(L("试选胶片"), candidate.name)
        }
        if candidate.papers.count > 1 {
            Menu {
                ForEach(candidate.papers, id: \.self) { id in
                    Button(PaperCatalog.name(id)) {
                        guard id != stock else { return }
                        stock = id
                        Haptics.shared.tick()
                    }
                }
            } label: {
                selector(candidate.papers == PaperCatalog.cine ? L("电影印片") : L("显影相纸"),
                         PaperCatalog.name(stock))
            }
        }
    }

    private func notes(_ film: FilmRecipe, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("颗粒") + " · " + film.grain.title).foregroundStyle(.secondary)
            Text(LKey(film.subtitle))
            Text(film.printNote(id)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func selector(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(HalfColor.ink)
            Spacer()
            Text(value)
            Image(systemName: "chevron.up.chevron.down")
        }
        .font(.subheadline)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func proof(_ film: FilmRecipe, _ id: String, label: String) -> some View {
        let key = film.proofKey(id)
        return VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(HalfColor.brassInk)
            Color.black
                .aspectRatio(detail.crop.width / detail.crop.height, contentMode: .fit)
                .overlay {
                    ComparisonPrint(key: key, crop: detail.crop)
                }
                .accessibilityLabel(film.name + " · " + detail.title)
            Text(film.name).font(HalfType.serif(15)).lineLimit(1).minimumScaleFactor(0.68)
            Text(film.printName(id)).foregroundStyle(HalfColor.brassInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ComparisonPrint: View {
    let key: String
    let crop: CGRect
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let cg = image?.cgImage,
               let part = cg.cropping(to: crop.applying(.init(scaleX: CGFloat(cg.width) / 1200,
                                                               y: CGFloat(cg.height) / 800))) {
                Image(decorative: part, scale: 1).resizable()
            } else {
                Image(systemName: "photo")
            }
        }
        .task(id: key) {
            image = nil
            guard let url = Bundle.main.url(forResource: key, withExtension: "webp", subdirectory: "prints") else { return }
            let loaded = await ImageStore.shared.loadDisplay(key: "proof:" + key, url: url, maxSide: 960)
            if !Task.isCancelled { image = loaded }
        }
    }
}

struct FilmSampleStrip: View {
    let urls: [URL]
    let height: CGFloat
    var onOpen: (Int) -> Void

    var body: some View {
        let unit = height / FilmGeometry.stripHeight
        let photo = FilmGeometry.pictureHeight * unit
        let width = 180 * unit
        let pitch = FilmGeometry.pitch * unit
        let edge = (height - photo) / 2
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(urls.enumerated()), id: \.offset) { i, url in
                    Button {
                        onOpen(i)
                        Haptics.shared.chrome()
                    } label: {
                        VStack(spacing: 0) {
                            holes(height: edge, width: pitch)
                            FilmSampleStill(url: url)
                                .frame(width: width, height: photo).clipped()
                            holes(height: edge, width: pitch)
                        }
                        .frame(width: pitch)
                        .background(Color(hex: 0x130e09))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("放大样片 \(i+1)"))
                    .accessibilityIdentifier("load.sample.\(i)")
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(maxWidth: ceil(CGFloat(urls.count) * pitch))
        .frame(maxWidth: .infinity)
        .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
        .frame(height: height)
        .id(urls)
    }

    private func holes(height: CGFloat, width: CGFloat) -> some View {
        let scale = width / FilmGeometry.pitch
        return Canvas { context, _ in
            context.scaleBy(x: scale, y: scale)
            for center in FilmGeometry.holeCenters(frames: 1) {
                let path = FilmGeometry.perforationPath(center: center, row: FilmGeometry.rebate / 2)
                context.fill(Path(path), with: .color(Color(uiColor: FilmEdgeMarks.perforation)))
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .accessibilityHidden(true)
    }
}

struct FilmSampleStill: View {
    var url: URL
    var fullSize: Bool = false
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color(white: 0.12)
            }
        }
        .task(id: url) {
            image = nil
            let source = url
            let key = "sample:" + source.absoluteString
            let decoded: UIImage?
            if !fullSize {
                decoded = await ImageStore.shared.loadPreview(key: key, url: source, writeDiskCache: false)
            } else {
                decoded = await ImageStore.shared.loadDisplay(key: key + ":1600", url: source, maxSide: 1600)
            }
            guard !Task.isCancelled else { return }
            image = decoded
        }
    }
}

struct FilmSampleLightbox: View {
    var urls: [URL]
    @Binding var index: Int?

    var body: some View {
        if let i = index, urls.indices.contains(i) {
            ZStack {
                Color.black
                    .ignoresSafeArea()
                TabView(selection: lightboxIndex) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { n, url in
                        VStack(spacing: 16) {
                            FilmSampleStill(url: url, fullSize: true)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            if let contributor = FilmSamples.contributor(for: url) {
                                Text(L("投稿人：\(contributor)"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color(white: 0.78))
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.bottom, 40)
                            }
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .tag(n)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: urls.count > 1 ? .automatic : .never))
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { close() })
            .overlay(alignment: .topLeading) {
                CloseLatch { index = nil }.padding(.horizontal, 16)
            }
            .statusBarHidden()
        }
    }

    private var lightboxIndex: Binding<Int> {
        Binding(
            get: { index ?? 0 },
            set: { next in
                guard let current = index, current != next, urls.indices.contains(next) else { return }
                index = next
                Haptics.shared.pair()
            }
        )
    }

    private func close() {
        Haptics.shared.latch()
        index = nil
    }
}
