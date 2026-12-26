import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct ContactTapeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let sheet: ContactSheet
    let page: ContactPage
    let preview: UIImage
    let apply: (ContactNotes) -> Void
    @State private var draft: ContactNotes
    @State private var drawing: LabelDrawing
    private enum Tool: Int, CaseIterable { case pen, keyboard, placement }
    @State private var handwritten: Bool
    @State private var placing = false
    @FocusState private var typing: Bool

    init(sheet: ContactSheet, page: ContactPage, preview: UIImage, original: ContactNotes, apply: @escaping (ContactNotes) -> Void) {
        self.sheet = sheet
        self.page = page
        self.preview = preview
        self.apply = apply
        _draft = State(initialValue: original)
        _drawing = State(initialValue: LabelDrawing(original.ink))
        _handwritten = State(initialValue: !original.ink.isEmpty || original.name.isEmpty)
    }

    private var tool: Binding<Tool> {
        Binding {
            placing ? .placement : (handwritten ? .pen : .keyboard)
        } set: { choice in
            typing = false
            placing = choice == .placement
            if !placing { handwritten = choice == .pen }
        }
    }

    private var composed: ContactNotes {
        var value = draft
        value.ink = handwritten ? drawing.visible : []
        value.name = Roll.normalizedName(draft.name) ?? ""
        return value
    }

    var body: some View {
        VStack(spacing: 0) {
            MarkHeader(title: L("手写胶条"), closeTitle: L("取消"), close: { dismiss() }) {
                Button(L("贴上")) {
                    drawing.finish()
                    var value = composed
                    value.tape = true
                    apply(value)
                    Haptics.shared.latch()
                    dismiss()
                }.font(.headline).foregroundStyle(MarkII.lightGold)
                    .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("contact.applyTape")
            }
            placement
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            VStack(spacing: 10) {
                if !typing {
                    Text(placing ? L("轻点放置胶条，单指拖动，双指旋转。") : L("只改印样上的胶条，原卷标不变。"))
                        .font(.footnote).foregroundStyle(MarkII.silver)
                    HStack {
                        Image(systemName: "rotate.right").accessibilityHidden(true)
                        Slider(value: $draft.angle, in: ContactNotes.angles, step: 1)
                            .accessibilityLabel(L("胶条角度"))
                            .accessibilityIdentifier("contact.tapeAngle")
                        Text(verbatim: "\(Int(draft.angle.rounded()))°")
                            .monospacedDigit().frame(minWidth: 48, alignment: .trailing)
                    }
                }
                MarkSegment(labels: [L("手写"), L("键盘输入"), L("摆放")], selected: tool.wrappedValue.rawValue) {
                    tool.wrappedValue = Tool.allCases[$0]
                }
                if !placing && handwritten {
                    writingPad
                        .accessibilityLabel(L("手写胶条"))
                        .accessibilityHint(L("在虚线框内书写"))
                    HStack(spacing: 35) {
                        Button { drawing.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44) }
                            .disabled(!drawing.canUndo).accessibilityLabel(L("撤一笔"))
                        Button { drawing.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44) }
                            .disabled(!drawing.canRedo).accessibilityLabel(L("重做"))
                        Button(L("清空")) { drawing.clear() }.frame(minHeight: 44)
                    }
                    if drawing.full { Text(L("笔迹已满，请撤销后再写")).font(.footnote) }
                } else if !placing {
                    TextField(L("这一卷的故事"), text: $draft.name)
                        .textFieldStyle(.roundedBorder).focused($typing)
                        .onChange(of: draft.name) { _, next in
                            if next.count > 36 || next.utf8.count > 1024 {
                                var value = String(next.prefix(36))
                                while value.utf8.count > 1024 { value.removeLast() }
                                draft.name = value
                            }
                        }.accessibilityIdentifier("contact.note")
                }
                if !typing {
                    HStack {
                        Button(L("还原位置")) {
                            draft.angle = -2
                            draft.shift = 0
                            draft.lift = 0
                            draft.tapeY = nil
                        }
                        Spacer()
                        Button(L("撕下胶条")) {
                            var value = composed
                            value.tape = false
                            apply(value)
                            dismiss()
                        }
                    }.frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 20).frame(maxWidth: 540).fixedSize(horizontal: false, vertical: true)
        }
        .preferredColorScheme(.dark).tint(MarkII.lightGold)
        .background(Color(white: 0.11).ignoresSafeArea())
    }

    private var placement: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / ContactPage.width, geo.size.height / page.height)
            Image(uiImage: preview).resizable()
                .overlay {
                    Canvas { context, _ in
                        context.scaleBy(x: scale, y: scale)
                        context.withCGContext { c in
                            UIGraphicsPushContext(c)
                            defer { UIGraphicsPopContext() }
                            var value = composed
                            value.tape = true
                            sheet.annotations(value, page: page, in: c)
                        }
                    }
                }
                .frame(width: ContactPage.width * scale, height: page.height * scale)
                .shadow(radius: 8, y: 4)
                .overlay {
                    TapeGestures { point, relative in
                        guard !typing else { typing = false; return }
                        let box = draft.tapeRect(page)
                        draft.placeTape(at: CGPoint(x: point.x / scale + (relative ? box.midX : 0),
                                                    y: point.y / scale + (relative ? box.midY : 0)), on: page)
                    } rotate: { degrees in
                        let range = ContactNotes.angles
                        draft.angle = min(range.upperBound, max(range.lowerBound, draft.angle + degrees))
                    }
                }
                .position(x: geo.size.width/2, y: geo.size.height/2)
        }
    }

    private var writingPad: some View {
        GeometryReader { geo in
            RollTape(name: nil, ink: drawing.visible, seed: sheet.rollID.paperSeed ^ 173, writing: true)
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 0)
                    .onChanged { drawing.appendOnTape($0.location, in: geo.size) }
                    .onEnded { _ in drawing.finish() })
        }.aspectRatio(4.9, contentMode: .fit)
    }
}

