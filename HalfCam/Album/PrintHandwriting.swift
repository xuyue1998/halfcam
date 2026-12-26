import PencilKit
import SwiftUI

/// The canvas owns the editable strokes. The renderer only sees a transparent ink
/// layer, so paper textures, guides and UI never get baked into the handwriting.
@MainActor
private final class WritingCanvas: PKCanvasView {
    private let history = UndoManager()
    override var undoManager: UndoManager? { history }

    init(note: PrintNote) {
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .light
        isOpaque = false
        backgroundColor = .clear
        drawingPolicy = .anyInput
        isScrollEnabled = false
        history.levelsOfUndo = 80
        if case .ink(let data, _) = note, let ink = try? PKDrawing(data: data) {
            drawing = ink
        }
        history.removeAllActions()
    }

    required init?(coder: NSCoder) { nil }

    func replace(with value: PKDrawing) {
        let previous = drawing
        history.registerUndo(withTarget: self) { canvas in canvas.replace(with: previous) }
        drawing = value
    }

    func snapshot() -> PrintNote? {
        let rect = drawing.bounds
        guard !drawing.strokes.isEmpty, !rect.isNull, !rect.isEmpty else { return .text("") }
        // Include the antialiased nib. Tiny marks should not expand to fill the entire back.
        let area = CGRect(x: rect.midX - max(55, rect.width / 2), y: rect.midY - max(34, rect.height / 2),
                          width: max(110, rect.width), height: max(68, rect.height)).insetBy(dx: -4, dy: -4)
        let scale = min(6, 2200 / max(area.width, area.height))
        var png: Data?
        traitCollection.performAsCurrent {
            png = drawing.image(from: area, scale: scale).pngData()
        }
        guard let png else { return nil }
        return .ink(strokes: drawing.dataRepresentation(), png: png)
    }
}

private struct InkSurface: UIViewRepresentable {
    let canvas: WritingCanvas
    let erasing: Bool
    let wide: Bool

    func makeUIView(context: Context) -> WritingCanvas { canvas }

    func updateUIView(_ view: WritingCanvas, context: Context) {
        if erasing {
            view.tool = PKEraserTool(.vector)
        } else {
            view.tool = PKInkingTool(.pen, color: UIColor(red: 0.18, green: 0.24, blue: 0.32, alpha: 1),
                                     width: wide ? 5.5 : 2.8)
        }
    }
}

struct PrintHandwriting: View {
    @Environment(\.dismiss) private var dismiss
    let selection: PrintSelection
    let paper: PrintPaper
    let commit: (PrintNote) -> Void
    @State private var canvas: WritingCanvas
    @State private var text: String
    @State private var typing: Bool
    @State private var eraser = false
    @State private var wide = false
    @State private var preview: PrintNote?
    @State private var failed = false
    @FocusState private var focused: Bool

    init(selection: PrintSelection, paper: PrintPaper, note: PrintNote,
         commit: @escaping (PrintNote) -> Void) {
        self.selection = selection
        self.paper = paper
        self.commit = commit
        _canvas = State(initialValue: WritingCanvas(note: note))
        if case .text(let value) = note {
            _text = State(initialValue: value)
            _typing = State(initialValue: !value.isEmpty)
        } else {
            _text = State(initialValue: "")
            _typing = State(initialValue: false)
        }
    }

    private func finish() {
        guard let value = typing ? .text(text.trimmingCharacters(in: .whitespacesAndNewlines)) : canvas.snapshot()
        else { failed = true; return }
        commit(value)
        Haptics.shared.latch()
        dismiss()
    }

    private var paperColor: Color {
        Color(hex: paper == .ivory || paper == .deckle ? 0xf5edde : 0xf7f6f1)
    }

