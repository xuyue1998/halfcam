import AVKit
import SwiftUI

extension PrintSelection {
    var key: [UUID] { frames.map(\.id) }
    var marks: FilmEdgeMarks { FilmEdgeMarks(roll: roll, frames: frames) }

    @MainActor func sources(_ model: AppModel) -> [URL] {
        frames.compactMap { model.exportJPEGURL(roll: roll, frame: $0) }
    }
}

struct PaperSample: View {
    @Environment(AppModel.self) private var model
    let selection: PrintSelection
    let paper: PrintPaper
    var face: PrintArtwork.Face = .front
    var note: PrintNote = .text("")
    var limit: CGFloat = 1024
    @State private var image: UIImage?
    @State private var failed = false

    private struct Request: Hashable {
        let frames: [UUID]
        let paper: PrintPaper
        let face: PrintArtwork.Face
        let note: PrintNote
    }

    var body: some View {
        if paper.hasBack {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .shadow(color: .black.opacity(0.46), radius: 1, y: 1)
                        .shadow(color: .black.opacity(0.32), radius: 8, x: 2, y: 6)
                } else if failed {
                    Image(systemName: "photo.badge.exclamationmark")
                } else { ProgressView().tint(MarkII.lightGold) }
            }
            .task(id: Request(frames: selection.key, paper: paper, face: face, note: note)) {
                failed = false
                let art = PrintArtwork(paper: paper, marks: selection.marks, note: note)
                let output = await PhotoExport.paperPreview(urls: selection.sources(model), artwork: art, face: face, limit: limit)
                guard !Task.isCancelled else { return }
                image = output
                failed = output == nil
            }
        } else {
            FilmStrip(roll: selection.roll, frames: selection.frames, bordered: paper == .film,
                      kind: limit < 300 ? .preview : .display)
        }
    }
}

/// Keep the same 3:4 crop on every stock. Exaggerate the margins slightly
/// at thumbnail size so the paper grain and cut edges remain legible.
private struct PaperSwatch: View {
    let selection: PrintSelection
    let paper: PrintPaper

    private var margins: (top: CGFloat, bottom: CGFloat) {
        switch paper {
        case .white: (1.5, 2.5)
        case .ivory: (4, 7)
        case .silk: (4, 6)
        case .instant: (3, 12)
        case .deckle: (4.5, 6.5)
        case .mount: (5, 7)
        case .film, .clean: (0, 0)
        }
    }

    private var window: CGRect {
        let height = 52 - margins.top - margins.bottom
        let width = height * 0.75
        return CGRect(x: 22 - width / 2, y: margins.top, width: width, height: height)
    }

    private var shape: Path {
        let bounds = CGRect(x: window.minX - margins.top, y: 0, width: window.width + 2 * margins.top, height: 52)
        guard paper == .deckle else { return Path(roundedRect: bounds, cornerRadius: 1) }
        return Path(scallopedEdge(bounds, across: 7))
    }

