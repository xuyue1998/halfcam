import BackgroundTasks
import Foundation
import Network
import Observation
import Security
import UIKit

/// The bookmark grants access only to the folder the user picked. The
/// password is device-only and is never stored with the backup.
private struct BackupAccess: Codable {
    let bookmark: Data?
    var account: Data? = nil
    let password: String
    let id: UUID
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.xuyue.HalfCam.library-backup",
         kSecAttrAccount as String: "selected-folder"]
    }

    func store() throws {
        let value: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var code = SecItemUpdate(Self.query as CFDictionary, value as CFDictionary)
        if code == errSecItemNotFound {
            code = SecItemAdd(Self.query.merging(value) { _, b in b } as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw LibraryBackup.Failure.inaccessible }
    }

    static func load() throws -> Self {
        var options = query
        options[kSecReturnData as String] = true
        var result: CFTypeRef?
        let code = SecItemCopyMatching(options as CFDictionary, &result)
        // The keychain can lock before UIKit delivers the protected-data notification.
        if code == errSecInteractionNotAllowed { throw CancellationError() }
        guard code == errSecSuccess, let data = result as? Data else { throw LibraryBackup.Failure.inaccessible }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func resolve() throws -> URL {
        guard let bookmark else {
            guard let account else { throw LibraryBackup.Failure.inaccessible }
            return try CloudBackupFolder.documents(expectedAccount: account)
        }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw LibraryBackup.Failure.inaccessible }
        return url
    }
}

enum CloudBackupFolder {
    static let identifier = "iCloud.com.xuyue.HalfCam"

    // Resolve again on every run. A different signed-in Apple account must
    // explicitly opt in before any photos are written into its container.
    static func identity() throws -> Data {
        guard let token = FileManager.default.ubiquityIdentityToken else { throw LibraryBackup.Failure.inaccessible }
        return try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: token is NSSecureCoding)
    }

    static func documents(expectedAccount: Data? = nil) throws -> URL {
        let manager = FileManager.default
        guard let root = manager.url(forUbiquityContainerIdentifier: identifier),
              let current = manager.ubiquityIdentityToken else { throw LibraryBackup.Failure.inaccessible }
        if let expectedAccount {
            let reader = try NSKeyedUnarchiver(forReadingFrom: expectedAccount)
            defer { reader.finishDecoding() }
            // Only decode the identity stored in this device's private Keychain.
            reader.requiresSecureCoding = current is NSSecureCoding
            guard let token = current as? NSObject,
                  let original = reader.decodeObject(of: [type(of: token)], forKey: NSKeyedArchiveRootObjectKey) as? NSObject,
                  original.isEqual(current) else { throw LibraryBackup.Failure.inaccessible }
        }
        return root.appendingPathComponent("Documents", isDirectory: true)
    }
}

@Observable @MainActor
final class BackupService {
    static let shared = BackupService()
    static let offerKey = "libraryBackup.offerAfterDevelopment"
    private static let accessKey = "libraryBackup.folderID"
    private static let folderKey = "libraryBackup.folderName"
    private static let latestKey = "libraryBackup.lastAutomatic"
    private static let failureKey = "libraryBackup.lastFailed"
    private static let manualKey = "libraryBackup.lastManual"
    private(set) var enabled = UserDefaults.standard.string(forKey: accessKey) != nil
    private(set) var folderName = UserDefaults.standard.string(forKey: folderKey) ?? ""
    private(set) var lastAutomatic = UserDefaults.standard.object(forKey: latestKey) as? Date
    private(set) var lastManual = UserDefaults.standard.object(forKey: manualKey) as? Date
    private(set) var status = ""
    private(set) var pending: Int?
    private(set) var upload: LibraryBackup.Upload = .unknown
    private(set) var needsFolder = false
    private(set) var failed = UserDefaults.standard.bool(forKey: failureKey) {
        didSet { UserDefaults.standard.set(failed, forKey: Self.failureKey) }
    }
    private(set) var generation = 0
    @ObservationIgnored private var configuring = false
    private(set) var busy = false
    private(set) var progress = 0.0
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var wifi = false
    @ObservationIgnored private var active = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var worker: Task<LibraryBackup.Index, Error>?

