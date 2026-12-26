import SwiftUI
import UniformTypeIdentifiers

struct BackupPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var service = BackupService.shared
    @State private var mode: Mode?
    @State private var picking = false
    @State private var source: URL?
    @State private var customFolder = false
    @State private var selectionFailed = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var versions: [String] = []
    @State private var version = ""
    @State private var progress = 0.0
    @State private var busy = false
    @State private var message = ""
    @State private var target: URL?
    @State private var stage: LibraryBackup.Staged?
    @State private var restorePreferences = false
    @State private var size: Int64 = 0
    @State private var sizeRevision = 0

    enum Mode: CaseIterable {
        case save, file, history, setup
        var title: String {
            switch self {
            case .save: L("创建完整备份")
            case .file: L("从备份文件恢复")
            case .history: L("从自动备份恢复")
            case .setup: L("设置 iCloud 自动备份")
            }
        }
        var submit: String {
            switch self {
            case .setup: L("开启备份")
            case .save: L("创建备份")
            case .file, .history: L("校验备份")
            }
        }
        var creates: Bool { self == .save || self == .setup }
        var folder: Bool { self == .setup || self == .history }
    }

    var body: some View {
        TransferPage(title: L("备份与迁移"), back: mode != nil, busy: busy, close: {
            if mode == nil { dismiss() } else { reset() }
        }) {
            if let stage { review(stage) }
            else { home }
            if busy && mode == nil { ProgressView(value: progress) }
            if (mode == nil || stage != nil) && !message.isEmpty { Text(message).foregroundStyle(MarkII.lightGold) }
        }
        .id(stage?.index.name)
        .coveredByModal(mode != nil && stage == nil)
        .overlay {
            if let mode, stage == nil {
                MarkDrawer(busy: busy, cancel: reset) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(mode.title).drawerHeading()
                        editor(mode)
                        if busy { ProgressView(value: progress) }
                        if !message.isEmpty { Text(message).font(.system(size: 13)).foregroundStyle(MarkII.lightGold) }
                    }
                } actions: {
                    HStack(spacing: 10) {
                        Button { Haptics.shared.chrome(); reset() } label: { MarkAction(L("取消"), primary: false) }
                        execute(mode)
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .fileImporter(isPresented: $picking, allowedContentTypes: mode?.folder == true ? [.folder] :
                        [UTType(filenameExtension: "hcbackup") ?? .data]) { result in
            switch result {
            case .failure:
                // Never silently fall back to the default folder or a prior selection.
                selectionFailed = true
                source = nil
                versions = []
                version = ""
                message = L("无法读取备份，请检查云盘或文件夹权限")
                Haptics.shared.failure()
            case .success(let url):
                selectionFailed = false
                source = url
                customFolder = mode?.folder == true
                message = ""
                versions = []
                version = ""
                if mode == .history {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            versions = try await Task.detached { try LibraryBackup.history(in: url) }.value
                            version = versions.first ?? ""
                            if versions.isEmpty { message = L("此文件夹中未找到备份版本") }
                        } catch { message = L("无法读取备份，请检查云盘或文件夹权限") }
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { target != nil }, set: { if !$0 { cleanupExport() } })) {
            if let target {
                ArchiveDestination(url: target) { saved in
                    cleanupExport()
                    if saved {
                        service.manualSaved()
                        reset()
                        message = L("备份文件已保存")
                        Haptics.shared.latch()
                    }
                }
            }
        }
        .task(id: sizeRevision) {
            let storage = await model.libraryStorage(formalOnly: true)
            guard !Task.isCancelled else { return }
            size = storage.originals + storage.prints
        }
        .task(id: service.generation) {
            while service.enabled && !Task.isCancelled {
                await service.refreshStatus()
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
            }
        }
        .onDisappear { stage?.discard() }
    }

    @ViewBuilder private var home: some View {
        let rolls = model.rolls.filter { !$0.isTutorial }
        HStack(spacing: 10) {
            counter(L("正式卷"), L("\(rolls.count) 卷"))
            MarkII.line.frame(width: 1, height: 32)
            counter(L("照片"), L("\(rolls.reduce(0) { $0 + $1.frames.count }) 格"))
            MarkII.line.frame(width: 1, height: 32)
            counter(L("预计大小"), LibraryStorage.size(size))
        }
        .padding(.vertical, 14).modifier(TransferInset())
        TransferHeading(text: L("胶卷备份"))
        if rolls.isEmpty { TransferNote(text: L("暂无可备份的正式卷")) }
        else { action(.save) }
        if let date = service.lastManual { TransferNote(text: L("上次手动备份") + "  " + TransferTime.stamp(date)) }
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: Binding(get: { service.enabled }, set: { enabled in
                if enabled { reset(); mode = .setup }
                else {
                    do { try service.disable(); message = L("已关闭，历史备份仍保留") }
                    catch { message = L("未能关闭，请重试"); Haptics.shared.failure() }
                }
            })) {
                Text(L("iCloud 自动备份")).font(.system(size: 15, weight: .medium))
            }
            .disabled(service.busy).accessibilityIdentifier("backup.setup")
            if service.enabled {
                if !rolls.isEmpty || service.lastAutomatic != nil || service.needsFolder { backupStatus }
                TransferValue(title: L("文件夹"), value: service.folderName)
                Button {
                    Haptics.shared.chrome()
                    reset()
                    mode = .setup
                    picking = true
                } label: { TransferLink(title: L("重新设置备份位置")) }
                .disabled(service.busy).accessibilityIdentifier("backup.reconfigure")
                if service.busy { ProgressView(value: service.progress) }
                Button { Haptics.shared.chrome(); Task { await service.run() } } label: {
                    MarkAction(L("立即备份"), primary: false)
                }.disabled(service.busy).padding(.top, 8)
            }
        }
        TransferNote(text: L("连接 Wi-Fi 时自动备份，系统允许时可在后台继续。锁屏可能暂停备份。换机前请在「文件」确认同步完成。"))
        VStack(alignment: .leading, spacing: 0) {
            TransferHeading(text: L("换机恢复"))
            action(.file)
            action(.history)
        }
        TransferNote(text: L("先校验再合并。保留本机胶卷，恢复的照片重新计算导出状态。"))
        if model.bodySyncIssue {
            TransferNote(text: L("机身记录同步暂停，新的使用记录仍保存在本机。"))
        }
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("胶卷备份")).font(.subheadline)
                TransferNote(text: L("备份包含正式胶卷、照片和未完成的双曝，不含冲印记录。加购相纸余量通过 iCloud 另行同步。"))
                MarkII.line.frame(height: 1)
                HStack {
                    Text(L("机身记录"))
                    Spacer()
                    Text(model.bodySyncIssue ? L("同步暂停") :
                            (model.syncBodyHistory ? L("iCloud 同步已开启") : L("iCloud 同步未开启")))
                        .foregroundStyle(MarkII.lightGold)
                }.font(.subheadline)
                TransferNote(text: L("机身编号、快门次数和磨损记录不在胶卷备份中。可在「机身信息」中开启 iCloud 同步。"))
            }.padding(.vertical, 8)
        } label: {
            Text(L("备份范围")).frame(minHeight: 44)
        }
    }

    private var backupStatus: some View {
        let warning = Color(hex: 0xffb06e)
        let pending = service.pending ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            if service.needsFolder {
                Text(L("请重新选择 iCloud 云盘文件夹")).foregroundStyle(warning)
            } else if service.busy {
                Text(L("正在备份")).foregroundStyle(MarkII.lightGold)
            } else if service.failed {
                Text(L("上次备份失败")).foregroundStyle(warning)
            } else if service.upload == .failed {
                Text(L("iCloud 上传异常，请检查「文件」")).foregroundStyle(warning)
            } else if pending > 0 {
                Text(L("待备份 \(pending) 卷")).foregroundStyle(MarkII.lightGold)
            } else if service.lastAutomatic != nil {
                switch service.upload {
                case .uploaded: Text(L("上次备份已上传"))
                case .waiting: Text(L("等待 iCloud 上传"))
                case .unknown: Text(L("上传状态未知，请在「文件」确认"))
                case .failed: EmptyView()
                }
            } else if service.status.isEmpty {
                Text(L("等待首次备份"))
            }
            if !service.busy && !service.needsFolder && !service.status.isEmpty {
                Text(service.status).font(.system(size: 13)).foregroundStyle(MarkII.silver)
            }
            if let date = service.lastAutomatic {
                Text(L("上次写入") + " · " + TransferTime.stamp(date))
                    .font(HalfType.mono(11)).foregroundStyle(MarkII.muted)
            }
        }
        .font(.system(size: 14, weight: .medium)).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.55) }
    }

    private func counter(_ label: String, _ value: String) -> some View {
        VStack(spacing: 7) {
            Text(label).font(.system(size: 12)).foregroundStyle(MarkII.silver)
            Text(value).font(HalfType.mono(17)).foregroundStyle(MarkII.lightGold)
                .lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity)
    }

    private func action(_ next: Mode) -> some View {
        Button {
            reset()
            mode = next
            if next == .history {
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        let configuredID = service.configuredID
                        let (url, names) = try await Task.detached {
                            let url = try BackupService.historyFolder(configuredID: configuredID)
                            return (url, try LibraryBackup.history(in: url))
                        }.value
                        source = url
                        customFolder = url.lastPathComponent != "Documents"
                        if !names.isEmpty {
                            versions = names
                            version = names[0]
                        } else { message = L("此文件夹中未找到备份版本") }
                    } catch { message = L("无法读取备份，请检查云盘或文件夹权限") }
                }
            }
            Haptics.shared.chrome()
        } label: {
            if next == .save { MarkAction(next.title) }
            else { TransferLink(title: next.title) }
        }
        .accessibilityIdentifier("backup.\(next)")
    }

    @ViewBuilder private func editor(_ mode: Mode) -> some View {
        if mode == .save {
            TransferNote(text: L("包含正式卷和未完成的双曝，不含体验卷、会员、加急券和立体相纸记录。"))
        }
        if mode != .save {
            TransferGroup {
                if mode.folder && !customFolder && !selectionFailed {
                    TransferValue(title: L("文件夹"), value: "iCloud Drive / HALF CAM")
                }
                Button { Haptics.shared.chrome(); picking = true } label: {
                    TransferLink(title: (mode.folder && !customFolder ? nil : source?.lastPathComponent) ?? (mode.folder ? L("选择其他文件夹") : L("选择备份文件")))
                }.accessibilityIdentifier("backup.choose")
                if mode == .history && !versions.isEmpty {
                    Menu {
                        Picker(L("备份版本"), selection: $version) {
                            ForEach(versions, id: \.self) { name in Text(versionTitle(name)).tag(name) }
                        }
                    } label: { TransferValue(title: L("备份版本"), value: versionTitle(version), selectable: true) }
                    .onChange(of: version) { old, new in if !old.isEmpty && !new.isEmpty { Haptics.shared.tick() } }
                }
            } footer: {
                if mode.folder {
                    Text(L("请完整保留 HALF CAM Backups 文件夹。"))
                }
            }
        }
        BackupPasswordFields(creates: mode.creates, automatic: mode == .setup,
                             password: $password, confirmation: $confirmation)
    }

    private func execute(_ mode: Mode) -> some View {
        let available = valid(mode) && !service.busy && !model.exportBusy && !busy
        return Button {
            busy = true
            message = ""
            progress = 0
            Haptics.shared.chrome()
            Task { await run(mode) }
        } label: { MarkAction(mode.submit, primary: available) }
        .disabled(!available).opacity(available ? 1 : 0.74)
        .accessibilityIdentifier("backup.run")
    }

    private func versionTitle(_ name: String) -> String {
        let components = name.split(separator: "-")
        guard components.count == 3, let millis = Double(components[1]), millis.isFinite,
              (0...9_999_999_999_999).contains(millis) else { return name }
        return TransferTime.stamp(Date(timeIntervalSince1970: millis / 1000), seconds: true)
    }

    private func valid(_ mode: Mode) -> Bool {
        guard !selectionFailed, !password.isEmpty, password.utf8.count <= 1024, mode.creates || source != nil else { return false }
        if mode.creates { return password.count >= 8 && password == confirmation }
        return mode == .file || !version.isEmpty
    }

    @ViewBuilder private func review(_ stage: LibraryBackup.Staged) -> some View {
        let plan = model.recoveryPlan(stage)
        TransferGroup {
            TransferValue(title: L("备份版本"), value: TransferTime.stamp(stage.index.created, seconds: true))
            TransferValue(title: L("可恢复"), value: L("\(plan.accepted.count) 卷"))
            TransferValue(title: L("同一胶卷，跳过"), value: L("\(plan.duplicates) 卷"))
            if !plan.updates.isEmpty {
                TransferValue(title: L("更新已有胶卷"), value: L("\(plan.updates.count) 卷"))
                if plan.extraFrames > 0 { TransferValue(title: L("补回照片"), value: L("\(plan.extraFrames) 格")) }
            }
            if plan.diverged > 0 {
                TransferNote(text: L("同卷内容冲突，保留本机版本，跳过 \(plan.diverged) 卷。")).padding(.vertical, 8)
            }
            if plan.conflicts > 0 {
                TransferNote(text: L("本机已有在拍卷，跳过备份中的在拍卷。相机空出后可再次恢复。")).padding(.vertical, 8)
            }
            if !plan.accepted.isEmpty {
                Toggle(L("恢复常用设置"), isOn: $restorePreferences)
            }
        } footer: {
            if !plan.accepted.isEmpty {
                DisclosureGroup(L("包含哪些设置")) {
                    Text(L("常用设置包括声音、触感、网格、微距、严格模式与自动导出。"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .tint(MarkII.lightGold)
            }
        }
        if plan.accepted.isEmpty {
            if plan.conflicts == 0 && plan.diverged == 0 { Text(L("所有胶卷均已在本机")) }
            Button { Haptics.shared.chrome(); reset() } label: { MarkAction(L("完成")) }
        } else {
            mergeButton(stage, plan: plan)
        }
        LazyVStack(spacing: 0) {
            ForEach(plan.accepted) { roll in
                HStack(spacing: 12) {
                    Cassette(film: FilmCatalog.recipe(id: roll.filmId), height: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(roll.albumTitle).font(roll.titleFont)
                        Text(roll.albumSubtitle).font(.caption).foregroundStyle(MarkII.silver)
                    }
                    Spacer()
                    Text(L("\(roll.shotCount) 格")).foregroundStyle(MarkII.silver)
                }.padding(.vertical, 7).overlay(alignment: .bottom) {
                    MarkII.line.frame(height: 0.55)
                }
            }
        }
    }

    private func mergeButton(_ stage: LibraryBackup.Staged, plan: LibraryBackup.Plan) -> some View {
        Button {
            do {
                try model.commitRecovery(stage, expected: plan.accepted.map(\.id), preferences: restorePreferences)
                reset()
                sizeRevision += 1
                message = L("已恢复 \(plan.accepted.count) 卷")
                Haptics.shared.latch()
            } catch {
                reset()
                message = L("恢复未完成，请检查存储空间后重试")
                Haptics.shared.failure()
            }
        } label: { MarkAction(L("合并到本机")) }
        .disabled(model.exportBusy || service.busy)
        .accessibilityIdentifier("backup.merge")
    }

    private func cleanupExport() {
        if let target { try? FileManager.default.removeItem(at: target.deletingLastPathComponent()) }
        target = nil
    }

    private func reset() {
        mode = nil
        stage?.discard()
        stage = nil
        source = nil
        customFolder = false
        selectionFailed = false
        versions = []
        version = ""
        password = ""
        confirmation = ""
        restorePreferences = false
        message = ""
        progress = 0
    }

    private func run(_ mode: Mode) async {
        defer { busy = false }
        let pass = password
        let progressHandler: LibraryBackup.Progress = { done, count in
            Task { @MainActor in progress = Double(done) / Double(count) }
        }
        do {
            switch mode {
            case .setup:
                try await service.configure(folder: source, password: pass)
                reset()
                message = L("已开启自动备份")
                Haptics.shared.latch()
            case .save:
                let snapshot = try model.backupSnapshot()
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let file = folder.appendingPathComponent("HALF CAM \(Int(Date().timeIntervalSince1970)).hcbackup")
                do {
                    _ = try await Task.detached(priority: .userInitiated) {
                        try LibraryBackup.write(snapshot, password: pass, destination: file, folderMode: false, progress: progressHandler)
                    }.value
                    target = file
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    throw error
                }
            case .file, .history:
                guard let source else { return }
                let name = mode == .history ? version : nil
                stage = try await Task.detached(priority: .userInitiated) {
                    try LibraryBackup.stage(source, version: name, password: pass, progress: progressHandler)
                }.value
                password = ""
            }
        } catch {
            Haptics.shared.failure()
            if mode == .setup { message = L("请检查 iCloud 云盘是否开启，或选择其他文件夹") }
            else if mode == .save { message = L("归档失败，请检查原件和存储空间") }
            else if (error as NSError).code == NSFileWriteOutOfSpaceError { message = L("记录保存失败，请检查存储空间") }
            else { message = L("请检查密码和归档文件是否完整") }
        }
    }
}

// The archive and library flows use the same hardware header and row rhythm as Settings.
struct TransferPage<Content: View>: View {
    let title: String
    let back: Bool
    let busy: Bool
    let close: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            MarkHeader(title: title, closeTitle: back ? L("返回") : L("合上"), handle: false, close: close) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) { content }
                    .frame(maxWidth: 540, alignment: .leading)
                    .padding(.horizontal, 21).padding(.top, 16).padding(.bottom, 34)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
        }
        .background { MarkSurface().ignoresSafeArea() }
        .font(.system(size: 15)).foregroundStyle(MarkII.paper)
        .buttonStyle(TransferButtonStyle()).toggleStyle(MarkSwitch())
        .preferredColorScheme(.dark).tint(MarkII.lightGold)
        .statusBarHidden()
        .disabled(busy)
    }
}