// Keep recognition on the stationary sheet so neither finger has to land on the tape.
private struct TapeGestures: UIViewRepresentable {
    let move: (CGPoint, Bool) -> Void
    let rotate: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "contact.tapePlacement"
        view.accessibilityLabel = L("摆放")
        view.accessibilityTraits = .allowsDirectInteraction
        let target = context.coordinator
        let pan = UIPanGestureRecognizer(target: target, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1
        let turn = UIRotationGestureRecognizer(target: target, action: #selector(Coordinator.turn))
        pan.delegate = target
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(turn)
        view.addGestureRecognizer(UITapGestureRecognizer(target: target, action: #selector(Coordinator.tap)))
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.input = self }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var input: TapeGestures
        init(_ input: TapeGestures) { self.input = input }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other is UIRotationGestureRecognizer
        }

        @objc func tap(_ event: UITapGestureRecognizer) {
            input.move(event.location(in: event.view), false)
        }

        @objc func pan(_ event: UIPanGestureRecognizer) {
            guard event.state == .began || event.state == .changed else { return }
            input.move(event.translation(in: event.view), true)
            event.setTranslation(.zero, in: event.view)
        }

        @objc func turn(_ event: UIRotationGestureRecognizer) {
            guard event.state == .began || event.state == .changed else { return }
            input.rotate(event.rotation * 180 / .pi)
            event.rotation = 0
        }
    }
}

struct ContactItems: Identifiable {
    let id = UUID()
    let urls: [URL]
    static func create(_ payloads: [Data]) throws -> Self {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let urls = try payloads.enumerated().map { i, data in
                let source = CGImageSourceCreateWithData(data as CFData, nil)
                let png = source.flatMap { CGImageSourceGetType($0) } as String? == UTType.png.identifier
                let url = directory.appendingPathComponent("HALF-CAM-\(i+1)").appendingPathExtension(png ? "png" : "jpg")
                try data.write(to: url, options: .atomic)
                return url
            }
            return Self(urls: urls)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
    func remove() {
        if let first = urls.first { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
    }
}

struct ContactActivity: UIViewControllerRepresentable {
    let items: ContactItems
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UsageAnalytics.shared.record(.share_open)
        let controller = UIActivityViewController(activityItems: items.urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _,_,_,_ in items.remove() }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct ContactShare: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(AppModel.self) private var model
    let sheet: ContactSheet
    @State private var page: Int
    @State private var options: ContactOutput
    @State private var previews: [Int: UIImage] = [:]
    @State private var items: ContactItems?
    @State private var busy = false
    @State private var outcome: PhotoExport.Outcome?
    @State private var renderedRequest: Request?
    @State private var reload = 0

    init(sheet: ContactSheet, notes: ContactNotes, start: Int, focus: Int?) {
        self.sheet = sheet
        _page = State(initialValue: start)
        let hero = focus.flatMap { notes.marked.contains($0) ? $0 : nil } ?? notes.marked.min() ?? sheet.pages[start].slots.lowerBound
        _options = State(initialValue: ContactOutput(notes: notes, style: .desk, ratio: .post, sleeve: true, hero: hero))
    }

    private struct Request: Equatable {
        let options: ContactOutput
        let reload: Int
    }

    var body: some View {
        let request = Request(options: options, reload: reload)
        let ready = renderedRequest == request && previews.count == sheet.pages.count
        VStack(spacing: 8) {
            SheetHeader(title: L("分享印样"), closeTitle: L("返回"), close: { dismiss() }) {
                if sheet.pages.count > 1 {
                    Button("\(page+1) / \(sheet.pages.count)  ↔") {
                        Haptics.shared.pair()
                        page = (page+1) % sheet.pages.count
                    }.frame(minHeight: 44).accessibilityLabel(L("切换印样"))
                }
            }
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 14) {
                        HStack(spacing: 10) {
                            ForEach(sheet.pages.indices, id: \.self) { index in
                                let active = index == page
                                Button {
                                    if !active { page = index; Haptics.shared.pair() }
                                } label: {
                                    ZStack {
                                        if let image = previews[index] {
                                            Image(uiImage: image).resizable().scaledToFit()
                                                .shadow(color: .black.opacity(0.45), radius: 9, y: 5)
                                        } else if outcome == nil { ProgressView() }
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .frame(width: active ? nil : min(88, geo.size.width * 0.20))
                                .accessibilityLabel("\(index + 1) / \(sheet.pages.count)")
                                .accessibilityAddTraits(active ? .isSelected : [])
                                .accessibilityHidden(sheet.pages.count == 1)
                            }
                        }.frame(maxWidth: .infinity).frame(height: max(212, geo.size.height - 258))
                        controls
                        if let outcome {
                            Text(PhotoExport.toast(outcome)).font(.footnote)
                            if case .noPermission = outcome {
                                Button(L("前往设置")) {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                                }
                            }
                            if !ready { Button(L("重试")) { reload += 1 } }
                        }
                    }.padding(.horizontal, 18).padding(.bottom, 10)
                }
            }
            HStack {
                Button { run(share: false) } label: { MarkAction(L("导出 \(sheet.pages.count) 张"), primary: false) }
                Button { run(share: true) } label: { MarkAction(busy ? L("正在导出") : L("分享")) }
                    .accessibilityIdentifier("contact.systemShare")
            }.buttonStyle(.plain).disabled(!ready || model.exportBusy)
                .opacity(ready ? 1 : 0.5).padding(.horizontal, 16).padding(.bottom, 12)
        }.frame(maxWidth: 680).preferredColorScheme(.dark).tint(MarkII.lightGold)
            .background { MarkSurface(material: .album).ignoresSafeArea() }
            .toggleStyle(MarkSwitch())
            .disabled(busy).interactiveDismissDisabled(busy)
            .sheet(item: $items) { ContactActivity(items: $0) }
            .task(id: request) {
                outcome = nil
                renderedRequest = nil
                previews.removeAll()
                try? await Task.sleep(for: .milliseconds(95))
                let indices = [page] + sheet.pages.indices.filter { $0 != page }
                for index in indices {
                    guard !Task.isCancelled else { return }
                    let image = await PhotoExport.contactPreview(sheet, index: index,
                                                                options: request.options, scale: 0.64)
                    guard !Task.isCancelled else { return }
                    guard let image else { outcome = .failed; return }
                    previews[index] = image
                }
                renderedRequest = request
            }
    }

    @ViewBuilder private var controls: some View {
        let styles = ContactOutput.Style.allCases
        MarkSegment(labels: [L("原版印样"), L("暗房工作台"), L("主图与印样")],
                    selected: styles.firstIndex(of: options.style) ?? 0) {
            options.style = styles[$0]
        }
        if options.style != .print {
            let ratios = ContactOutput.Ratio.allCases
            MarkSegment(labels: ratios.map(\.label), selected: ratios.firstIndex(of: options.ratio) ?? 0) {
                options.ratio = ratios[$0]
            }.accessibilityElement(children: .contain).accessibilityLabel(L("画幅"))
        }
        if options.style == .feature {
            if sheet.pages.count > 1 {
                Text(L("两页共用一张主图，将导出两张。")).font(.footnote).foregroundStyle(MarkII.silver)
            }
            HStack {
                Text(L("主图"))
                Spacer()
                Menu {
                    ForEach(sheet.cells.indices, id: \.self) { i in
                        Button((options.notes.marked.contains(i) ? "●  " : "") + L("第 \(sheet.cells[i].number) 格")) {
                            options.hero = i
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(L("第 \(sheet.cells[options.hero ?? 0].number) 格")).monospacedDigit()
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
            }
        }
        if options.style == .desk {
            if sheet.pages.contains(where: { options.ratio.height - $0.height * 0.937 > 220 }) {
                let positions: [CGFloat] = [-0.75, 0, 0.75]
                MarkSegment(labels: [L("靠上"), L("居中"), L("靠下")],
                            selected: positions.firstIndex(of: options.deskPosition) ?? 1) {
                    options.deskPosition = positions[$0]
                }.accessibilityElement(children: .contain).accessibilityLabel(L("印样位置"))
            }
            Toggle(L("露出取件袋"), isOn: $options.sleeve)
        }
        Toggle(L("保留选片笔迹"), isOn: $options.annotations)
        Toggle(L("手写胶条"), isOn: $options.notes.tape)
    }

    private func run(share: Bool) {
        guard !busy else { return }
        busy = true
        outcome = nil
        let output = options
        Task {
            defer { busy = false }
            if share {
                guard let data = await PhotoExport.contactJPEGs(sheet, options: output),
                      let files = try? await Task.detached(operation: { try ContactItems.create(data) }).value
                else { outcome = .failed; return }
                items = files
            } else {
                outcome = await model.exportContactSheet(sheet, options: output)
            }
        }
    }
}
