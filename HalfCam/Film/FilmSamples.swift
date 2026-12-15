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

// Reference prints use the stock's default grain, independent of the user's roll.
struct FilmComparison: View {
    @Environment(\.dismiss) private var dismiss
    let original: FilmRecipe
    let paper: String
    let apply: (FilmRecipe, String) -> Void
    @State private var candidate: FilmRecipe
    @State private var stock: String
    @State private var detail: Detail = .portrait

    init(original: FilmRecipe, paper: String, apply: @escaping (FilmRecipe, String) -> Void) {
        self.original = original
        self.paper = paper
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
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker(L("查看局部"), selection: $detail) {
                        ForEach(Detail.allCases, id: \.self) { part in
                            Text(part.title).tag(part)
                        }
                    }
                    .pickerStyle(.segmented)
                    HStack(alignment: .top, spacing: 8) {
                        proof(original, paper, label: L("当前搭配"))
                        proof(candidate, stock, label: L("试选搭配"))
                    }
                    VStack(spacing: 0) {
                        choices
                    }
                    Divider()
                    HStack(alignment: .top, spacing: 12) {
                        notes(original, paper)
                        notes(candidate, stock)
                    }
                    Text(L("样片采用各卷默认颗粒，未加黑白滤镜。灯点为模拟强光。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding()
            }
            .background(HalfColor.cavity)
            .navigationTitle(L("同图对比"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("返回")) { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button { apply(candidate, stock) } label: {
                    HatchPlate(title: L("选用右侧搭配"), prominent: true)
                }
                .buttonStyle(.plain)
                .padding()
                .background(HalfColor.cavity)
            }
        }
        .tint(HalfColor.brassInk)
    }

    @ViewBuilder private var choices: some View {
        Menu {
            ForEach(FilmGroup.allCases) { group in
                Section(group.title) {
                    ForEach(FilmCatalog.films(in: group)) { film in
                        Button(film.name) {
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
                    Button(PaperCatalog.name(id)) { stock = id }
                }
            } label: {
                selector(candidate.papers == PaperCatalog.cine ? L("电影印片") : L("相纸"),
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
        let key = film.id + "--" + (film.papers.isEmpty ? "scan" : id)
        return VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(HalfColor.brassInk)
            Color.black
                .aspectRatio(detail.crop.width / detail.crop.height, contentMode: .fit)
                .overlay {
                    ComparisonPrint(key: key, crop: detail.crop)
                }
                .accessibilityLabel(film.name + " · " + detail.title)
            Text(film.name).font(HalfType.serif(15))
            Text(film.printName(id)).foregroundStyle(HalfColor.brassInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ComparisonPrint: View {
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
    var filmId: String
    var onOpen: (Int) -> Void

    private var urls: [URL] { FilmSamples.urls(for: filmId) }

    var body: some View {
        if urls.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("样片"))
                    .font(.system(size: 14))
                    .foregroundStyle(Color(white: 0.78))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(urls.enumerated()), id: \.offset) { i, url in
                            Button {
                                onOpen(i)
                                Haptics.shared.chrome()
                            } label: {
                                FilmSampleStill(url: url)
                                    .frame(width: 72, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

struct FilmSampleStill: View {
    var url: URL
    var fill: Bool = true
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Color(white: 0.12)
            }
        }
        .task(id: url) {
            image = nil
            let source = url
            let key = "sample:" + source.absoluteString
            let decoded: UIImage?
            if fill {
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
                Color.black.opacity(0.88)
                    .ignoresSafeArea()
                TabView(selection: lightboxIndex) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { n, url in
                        VStack(spacing: 16) {
                            FilmSampleStill(url: url, fill: false)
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
            .ignoresSafeArea()
            .statusBarHidden()
        }
    }

    private var lightboxIndex: Binding<Int> {
        Binding(
            get: { index ?? 0 },
            set: { index = $0 }
        )
    }

    private func close() {
        Haptics.shared.latch()
        index = nil
    }
}