    private static let identifier = "com.xuyue.HalfCam.libraryBackup"
    @ObservationIgnored private var grace = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var processing: BGTask?
    @ObservationIgnored private var pathTimeout: Task<Void, Never>?
    @ObservationIgnored private var currentLease = UUID()

    func register(model: AppModel) {
        self.model = model
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            MainActor.assumeIsolated { BackupService.shared.accept(task) }
        }
    }

    private func requestRetry() {
        guard enabled, !needsFolder else { return }
        let request = BGProcessingTaskRequest(identifier: Self.identifier)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        // Background refresh can be disabled. Foreground retries remain independent.
        try? BGTaskScheduler.shared.submit(request)
    }

    private func accept(_ task: BGTask) {
        guard enabled, !active, !busy, processing == nil, grace == .invalid else {
            task.setTaskCompleted(success: false)
            return
        }
        processing = task
        task.expirationHandler = { [weak self, weak task] in
            Task { @MainActor in
                guard let self, let task, self.processing === task else { return }
                self.interrupt()
            }
        }
        dirty = true
        requestRetry()
        guard UIApplication.shared.isProtectedDataAvailable else {
            finishBackground(success: false)
            return
        }
        // Do not trust the last path from before the process was suspended.
        monitor?.cancel()
        monitor = nil
        wifi = false
        monitorNetwork()
        pathTimeout = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            finishBackground(success: false)
        }
    }

    private func startPending() {
        guard !busy, !active, processing != nil || grace != .invalid else { return }
        guard wifi, dirty, !configuring, UIApplication.shared.isProtectedDataAvailable else {
            finishBackground(success: false)
            return
        }
        Task { await run() }
    }

    private func finishBackground(success: Bool) {
        pathTimeout?.cancel()
        pathTimeout = nil
        if let task = processing {
            processing = nil
            task.expirationHandler = nil
            task.setTaskCompleted(success: success)
        }
        if grace != .invalid {
            let token = grace
            grace = .invalid
            UIApplication.shared.endBackgroundTask(token)
        }
    }

    private func interrupt() {
        scheduled?.cancel()
        worker?.cancel()
        dirty = true
        finishBackground(success: false)
    }

    func protectedDataUnavailable() {
        guard enabled, busy || dirty else { return }
        requestRetry()
        interrupt()
    }

    func protectedDataAvailable() {
        guard active, enabled, dirty, !needsFolder, UIApplication.shared.isProtectedDataAvailable else { return }
        monitorNetwork()
        changed()
    }

    func setActive(_ value: Bool, model: AppModel) {
        self.model = model
        let wasActive = active
        active = value
        if value {
            finishBackground(success: false)
            if enabled { monitorNetwork(); changed() }
            return
        }
        guard wasActive, enabled else { return }
        scheduled?.cancel()
        guard busy || dirty else { return }
        requestRetry()
        guard wifi, UIApplication.shared.isProtectedDataAvailable else { interrupt(); return }
        // Hand off the existing writer, or flush changes still in the debounce window.
        let lease = UUID()
        currentLease = lease
        grace = UIApplication.shared.beginBackgroundTask(withName: "HALF CAM backup") { [weak self] in
            guard let self, self.currentLease == lease, self.grace != .invalid else { return }
            self.interrupt()
        }
        guard grace != .invalid else { interrupt(); return }
        startPending()
    }

    private func monitorNetwork() {
        guard monitor == nil else { return }
        let path = NWPathMonitor()
        path.pathUpdateHandler = { [weak self, weak path] update in
            let available = update.status == .satisfied && update.usesInterfaceType(.wifi)
            Task { @MainActor in
                guard let self, self.enabled, self.monitor === path else { return }
                self.pathTimeout?.cancel()
                self.wifi = available
                if !available { self.worker?.cancel(); self.status = L("等待 Wi-Fi") }
                else if self.status == L("等待 Wi-Fi") { self.status = "" }
                self.changed()
                self.startPending()
            }
        }
        path.start(queue: DispatchQueue(label: "halfcam.backup.network"))
        monitor = path
    }

    nonisolated static func historyFolder(configuredID: String?) throws -> URL {
        if let configuredID {
            let access = try BackupAccess.load()
            guard access.id.uuidString == configuredID else { throw LibraryBackup.Failure.inaccessible }
            return try access.resolve()
        }
        return try CloudBackupFolder.documents()
    }

    var configuredID: String? { UserDefaults.standard.string(forKey: Self.accessKey) }

    func refreshStatus() async {
        guard enabled, !busy, let model, let id = UserDefaults.standard.string(forKey: Self.accessKey) else { return }
        let generation = self.generation
        do {
            let snapshot = try model.backupSnapshot()
            let result = try await Task.detached(priority: .utility) { () throws -> (Int, LibraryBackup.Upload) in
                let access = try BackupAccess.load()
                guard access.id.uuidString == id else { throw LibraryBackup.Failure.inaccessible }
                let cache = snapshot.root.deletingLastPathComponent().appendingPathComponent("last-\(id).hcstate")
                let index = try? JSONDecoder().decode(LibraryBackup.Index.self, from: Data(contentsOf: cache))
                let count = try LibraryBackup.pendingRolls(snapshot.rolls, since: index)
                let folder = try access.resolve()
                guard let index else { return (count, .unknown) }
                let state = try LibraryBackup.withScope(folder) { try LibraryBackup.uploadState(index, in: folder) }
                return (count, state)
            }.value
            guard !Task.isCancelled, generation == self.generation, enabled, !busy else { return }
            pending = result.0
            upload = result.1
            needsFolder = false
        } catch LibraryBackup.Failure.empty {
            pending = 0
            upload = .unknown
        } catch LibraryBackup.Failure.changed {
            return
        } catch {
            guard generation == self.generation, !Task.isCancelled, enabled, !busy,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            upload = .unknown
            needsFolder = true
        }
    }

    func configure(folder: URL?, password: String) async throws {
        guard !busy, password.count >= 8 else { throw LibraryBackup.Failure.invalid }
        configuring = true
        defer { configuring = false }
        let access = try await Task.detached {
            guard let folder else {
                let account = try CloudBackupFolder.identity()
                let documents = try CloudBackupFolder.documents(expectedAccount: account)
                try FileManager.default.createDirectory(at: documents.appendingPathComponent(LibraryBackup.subdirectory),
                                                        withIntermediateDirectories: true)
                return BackupAccess(bookmark: nil, account: account, password: password, id: UUID())
            }
            return try LibraryBackup.withScope(folder) {
                let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isUbiquitousItemKey])
                guard values.isDirectory == true, values.isUbiquitousItem == true else {
                    throw LibraryBackup.Failure.inaccessible
                }
                let bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                return BackupAccess(bookmark: bookmark, password: password, id: UUID())
            }
        }.value
        try access.store()
        UserDefaults.standard.set(access.id.uuidString, forKey: Self.accessKey)
        let name = folder?.lastPathComponent ?? "iCloud Drive / HALF CAM"
        UserDefaults.standard.set(name, forKey: Self.folderKey)
        UserDefaults.standard.removeObject(forKey: Self.latestKey)
        lastAutomatic = nil
        pending = nil
        needsFolder = false
        failed = false
        upload = .unknown
        folderName = name
        UserDefaults.standard.set(false, forKey: Self.offerKey)
        enabled = true
        status = wifi ? "" : L("等待 Wi-Fi")
        monitorNetwork()
        changed()
    }

    func disable() throws {
        guard !busy else { throw LibraryBackup.Failure.changed }
        let result = SecItemDelete(BackupAccess.query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw LibraryBackup.Failure.inaccessible }
        scheduled?.cancel()
        monitor?.cancel()
        monitor = nil
        finishBackground(success: false)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        UserDefaults.standard.set(false, forKey: Self.offerKey)
        enabled = false
        generation &+= 1
        needsFolder = false
        failed = false
        pending = nil
        upload = .unknown
        wifi = false
        status = ""
        folderName = ""
        UserDefaults.standard.removeObject(forKey: Self.accessKey)
        UserDefaults.standard.removeObject(forKey: Self.folderKey)
    }

    func manualSaved() {
        lastManual = Date()
        UserDefaults.standard.set(lastManual, forKey: Self.manualKey)
    }

    func changed() {
        guard enabled else { return }
        dirty = true
        generation &+= 1
        pending = nil
        schedule(after: 18)
    }

    private func schedule(after seconds: TimeInterval) {
        scheduled?.cancel()
        guard active && enabled && wifi && !busy else { return }
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.active, !Task.isCancelled else { return }
            await self.run()
        }
    }

    func run() async {
        await model?.waitForLibrary()
        guard !busy else { return }
        guard let model, active || grace != .invalid || processing != nil,
              enabled, !configuring, UIApplication.shared.isProtectedDataAvailable else {
            finishBackground(success: false)
            return
        }
        var success = false
        defer { finishBackground(success: success) }
        guard wifi else { status = L("等待 Wi-Fi"); return }
        guard !model.isCapturing && !model.exportBusy && !model.pipelineRunning else {
            status = L("相机空闲后继续")
            schedule(after: 20)
            return
        }
        guard let id = UserDefaults.standard.string(forKey: Self.accessKey) else { return }
        busy = true
        progress = 0
        dirty = false
        status = L("正在备份")
        var retry = false
        defer {
            worker = nil
            busy = false
            if retry { dirty = true }
            if dirty { schedule(after: retry ? 120 : 18) }
            if (success && !dirty) || needsFolder {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
            }
        }
        do {
            let snapshot = try model.backupSnapshot()
            let job = Task.detached(priority: .utility) { () throws -> LibraryBackup.Index in
                let access = try BackupAccess.load()
                guard access.id.uuidString == id else { throw LibraryBackup.Failure.inaccessible }
                let url = try access.resolve()
                let cache = snapshot.root.deletingLastPathComponent().appendingPathComponent("last-\(id).hcstate")
                let previous = try? JSONDecoder().decode(LibraryBackup.Index.self, from: Data(contentsOf: cache))
                let index = try LibraryBackup.withScope(url) {
                    if access.bookmark != nil, try url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem != true {
                        throw LibraryBackup.Failure.inaccessible
                    }
                    return try LibraryBackup.write(snapshot, password: access.password, destination: url,
                                                   folderMode: true, previous: previous) { done, count in
                        Task { @MainActor in BackupService.shared.progress = Double(done) / Double(count) }
                    }
                }
                try? JSONEncoder().encode(index).write(to: cache, options: [.atomic, .completeFileProtection])
                return index
            }
            worker = job
            let index = try await job.value
            success = true
            generation &+= 1
            needsFolder = false
            failed = false
            pending = dirty ? nil : 0
            upload = .unknown
            lastAutomatic = index.created
            UserDefaults.standard.set(index.created, forKey: Self.latestKey)
            status = ""
        } catch where worker?.isCancelled == true || !UIApplication.shared.isProtectedDataAvailable || error is CancellationError {
            dirty = true
            status = wifi ? L("等待继续") : L("等待 Wi-Fi")
        } catch LibraryBackup.Failure.empty {
            success = true
            status = L("暂无可备份的正式卷")
        } catch LibraryBackup.Failure.inaccessible {
            failed = true
            needsFolder = true
            status = L("请重新选择 iCloud 云盘文件夹")
        } catch {
            failed = true
            retry = true
            status = L("备份未完成，稍后自动重试")
        }
    }
}