private struct TransferButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
    }
}

struct TransferGroup<Content: View, Footer: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
            VStack(alignment: .leading, spacing: 4) { footer }
                .font(.system(size: 12)).lineSpacing(3).foregroundStyle(MarkII.muted)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
        }
    }
}

struct TransferField: View {
    let title: String
    @Binding var value: String
    init(_ title: String, text: Binding<String>) {
        self.title = title
        _value = text
    }
    var body: some View {
        SecureField(title, text: $value, prompt: Text(title).foregroundColor(MarkII.muted))
            .modifier(TransferInset())
            .padding(.vertical, 4)
    }
}

struct TransferHeading: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(MarkII.lightGold)
            .padding(.top, 6).padding(.bottom, 4)
    }
}

private struct TransferNote: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12)).lineSpacing(3).foregroundStyle(MarkII.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct TransferLink: View {
    let title: String
    var tool: MarkTool? = nil
    var body: some View {
        HStack(spacing: 10) {
            if let tool {
                MarkToolTitle(title, tool: tool).multilineTextAlignment(.leading)
            } else {
                Text(title).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(MarkII.silver)
        }
        .frame(minHeight: 53).contentShape(Rectangle())
        .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.55) }
    }
}

private struct TransferValue: View {
    let title: String
    let value: String
    var selectable = false
    var body: some View {
        HStack(spacing: 10) {
            Text(title).layoutPriority(1)
            Spacer(minLength: 0)
            Text(value).font(.system(size: 14)).monospacedDigit().lineLimit(2).minimumScaleFactor(0.8).foregroundStyle(MarkII.silver)
                .multilineTextAlignment(.trailing)
            if selectable { Image(systemName: "chevron.up.chevron.down").font(.system(size: 11)) }
        }
        .frame(minHeight: 48).contentShape(Rectangle())
        .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.55) }
    }
}