    var body: some View {
        ZStack {
            if paper.hasBack {
                material
                if let frame = selection.frames.first {
                    FrameStill(roll: selection.roll, frame: frame, kind: .preview)
                        .frame(width: window.width, height: window.height)
                        .overlay {
                            if paper == .white {
                                LinearGradient(stops: [
                                    .init(color: .clear, location: 0.26),
                                    .init(color: .white.opacity(0.21), location: 0.48),
                                    .init(color: .clear, location: 0.49)
                                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: paper == .instant ? 1 : 0))
                        .position(x: window.midX, y: window.midY)
                }
            } else if let frame = selection.frames.first {
                let strip = paper == .film
                ZStack {
                    if strip { FilmBorder(marks: FilmEdgeMarks(roll: selection.roll, frames: [frame]), compact: true) }
                    FrameStill(roll: selection.roll, frame: frame, kind: .preview)
                        .frame(width: strip ? 31.2 : 39, height: strip ? 41.6 : 52)
                }
                .frame(width: strip ? 33 : 39, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 0.7))
            }
        }
        .frame(width: 44, height: 52)
        .compositingGroup()
        .shadow(color: .black.opacity(0.48), radius: 0.7, y: 1)
        .shadow(color: .black.opacity(0.32), radius: 2.5, x: 1.5, y: 3)
    }

    private var material: some View {
        Canvas { c, _ in
            let outline = shape
            c.clip(to: outline)
            let origin = CGPoint.zero, end = CGPoint(x: 44, y: 52)
            func wash(_ colors: [Int]) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: colors.map { Color(hex: $0) }), startPoint: origin, endPoint: end)
            }
            switch paper {
            case .clean, .film: return
            case .white:
                c.fill(outline, with: .color(Color(hex: 0xfffefa)))
            case .ivory, .deckle:
                c.fill(outline, with: paper == .ivory ? wash([0xfff5de, 0xe8d1aa]) : wash([0xfff5db, 0xf3d4a6]))
                if let tile = PaperRelief.fibre {
                    var fibre = c
                    fibre.blendMode = .multiply
                    fibre.opacity = 0.15
                    fibre.draw(Image(decorative: tile, scale: 1), in: CGRect(x: 0, y: 0, width: 112, height: 112))
                }
                if paper == .deckle {
                    c.stroke(outline, with: .color(Color(hex: 0xb69168)), lineWidth: 0.8)
                }
            case .silk:
                c.fill(outline, with: wash([0xd4dfe0, 0xf0f5f5, 0xa0b4be, 0xd9e3e7, 0xf5f8f8]))
                if let tile = PaperRelief.silk {
                    var weave = c
                    weave.opacity = 0.36
                    weave.blendMode = .softLight
                    weave.draw(Image(decorative: tile, scale: 1), in: CGRect(x: 0, y: 0, width: 112, height: 112))
                }
            case .instant:
                c.fill(outline, with: wash([0xfffef6, 0xece8df]))
                c.stroke(Path(roundedRect: window, cornerRadius: 1), with: .color(.black.opacity(0.35)), lineWidth: 0.8)
            case .mount:
                c.fill(outline, with: wash([0x474642, 0x111110]))
                c.stroke(outline, with: .color(.white.opacity(0.38)), lineWidth: 0.9)
                if let tile = PaperRelief.linen {
                    var cloth = c
                    cloth.opacity = 0.25
                    cloth.blendMode = .screen
                    cloth.draw(Image(decorative: tile, scale: 1), in: CGRect(x: 0, y: 0, width: 73, height: 73))
                }
                c.stroke(Path(window), with: wash([0x736a58, 0xd0b994, 0xfff7dd]), lineWidth: 1.8)
            }
            if paper == .ivory || paper == .instant {
                let point = CGPoint(x: 22, y: window.maxY + margins.bottom / 2)
                let signature = Text(verbatim: "HALF CAM")
                    .font(.system(size: 3.4, weight: .semibold, design: .monospaced)).tracking(0.55)
                c.draw(signature.foregroundColor(.white.opacity(0.85)), at: CGPoint(x: point.x, y: point.y + 0.5))
                c.draw(signature.foregroundColor(Color(hex: paper == .ivory ? 0x876440 : 0x645c4f)), at: point)
            }
            c.stroke(outline, with: .linearGradient(Gradient(colors: [.white.opacity(0.85), .clear, .black.opacity(0.35)]),
                                                    startPoint: origin, endPoint: end), lineWidth: 1.4)
        }
    }
}

struct PaperChooser: View {
    let selection: PrintSelection
    @Binding var paper: PrintPaper
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(PrintPaper.allCases, id: \.self) { choice in
                        let on = choice == paper
                        Button {
                            Haptics.shared.tick()
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { paper = choice }
                        } label: {
                            VStack(spacing: 8) {
                                PaperSwatch(selection: selection, paper: choice)
                                    .scaleEffect(on ? 1.045 : 1)
                                    .offset(y: on ? -5 : 0)
                                    .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: on)
                                Text(choice.title).font(.caption.weight(on ? .semibold : .regular))
                                    .lineLimit(1).minimumScaleFactor(0.72)
                                Capsule().fill(on ? MarkII.gold : .clear).frame(width: 18, height: 2)
                            }
                            .frame(minWidth: 62).padding(.top, 8)
                            .foregroundStyle(on ? MarkII.lightGold : MarkII.silver)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("export.paper." + choice.rawValue)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .id(choice)
                    }
                }
            }
            .onAppear { proxy.scrollTo(paper, anchor: .center) }
            .onChange(of: paper) { _, id in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

struct PrintClipPlayer: View {
    @State private var player: AVPlayer
    init(clip: PrintMovie.Clip) {
        _player = State(initialValue: AVPlayer(url: clip.url))
    }
    var body: some View {
        VideoPlayer(player: player)
            .onAppear { player.play() }
            .onDisappear { player.pause() }
    }
}

/// Only one side is visible at a time, including during the edge-on part of a flip.
struct PaperTurn: AnimatableModifier {
    var degrees: Double
    var silk: Bool = false
    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }

    func body(content: Content) -> some View {
        let tilt = sin(degrees * .pi / 180)
        content
            .overlay {
                if silk {
                    LinearGradient(colors: [.clear, .white.opacity(0.32 * abs(tilt)), .clear],
                                   startPoint: UnitPoint(x: tilt, y: 0),
                                   endPoint: UnitPoint(x: tilt + 0.65, y: 0.35))
                        .allowsHitTesting(false)
                }
            }
            .brightness(tilt < 0 ? 0.045 * abs(tilt) : -0.14 * tilt)
            .rotation3DEffect(.degrees(degrees), axis: (0, 1, 0), perspective: 0.32)
            .offset(y: -5 * abs(tilt))
            .opacity(degrees >= -90 && degrees < 90 ? 1 : 0)
    }
}
