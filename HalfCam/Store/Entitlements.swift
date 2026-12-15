import Foundation
import Observation
import StoreKit

enum AppLab {
    static var enabled: Bool {
        #if DEBUG
        true
        #else
        // TestFlight also uses sandbox receipts; only Debug builds expose lab tools.
        false
        #endif
    }
}

@Observable
@MainActor
final class Entitlements {
    struct Confirmation: Identifiable {
        enum Kind {
            case membership(MembershipTier, restored: Bool)
            case tickets(Int)
        }

        let id = UUID()
        let kind: Kind

        var title: String {
            switch kind {
            case .membership(let tier, let restored):
                return restored ? L("已恢复\(tier.title)") : L("\(tier.title)已开通")
            case .tickets(let count):
                return L("\(count) 张加急券已到账")
            }
        }
    }

    static let shared = Entitlements()
    static let yearlyId = "halfcam.yearly"
    static let lifetimeId = "halfcam.unlock"
    static let skipPack3Id = "halfcam.skip.3"
    static let skipProductIds: Set<String> = [skipPack3Id]

    var storeTier: MembershipTier = .free
    var yearlyProduct: Product?
    var lifetimeProduct: Product?
    var skipPack3: Product?
    var purchasing = false
    private(set) var restoring = false
    private(set) var hasYearlySubscription = false
    private(set) var confirmation: Confirmation?
    private(set) var note = ""
    private(set) var noticeID = UUID()
    var onSkipPackGranted: ((Int) -> Void)? {
        didSet {
            if let onSkipPackGranted, pendingSkipGrant != 0 {
                let delta = pendingSkipGrant
                pendingSkipGrant = 0
                onSkipPackGranted(delta)
            }
        }
    }
    private var skipTxCounts: [String: Int] = [:]
    private var skipRevokedIds: [String] = []
    private var pendingSkipGrant = 0
    private var pendingPurchase: (productID: String, message: String)?
    private var skipTxCloudReady = false
    private(set) var refreshing = false
    @ObservationIgnored private var previousRead: Task<Void, Never>?

    func clearNotice() {
        note = ""
    }

    func isPending(_ id: String) -> Bool {
        pendingPurchase?.productID == id
    }

    private func publish(_ message: String) {
        note = message
        noticeID = UUID()
    }

    private func confirm(_ kind: Confirmation.Kind) {
        note = ""
        confirmation = Confirmation(kind: kind)
    }

    var debugTier: MembershipTier? {
        didSet { persistDebug() }
    }

    var tier: MembershipTier {
        AppLab.enabled ? (debugTier ?? storeTier) : storeTier
    }

    private init() {
        loadDebug()
        loadSkipTx()
        Task { await listen() }
        Task { await refresh() }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await refreshEntitlements()
        do {
            var ids: Set<String> = [Self.yearlyId, Self.lifetimeId]
            ids.formUnion(Self.skipProductIds)
            let list = try await Product.products(for: ids)
            yearlyProduct = list.first { $0.id == Self.yearlyId }
            lifetimeProduct = list.first { $0.id == Self.lifetimeId }
            skipPack3 = list.first { $0.id == Self.skipPack3Id }
        } catch {
            yearlyProduct = nil
            lifetimeProduct = nil
            skipPack3 = nil
        }
        await reconcileSkipTransactions()
    }

    func buyYearly() async {
        await buy(yearlyProduct)
    }

    func buyLifetime() async {
        await buy(lifetimeProduct)
    }

    func buySkipPack(_ product: Product? = nil) async {
        await buy(product ?? skipPack3, membership: false)
    }

    static func skipCount(for productId: String) -> Int {
        switch productId {
        case skipPack3Id: 3
        default: 0
        }
    }

    func restore() async {
        guard !purchasing else { return }
        purchasing = true
        restoring = true
        note = ""
        defer {
            restoring = false
            purchasing = false
        }
        do {
            try await AppStore.sync()
            NSUbiquitousKeyValueStore.default.synchronize()
            mergeCloudSkipTx()
            persistSkipTx()
            NotificationCenter.default.post(name: .halfcamSkipCloudRestore, object: nil)
            // A foreground refresh may already be in flight when AppStore.sync returns.
            await refreshEntitlements()
            await reconcileSkipTransactions()
            followStoreAfterPurchase()
            if storeTier == .free {
                publish(L("未找到有效的年卡或买断记录。请确认购买时使用的 Apple 账户。"))
            } else {
                confirm(.membership(storeTier, restored: true))
            }
        } catch {
            publish(L("恢复未完成，请检查网络后重试。"))
        }
    }