struct TransferInset: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, 12).frame(minHeight: 48)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(LinearGradient(colors: [.black.opacity(0.82), .black.opacity(0.32)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(MarkII.line, lineWidth: 0.7))
            }
    }
}

enum TransferTime {
    static func stamp(_ date: Date, seconds: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = seconds ? "yyyy.MM.dd HH:mm:ss" : "yyyy.MM.dd HH:mm"
        return formatter.string(from: date)
    }
}

private struct BackupPasswordFields: View {
    let creates: Bool
    let automatic: Bool
    @Binding var password: String
    @Binding var confirmation: String

    var body: some View {
        TransferGroup {
            TransferField(L("归档密码"), text: $password).accessibilityIdentifier("backup.password")
            if creates {
                TransferField(L("再次输入密码"), text: $confirmation).accessibilityIdentifier("backup.confirm")
            }
        } footer: {
            if creates {
                Text(confirmation.isEmpty || confirmation == password ? L("至少 8 位，遗忘密码将无法恢复。") : L("两次密码不一致"))
                if automatic { Text(L("自动备份密码仅保存在本机钥匙串中。")) }
            }
        }
    }
}

struct BackupOffer: ViewModifier {
    let rollID: UUID
    let idlePage: Int?
    @State private var showing = false
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content.coveredByModal(showing)
            .overlay {
                if showing {
                    BackupOfferDrawer {
                        withAnimation(reduced ? nil : HalfMotion.panel) {
                            showing = false
                            if model.backupOfferID == rollID { model.backupOfferID = nil }
                        }
                    }.transition(.opacity)
                }
            }
            .onDisappear {
                if showing && model.backupOfferID == rollID { model.backupOfferID = nil }
            }
            // Restart on page turns or interaction. The pickup bag is optional on
            // short screens, so time from the print handoff, not its appearance.
            .task(id: idlePage) {
                guard idlePage != nil, !showing else { return }
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                guard !Task.isCancelled, model.backupOfferID == rollID else { return }
                guard UserDefaults.standard.bool(forKey: BackupService.offerKey),
                      !BackupService.shared.enabled, !model.syncBodyHistory else {
                    model.backupOfferID = nil
                    return
                }
                UserDefaults.standard.set(false, forKey: BackupService.offerKey)
                withAnimation(reduced ? nil : HalfMotion.panel) { showing = true }
            }
    }
}