    private var page: some View {
        ZStack {
            paperColor
            if let grain = PaperRelief.fibre {
                Image(decorative: grain, scale: 2).resizable(resizingMode: .tile)
                    .blendMode(.multiply).opacity(0.055)
            }
        }.ignoresSafeArea().allowsHitTesting(false)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(L("取消")) { dismiss() }.accessibilityIdentifier("header.close")
                Spacer()
                Button {
                    focused = false
                    preview = nil
                    typing.toggle()
                } label: {
                    Image(systemName: typing ? "pencil.tip" : "keyboard")
                        .frame(width: 44, height: 44)
                }
                .accessibilityIdentifier("ink.mode")
                .accessibilityLabel(typing ? L("手写") : L("键盘输入"))
                Button(L("写好了"), action: finish)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 15).frame(height: 36)
                    .foregroundStyle(MarkII.paper).background(MarkII.ink, in: Capsule())
                    .accessibilityIdentifier("ink.done")
            }
            .font(.body).padding(.horizontal, 19).frame(minHeight: 52)
            if typing {
                PaperSample(selection: selection, paper: paper, face: .back, note: .text(text))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(20)
                HStack {
                    TextField(L("给这张照片留一句话"), text: $text)
                        .focused($focused).submitLabel(.done).onSubmit { finish() }
                        .onChange(of: text) { _, value in
                            if value.count > 18 { text = String(value.prefix(18)) }
                        }
                        .accessibilityIdentifier("export.note")
                    Text("\(text.count)/18").font(.caption.monospacedDigit())
                    Button(L("清空")) { text = "" }
                }
                .padding().background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 12).onAppear { focused = true }
            } else {
                pad
                tools
            }
            Text(L("题字只在本次导出中保留。留空只导出正面。"))
                .font(.caption).foregroundStyle(MarkII.ink.opacity(0.62)).multilineTextAlignment(.center)
                .padding(.horizontal).padding(.vertical, 9)
        }
        .background(page)
        .foregroundStyle(MarkII.ink)
        .tint(MarkII.ink)
        .preferredColorScheme(.light)
        .interactiveDismissDisabled()
        .alert(L("笔迹保存失败"), isPresented: $failed) { Button(L("好")) {} }
    }

    private var pad: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack {
                    Text(verbatim: "HALF CAM").font(HalfType.mono(11)).tracking(2)
                    Spacer()
                    Text(selection.frameTitle).font(HalfType.mono(11))
                }
                .foregroundStyle(MarkII.ink.opacity(0.55))
                .padding(.horizontal, 22).padding(.vertical, 14)
                Canvas { context, size in
                    var guides = Path()
                    for y in stride(from: CGFloat(15), to: size.height - 10, by: 22) {
                        for x in stride(from: CGFloat(22), to: size.width - 16, by: 22) {
                            guides.addEllipse(in: CGRect(x: x, y: y, width: 1.25, height: 1.25))
                        }
                    }
                    context.fill(guides, with: .color(MarkII.ink.opacity(0.13)))
                }
                .overlay(alignment: .top) {
                    MarkII.ink.opacity(0.18).frame(height: 0.5).padding(.horizontal, 22)
                }
            }
            .allowsHitTesting(false)
            InkSurface(canvas: canvas, erasing: eraser, wide: wide)
                .accessibilityLabel(L("手写")).accessibilityIdentifier("ink.canvas")
            if let preview {
                paperColor
                PaperSample(selection: selection, paper: paper, face: .back, note: preview)
                    .padding(18)
            }
        }
        .clipped()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var tools: some View {
        HStack(spacing: 0) {
            tool("pencil.tip", L("细笔"), "pen", !wide && !eraser) { eraser = false; wide = false }
            tool("pencil.tip.crop.circle.fill", L("粗笔"), "bold", wide && !eraser) { eraser = false; wide = true }
            tool("eraser", L("整笔擦除"), "eraser", eraser) { eraser = true }
            MarkII.ink.opacity(0.15).frame(width: 1, height: 17)
            tool("arrow.uturn.backward", L("撤一笔"), "undo") { canvas.undoManager?.undo() }
            tool("arrow.uturn.forward", L("重做"), "redo") { canvas.undoManager?.redo() }
            tool(preview == nil ? "eye" : "pencil", preview == nil ? L("看背面") : L("手写"), "preview", preview != nil) {
                if preview != nil { preview = nil }
                else if let sample = canvas.snapshot() { preview = sample }
                else { failed = true }
            }
            Menu {
                Button(role: .destructive) {
                    preview = nil
                    if !canvas.drawing.strokes.isEmpty { canvas.replace(with: PKDrawing()) }
                } label: { Label(L("清空"), systemImage: "trash") }
                .accessibilityIdentifier("ink.clear")
            } label: {
                Image(systemName: "ellipsis").frame(maxWidth: .infinity, minHeight: 44)
            }.accessibilityIdentifier("ink.more")
        }
        .padding(5).frame(maxWidth: 428)
        .background(.white.opacity(0.78), in: Capsule())
        .overlay(Capsule().stroke(MarkII.ink.opacity(0.085), lineWidth: 0.6))
        .shadow(color: MarkII.ink.opacity(0.09), radius: 9, y: 4)
        .padding(.horizontal, 12)
    }

    private func tool(_ icon: String, _ title: String, _ id: String, _ active: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button {
            if id != "preview" { preview = nil }
            action()
        } label: {
            Image(systemName: icon).font(.system(size: 17, weight: .regular))
                .foregroundStyle(active ? MarkII.paper : MarkII.ink)
                .frame(width: 36, height: 36)
                .background(active ? MarkII.ink : .clear, in: Circle())
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }.accessibilityLabel(title).accessibilityIdentifier("ink." + id)
    }
}
