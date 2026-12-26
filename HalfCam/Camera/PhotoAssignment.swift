import SwiftUI

/// Keep published IDs and prompt order stable for rolls carried across updates.
enum PhotoAssignment: String, CaseIterable, Identifiable {
    static let preferenceKey = "halfcam.experiments.photoAssignments"
    case red, wind, traces, walk, echoes
    var id: String { rawValue }

    var title: String {
        switch self {
        case .red: L("红色接力")
        case .wind: L("风经过这里")
        case .traces: L("没有人出镜")
        case .walk: L("带我看看你的路")
        case .echoes: L("城市押韵")
        }
    }

    var prompts: [String] {
        switch self {
        case .red: [L("跟着一抹红，找下一抹红")]
        case .wind: [L("拍风碰过的东西")]
        case .traces: [L("找一处有人来过的痕迹")]
        case .walk: [
            L("想带你去的地方"), L("想多待一会儿的理由"),
            L("脚下的一条线"), L("抬头看到的形状"),
            L("一个入口"), L("里面最吸引我的东西"),
            L("最响的声音来自哪里"), L("最安静的角落"),
            L("猜你会喜欢的东西"), L("我想带走的东西"),
            L("今天走过的路"), L("下次再来的理由")
        ]
        case .echoes: [
            L("找一个圆"), L("再找一个相似的圆"),
            L("一扇亮着的窗"), L("一块发光的招牌"),
            L("一道斑马线"), L("另一组平行线"),
            L("建筑的轮廓"), L("它在水里的倒影"),
            L("一棵树的枝丫"), L("交错的电线"),
            L("同一条街的起点"), L("走到它的尽头")
        ]
        }
    }

    func prompt(at index: Int) -> String? {
        guard index >= 0 else { return nil }
        let lines = prompts
        if lines.count == 1 { return lines.first }
        guard lines.indices.contains(index) else { return nil }
        return (index.isMultiple(of: 2) ? L("左格") : L("右格")) + " · " + lines[index]
    }
}

extension Roll {
    var photoAssignment: PhotoAssignment? {
        isTutorial ? nil : assignmentID.flatMap(PhotoAssignment.init(rawValue:))
    }

    var assignmentPrompt: String? {
        guard promptsPaused != true, shotCount < capacity else { return nil }
        return photoAssignment?.prompt(at: shotCount)
    }
}

struct AssignmentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: PhotoAssignment?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: L("摄影委托"), close: { dismiss() }) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L("过片后显示提示。轻点计数窗可重读或暂停。"))
                        .foregroundStyle(MarkII.silver).font(.subheadline)
                    Button { choose(nil) } label: {
                        Label(L("自由拍摄"), systemImage: selection == nil ? "checkmark.circle.fill" : "circle")
                            .frame(minHeight: 44)
                    }.foregroundStyle(MarkII.lightGold)
                    Text(L("整卷主题")).font(.headline)
                    ForEach(PhotoAssignment.allCases.filter { $0.prompts.count == 1 }) { card($0) }
                    Text(L("半格接龙")).font(.headline).padding(.top, 6)
                    Text(L("左右各拍一格，可轮流拍。完成六对后自由拍摄。"))
                        .foregroundStyle(MarkII.silver).font(.subheadline)
                    ForEach(PhotoAssignment.allCases.filter { $0.prompts.count > 1 }) { card($0) }
                }.frame(maxWidth: 480).padding(20)
            }
        }
        .foregroundStyle(MarkII.paper).background(MarkII.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func choose(_ item: PhotoAssignment?) {
        selection = item
        Haptics.shared.tick()
        dismiss()
    }

    private func card(_ item: PhotoAssignment) -> some View {
        Button { choose(item) } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(.headline)
                    Text(item.prompts.prefix(2).joined(separator: "  /  ")).font(.subheadline)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: selection == item ? "checkmark.circle.fill" : "chevron.right")
            }
            .foregroundStyle(Color(hex: 0x392c20)).padding(16)
            .background(Color(hex: 0xeadaba), in: RoundedRectangle(cornerRadius: 5))
        }.buttonStyle(.plain).accessibilityIdentifier("assignment." + item.id)
    }
}