struct BackupOfferDrawer: View {
    var previewOnly = false
    let dismiss: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    private var stacked: Bool { typeSize.isAccessibilitySize }
    @State private var backup = true
    @State private var history = true
    @State private var editing = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var error = ""

    private var valid: Bool {
        editing ? password.count >= 8 && password.utf8.count <= 1024 && password == confirmation : backup || history
    }

    var body: some View {
        MarkDrawer(busy: busy, scrollActionsWhenShort: true, cancel: back) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: editing ? "lock" : "icloud").font(.system(size: 19))
                        .foregroundStyle(MarkII.lightGold).accessibilityHidden(true)
                    Text(editing ? L("设置 iCloud 自动备份") : L("保护你的胶卷")).drawerHeading()
                }
                if editing {
                    TransferValue(title: L("文件夹"), value: "iCloud Drive / HALF CAM")
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    BackupPasswordFields(creates: true, automatic: true, password: $password, confirmation: $confirmation)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    if busy { ProgressView() }
                } else {
                    option(L("iCloud 自动备份"), L("设置密码后，连上 Wi-Fi 自动备份胶卷、原片和成片。"), $backup, "backup.offer.rolls")
                    MarkII.line.frame(height: 1)
                    option(L("同步机身记录到 iCloud"), L("换机后保留机身编号、快门次数和磨损记录。"), $history, "backup.offer.body")
                    Text(L("以后可在「机身设置」里的「备份与迁移」开启自动备份，在「机身信息」开启同步。"))
                        .font(.footnote).foregroundStyle(MarkII.silver)
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
                if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(MarkII.lightGold) }
            }
            .onChange(of: backup) { _, _ in error = "" }
            .onChange(of: history) { _, _ in error = "" }
        } actions: {
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Button(action: back) { MarkAction(editing ? L("返回") : L("稍后再说"), primary: false) }
                    .accessibilityIdentifier("backup.offer.later")
                Button(action: proceed) {
                    MarkAction(previewOnly && (editing || !backup) ? L("完成") :
                                (editing ? L("开启备份") : (backup ? L("继续设置") : L("开启同步"))))
                }.disabled(!valid).opacity(valid ? 1 : 0.45).accessibilityIdentifier("backup.offer.next")
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    private func option(_ title: String, _ note: String, _ on: Binding<Bool>, _ id: String) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.medium))
                Text(note).font(.footnote).foregroundStyle(MarkII.silver)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }.toggleStyle(MarkSwitch(stacked: stacked))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .accessibilityIdentifier(id)
    }

    private func back() {
        guard !busy else { return }
        if editing {
            password = ""
            confirmation = ""
            error = ""
            withAnimation(reduced ? nil : HalfMotion.panel) { editing = false }
        } else { dismiss() }
    }

    private func proceed() {
        guard valid, !busy else { return }
        Haptics.shared.chrome()
        if previewOnly && (editing || !backup) {
            dismiss()
            return
        }
        if !backup {
            model.setBodySync(true)
            if model.syncBodyHistory {
                dismiss()
                model.feedback.post(L("iCloud 同步已开启"), .album)
            }
            else { error = L("登录 iCloud 并开启 iCloud 云盘后可同步机身记录。") }
        } else if !editing {
            withAnimation(reduced ? nil : HalfMotion.panel) { editing = true }
        } else {
            busy = true
            error = ""
            Task {
                defer { busy = false }
                do {
                    try await BackupService.shared.configure(folder: nil, password: password)
                    if history { model.setBodySync(true) }
                    Haptics.shared.latch()
                    dismiss()
                    model.feedback.post(L("已开启自动备份"), .album)
                } catch {
                    self.error = L("未能开启备份。请检查 iCloud 云盘后重试。")
                    Haptics.shared.failure()
                }
            }
        }
    }
}