    func setDebugTier(_ tier: MembershipTier?) {
        guard AppLab.enabled else { return }
        debugTier = tier
    }

    private func buy(_ product: Product?, membership: Bool = true) async {
        guard !purchasing else { return }
        guard let product else {
            publish(L("商店不可用"))
            return
        }
        guard !isPending(product.id) else {
            publish(L("购买待处理，完成后将自动更新。"))
            return
        }
        if membership {
            guard storeTier != .lifetime, product.id != Self.yearlyId || storeTier == .free else {
                followStoreAfterPurchase()
                return
            }
        }
        purchasing = true
        note = ""
        defer { purchasing = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                guard case .verified(let tx) = verification, tx.productID == product.id else {
                    publish(L("暂时无法验证交易，请稍后查看购买记录，避免重复付款。"))
                    return
                }
                let granted = applySkip(tx, emitGrant: true)
                await tx.finish()
                if membership {
                    await refreshEntitlements()
                    completeMembership(tx)
                } else if granted > 0 {
                    confirm(.tickets(granted))
                } else {
                    publish(L("交易已核对，请查看加急券余额。"))
                }
            case .pending:
                note = L("购买待处理，完成后将自动更新。")
                pendingPurchase = (product.id, note)
                noticeID = UUID()
            case .userCancelled:
                break
            @unknown default:
                publish(L("暂时无法验证交易，请稍后查看购买记录，避免重复付款。"))
            }
        } catch StoreKitError.userCancelled {
            return
        } catch {
            publish(L("购买未完成，请检查网络后重试。"))
        }
    }

    private func completeMembership(_ tx: Transaction) {
        let expected: MembershipTier = tx.productID == Self.lifetimeId ? .lifetime : .yearly
        guard tx.revocationDate == nil, storeTier == expected else {
            publish(L("暂时无法验证交易，请稍后查看购买记录，避免重复付款。"))
            return
        }
        followStoreAfterPurchase()
        confirm(.membership(expected, restored: false))
    }

    private func listen() async {
        for await result in Transaction.updates {
            if let tx = try? check(result) {
                let granted = applySkip(tx, emitGrant: true)
                await tx.finish()
                await refreshEntitlements()
                if let pendingPurchase, pendingPurchase.productID == tx.productID {
                    if note == pendingPurchase.message { note = "" }
                    self.pendingPurchase = nil
                    if !Self.skipProductIds.contains(tx.productID) {
                        completeMembership(tx)
                    }
                }
                if granted > 0 { confirm(.tickets(granted)) }
            }
        }
    }

    private func reconcileSkipTransactions() async {
        // A purchase completed just before a process exit can still be unfinished.
        // Deliver it before importing historical IDs, otherwise it is marked as
        // seen without ever granting its tickets.
        for await result in Transaction.unfinished {
            guard let tx = try? check(result), Self.skipProductIds.contains(tx.productID) else { continue }
            let granted = applySkip(tx, emitGrant: true)
            await tx.finish()
            if granted > 0 { confirm(.tickets(granted)) }
        }
        for await result in Transaction.all {
            guard let tx = try? check(result), Self.skipProductIds.contains(tx.productID) else { continue }
            applySkip(tx, emitGrant: false)
        }
    }

    @discardableResult
    private func applySkip(_ tx: Transaction, emitGrant: Bool) -> Int {
        guard Self.skipProductIds.contains(tx.productID) else { return 0 }
        let id = String(tx.id)
        let count = Self.skipCount(for: tx.productID)
        guard count > 0 else { return 0 }
        if tx.revocationDate != nil {
            revokeSkip(id)
        } else {
            return grantSkip(id, count: count, emit: emitGrant)
        }
        return 0
    }

    private func grantSkip(_ id: String, count: Int, emit: Bool) -> Int {
        if skipRevokedIds.contains(id) || skipTxCounts[id] != nil { return 0 }
        skipTxCounts[id] = count
        persistSkipTx()
        if emit { emitSkip(count) }
        return emit ? count : 0
    }

    private func revokeSkip(_ id: String) {
        if skipRevokedIds.contains(id) { return }
        skipRevokedIds.append(id)
        let granted = skipTxCounts[id]
        skipTxCounts.removeValue(forKey: id)
        persistSkipTx()
        if let granted { emitSkip(-granted) }
    }

    private func emitSkip(_ delta: Int) {
        if let onSkipPackGranted {
            onSkipPackGranted(delta)
        } else {
            pendingSkipGrant += delta
        }
    }

    private func refreshEntitlements() async {
        // A foreground refresh and a completed purchase may overlap. Each caller
        // must see its own completed read before reporting a result.
        let read = Task { [previousRead] in
            await previousRead?.value
            await readEntitlements()
        }
        previousRead = read
        await read.value
    }

    private func readEntitlements() async {
        var lifetime = false
        var yearly = false
        for await result in Transaction.currentEntitlements {
            guard let tx = try? check(result), tx.revocationDate == nil, !tx.isUpgraded else { continue }
            if tx.productID == Self.lifetimeId { lifetime = true }
            if tx.productID == Self.yearlyId { yearly = true }
        }
        hasYearlySubscription = yearly
        if lifetime {
            storeTier = .lifetime
        } else if yearly {
            storeTier = .yearly
        } else {
            storeTier = .free
        }
    }

    private func followStoreAfterPurchase() {
        debugTier = nil
    }

    private func check(_ result: VerificationResult<Transaction>) throws -> Transaction {
        switch result {
        case .unverified(_, let error): throw error
        case .verified(let tx): return tx
        }
    }

    private static let skipTxKey = "halfcam.skipTxIds"
    private static let skipRevokedKey = "halfcam.skipRevokedIds"
    private static let cloudSkipTxKey = "halfcam.cloud.skipTxCounts"
    private static let cloudSkipRevokedKey = "halfcam.cloud.skipRevokedIds"

    private func loadSkipTx() {
        if let data = UserDefaults.standard.data(forKey: Self.skipTxKey),
           let counts = try? JSONDecoder().decode([String: Int].self, from: data) {
            skipTxCounts = counts
        } else if let legacy = UserDefaults.standard.stringArray(forKey: Self.skipTxKey) {
            // Old receipts may have been delivered more than once. Keep one grant per ID.
            skipTxCounts = Dictionary(legacy.map { ($0, 3) }, uniquingKeysWith: { first, _ in first })
        }
        skipRevokedIds = UserDefaults.standard.stringArray(forKey: Self.skipRevokedKey) ?? []
        NSUbiquitousKeyValueStore.default.synchronize()
        mergeCloudSkipTx()
        persistSkipTx()
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                self?.handleSkipTxCloudChange(note)
            }
        }
    }

    private func handleSkipTxCloudChange(_ note: Notification) {
        let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
        if reason == NSUbiquitousKeyValueStoreInitialSyncChange
            || reason == NSUbiquitousKeyValueStoreServerChange {
            skipTxCloudReady = true
        }
        mergeCloudSkipTx()
        persistSkipTx()
    }

    private func mergeCloudSkipTx() {
        let cloud = NSUbiquitousKeyValueStore.default
        var saw = false
        if let data = cloud.data(forKey: Self.cloudSkipTxKey),
           let counts = try? JSONDecoder().decode([String: Int].self, from: data) {
            saw = true
            for (id, count) in counts where skipTxCounts[id] == nil {
                skipTxCounts[id] = count
            }
        }
        if let remote = cloud.array(forKey: Self.cloudSkipRevokedKey) as? [String] {
            saw = true
            skipRevokedIds = Array(Set(skipRevokedIds + remote))
        }
        if saw { skipTxCloudReady = true }
    }

    private func persistSkipTx() {
        if let data = try? JSONEncoder().encode(skipTxCounts) {
            UserDefaults.standard.set(data, forKey: Self.skipTxKey)
            if skipTxCloudReady {
                NSUbiquitousKeyValueStore.default.set(data, forKey: Self.cloudSkipTxKey)
            }
        }
        UserDefaults.standard.set(skipRevokedIds, forKey: Self.skipRevokedKey)
        if skipTxCloudReady {
            NSUbiquitousKeyValueStore.default.set(skipRevokedIds, forKey: Self.cloudSkipRevokedKey)
            NSUbiquitousKeyValueStore.default.synchronize()
        }
    }

    private static let debugKey = "halfcam.debugTier"

    private func loadDebug() {
        guard AppLab.enabled else { return }
        if let raw = UserDefaults.standard.string(forKey: Self.debugKey) {
            debugTier = MembershipTier(rawValue: raw)
        }
    }

    private func persistDebug() {
        guard AppLab.enabled else { return }
        if let debugTier {
            UserDefaults.standard.set(debugTier.rawValue, forKey: Self.debugKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.debugKey)
        }
    }
}

extension Notification.Name {
    static let halfcamSkipCloudRestore = Notification.Name("halfcam.skipCloudRestore")
}
