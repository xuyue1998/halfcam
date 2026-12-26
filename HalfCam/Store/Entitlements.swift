import Foundation
import Observation
import StoreKit

/// StoreKit determines access. This local marker only deduplicates the
/// thank-you screen, including renewals of the same subscription.
struct MembershipAssemblyGrant: Equatable {
    let tier: MembershipTier
    let transactionID: UInt64
    let originalID: UInt64

    private var key: String { "halfcam.assembly.shown.\(tier.rawValue).\(originalID)" }

    func wasShown(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: key)
            || defaults.bool(forKey: "halfcam.redemption.shown.\(transactionID)")
            || defaults.bool(forKey: "halfcam.redemption.shown.\(originalID)")
    }

    func markShown(in defaults: UserDefaults) {
        if !defaults.bool(forKey: key) { defaults.set(true, forKey: key) }
    }
}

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
            case balances
            case paper
        }

        let id = UUID()
        let kind: Kind

        var title: String {
            switch kind {
            case .membership(let tier, let restored):
                return restored ? L("已恢复\(tier.title)") : L("\(tier.title)已开通")
            case .balances: return L("当前加购余额")
            case .paper: return L("立体相纸已到账")
            case .tickets(let count):
                return L("\(count) 张加急券已到账")
            }
        }
    }

    static let shared = Entitlements()
    static let yearlyId = "halfcam.yearly"
    static let lifetimeId = "halfcam.unlock"
    static let paperID = "halfcam.paper.5"
    var paperProduct: Product?
    private var papers: PaperWallet?
    private var paperWriter: String?
    private(set) var paperCloudAvailable = false
    private(set) var paperCloudIssue = false
    var purchasedTickets: (() -> Int)?
    var paperBalance: Int { papers?.active.balance ?? 0 }

    private var paperAccount: String? {
        guard let token = FileManager.default.ubiquityIdentityToken else { return nil }
        return (try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false))?.base64EncodedString()
    }

    func refreshPaperCloud() {
        let account = paperAccount
        paperCloudAvailable = account != nil
        do {
            let writer = try paperWriter ?? PaperWallet.writerID()
            paperWriter = writer
            var next = try papers ?? PaperWallet.load(writer: writer)
            next.select(account: account ?? "", writer: writer)
            if next != papers {
                try next.save()
                papers = next
            }
            guard let account else { paperCloudIssue = false; return }
            let cloud = NSUbiquitousKeyValueStore.default
            try next.active.receive(cloud.dictionaryRepresentation)
            guard paperAccount == account else {
                papers = nil
                paperCloudIssue = true
                return
            }
            if next != papers {
                try next.save()
                papers = next
            }
            let key = next.active.key
            if let data = try next.active.upload(comparedTo: cloud.data(forKey: key)) {
                cloud.set(data, forKey: key)
                paperCloudIssue = !cloud.synchronize()
            } else if paperCloudIssue {
                paperCloudIssue = !cloud.synchronize()
            }
        } catch {
            if papers?.scope != (account ?? "") { papers = nil }
            paperCloudIssue = true
        }
    }

    func buyPaper() async {
        refreshPaperCloud()
        guard tier != .lifetime, papers != nil else { publish(L("商店不可用")); return }
        await buy(paperProduct, membership: false)
    }

    var nextPaperDebit: PaperDebit? {
        guard let ledger = papers?.active, let next = ledger.nextSpend else { return nil }
        return PaperDebit(grant: next.grant, writer: ledger.writer, total: next.total)
    }

    func settlePaper(_ debit: PaperDebit) -> Bool {
        guard var next = papers,
              next.active.settle(grant: debit.grant, writer: debit.writer, total: debit.total) else { return false }
        guard next != papers else { return true }
        do {
            try next.save()
            papers = next
            refreshPaperCloud()
            return true
        } catch {
            publish(L("相纸余额暂时无法保存，请稍后重试。"))
            return false
        }
    }

    private func deliverPaper(_ tx: Transaction) async {
        guard tx.productID == Self.paperID else { return }
        refreshPaperCloud()
        do {
            guard var next = papers else { throw CocoaError(.fileReadUnknown) }
            let added = next.active.apply(id: String(tx.id), quantity: tx.purchasedQuantity, revoked: tx.revocationDate != nil)
            try next.save()
            papers = next
            refreshPaperCloud()
            if tx.revocationDate == nil { resolvePending(tx.productID) }
            if added { confirm(.paper) }
            await tx.finish()
        } catch { publish(L("相纸余额暂时无法保存，请稍后重试。")) }
    }

    static let skipPack3Id = "halfcam.skip.3"
    static let skipProductIds: Set<String> = [skipPack3Id]

    var storeTier: MembershipTier = .free
    private(set) var storefrontCode: String?
    private(set) var firstYearPrice: String?
    var yearlyProduct: Product?
    var lifetimeProduct: Product?
    var skipPack3: Product?
    var purchasing = false
    private(set) var purchasingID: String?
    private(set) var restoring = false
    private(set) var hasYearlySubscription = false
    private(set) var confirmation: Confirmation?
    private(set) var checkedMembership = false
    private var assemblyGrant: MembershipAssemblyGrant?

    var pendingAssembly: MembershipAssemblyGrant? {
        guard let assemblyGrant, tier == assemblyGrant.tier, !purchasing else { return nil }
        return assemblyGrant
    }

    func didPresent(_ grant: MembershipAssemblyGrant) {
        guard assemblyGrant == grant else { return }
        grant.markShown(in: .standard)
        assemblyGrant = nil
    }

    private(set) var note = ""
    enum Notice {
        case failure
        case pending(String)
    }
    private(set) var notice: Notice = .failure
    private(set) var noticeID = UUID()
    var onSkipPackGranted: ((String, Int) -> Bool)?

    // The library commits each balance and receipt together. Repair the
    // legacy defaults cache if the process quit before it was mirrored.
    func restoreTicketReceipts(_ receipts: [String: Int]) {
        guard !receipts.isEmpty else { return }
        var revoked = Set(skipRevokedIds)
        let oldCounts = skipTxCounts
        for (id, count) in receipts {
            if count == 0 {
                revoked.insert(id)
                skipTxCounts.removeValue(forKey: id)
            } else if count > 0, !revoked.contains(id) {
                skipTxCounts[id] = count
            }
        }
        guard oldCounts != skipTxCounts || revoked != Set(skipRevokedIds) else { return }
        skipRevokedIds = Array(revoked)
        persistSkipTx()
    }
    // StoreKit keeps failed deliveries unfinished. Do not import their IDs
    // as historical transactions while the library is locked or unwritable.
    private var deferredSkipIDs = Set<UInt64>()
    private var skipTxCounts: [String: Int] = [:]
    private var skipRevokedIds: [String] = []
    private var pendingProducts: Set<String> = []
    private var skipTxCloudReady = false
    private(set) var refreshing = false
    @ObservationIgnored private var previousRead: Task<Void, Never>?

    func clearNotice() {
        note = ""
    }

    func isPending(_ id: String) -> Bool {
        pendingProducts.contains(id)
    }

    // Ask to Buy requests for different products may resolve out of order.
    @discardableResult
    private func resolvePending(_ id: String) -> Bool {
        guard pendingProducts.remove(id) != nil else { return false }
        if case .pending(let shown) = notice, shown == id { note = "" }
        return true
    }

    private func publish(_ message: String, as kind: Notice = .failure) {
        notice = kind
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
        refreshPaperCloud()
        Task { await listen() }
        Task { await refresh() }
    }

    func refresh() async {
        refreshPaperCloud()
        guard !refreshing else {
            // A grant can land while a previous product request is still running.
            await refreshEntitlements()
            return
        }
        refreshing = true
        defer { refreshing = false }
        storefrontCode = nil
        firstYearPrice = nil
        await refreshEntitlements()
        do {
            var ids: Set<String> = [Self.yearlyId, Self.lifetimeId]
            ids.formUnion(Self.skipProductIds)
            ids.insert(Self.paperID)
            let list = try await Product.products(for: ids)
            storefrontCode = await Storefront.current?.countryCode
            yearlyProduct = list.first { $0.id == Self.yearlyId }
            lifetimeProduct = list.first { $0.id == Self.lifetimeId }
            paperProduct = list.first { $0.id == Self.paperID }
            skipPack3 = list.first { $0.id == Self.skipPack3Id }
            if let sub = yearlyProduct?.subscription,
               let offer = sub.introductoryOffer, offer.paymentMode == .payUpFront,
               offer.period.unit == .year, offer.period.value == 1, offer.periodCount == 1,
               await sub.isEligibleForIntroOffer {
                firstYearPrice = offer.displayPrice
            }
        } catch {
            yearlyProduct = nil
            lifetimeProduct = nil
            paperProduct = nil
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
        NSUbiquitousKeyValueStore.default.synchronize()
        refreshPaperCloud()
        note = ""
        defer {
            restoring = false
            purchasing = false
        }
        do {
            try await AppStore.sync()
            NSUbiquitousKeyValueStore.default.synchronize()
            refreshPaperCloud()
            mergeCloudSkipTx()
            persistSkipTx()
            NotificationCenter.default.post(name: .halfcamSkipCloudRestore, object: nil)
            // A foreground refresh may already be in flight when AppStore.sync returns.
            await refreshEntitlements()
            await reconcileSkipTransactions()
            followStoreAfterPurchase()
            if storeTier == .free {
                if paperBalance > 0 || (purchasedTickets?() ?? 0) > 0 {
                    confirm(.balances)
                } else {
                    publish(L("未找到有效年卡或买断。加购余额通过同一 iCloud 账户另行同步。"))
                }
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
            publish(L("购买待处理，完成后将自动更新。"), as: .pending(product.id))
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
        purchasingID = product.id
        defer { purchasing = false; purchasingID = nil }
        do {
            if membership { UsageAnalytics.shared.record(.purchase_start, yearly: product.id == Self.yearlyId) }
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                guard case .verified(let tx) = verification, tx.productID == product.id else {
                    if membership { UsageAnalytics.shared.record(.purchase_error) }
                    publish(L("暂时无法验证交易，请稍后查看购买记录，避免重复付款。"))
                    return
                }
                if membership { UsageAnalytics.shared.record(.purchase_verified, yearly: product.id == Self.yearlyId) }
                if tx.productID == Self.paperID { await deliverPaper(tx); return }
                guard let granted = applySkip(tx, emitGrant: true) else { return }
                if granted > 0 { confirm(.tickets(granted)) }
                await tx.finish()
                if membership {
                    await refreshEntitlements()
                    completeMembership(tx)
                } else if granted == 0 {
                    publish(L("交易已核对，请查看加急券余额。"))
                }
            case .pending:
                if membership { UsageAnalytics.shared.record(.purchase_pending) }
                note = L("购买待处理，完成后将自动更新。")
                pendingProducts.insert(product.id)
                notice = .pending(product.id)
                noticeID = UUID()
            case .userCancelled:
                if membership { UsageAnalytics.shared.record(.purchase_cancel) }
            @unknown default:
                if membership { UsageAnalytics.shared.record(.purchase_error) }
                publish(L("暂时无法验证交易，请稍后查看购买记录，避免重复付款。"))
            }
        } catch StoreKitError.userCancelled {
            if membership { UsageAnalytics.shared.record(.purchase_cancel) }
            return
        } catch {
            if membership { UsageAnalytics.shared.record(.purchase_error) }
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
                if tx.productID == Self.paperID { await deliverPaper(tx); continue }
                guard let granted = applySkip(tx, emitGrant: true) else { continue }
                if granted > 0 { confirm(.tickets(granted)) }
                await tx.finish()
                await refreshEntitlements()
                if tx.revocationDate == nil, resolvePending(tx.productID),
                   !Self.skipProductIds.contains(tx.productID) {
                    completeMembership(tx)
                }
            }
        }
    }

    private func reconcileSkipTransactions() async {
        // A purchase completed just before a process exit can still be unfinished.
        // Deliver it before importing historical IDs, otherwise it is marked as
        // seen without ever granting its tickets.
        for await result in Transaction.unfinished {
            guard let tx = try? check(result) else { continue }
            if tx.productID == Self.paperID { await deliverPaper(tx); continue }
            guard Self.skipProductIds.contains(tx.productID) else { continue }
            if tx.revocationDate == nil { resolvePending(tx.productID) }
            guard let granted = applySkip(tx, emitGrant: true) else { continue }
            if granted > 0 { confirm(.tickets(granted)) }
            await tx.finish()
        }
        for await result in Transaction.all {
            guard let tx = try? check(result) else { continue }
            // Finished purchases cannot tell us how many sheets were spent.
            if tx.productID == Self.paperID {
                if tx.revocationDate != nil { await deliverPaper(tx) }
                continue
            }
            guard Self.skipProductIds.contains(tx.productID) else { continue }
            guard tx.revocationDate != nil || !deferredSkipIDs.contains(tx.id) else { continue }
            applySkip(tx, emitGrant: false)
        }
    }

    @discardableResult
    private func applySkip(_ tx: Transaction, emitGrant: Bool) -> Int? {
        guard Self.skipProductIds.contains(tx.productID) else { return 0 }
        let id = String(tx.id)
        let count = Self.skipCount(for: tx.productID)
        guard count > 0 else { return 0 }
        let result = tx.revocationDate != nil
            ? revokeSkip(id)
            : grantSkip(id, count: count, emit: emitGrant)
        guard let result else {
            deferredSkipIDs.insert(tx.id)
            publish(L("记录保存失败，请检查存储空间"))
            return nil
        }
        deferredSkipIDs.remove(tx.id)
        return result
    }

    private func grantSkip(_ id: String, count: Int, emit: Bool) -> Int? {
        if skipRevokedIds.contains(id) || skipTxCounts[id] != nil { return 0 }
        if emit, onSkipPackGranted?(id, count) != true { return nil }
        skipTxCounts[id] = count
        persistSkipTx()
        return emit ? count : 0
    }

    private func revokeSkip(_ id: String) -> Int? {
        if skipRevokedIds.contains(id) { return 0 }
        if let granted = skipTxCounts[id], onSkipPackGranted?(id, -granted) != true { return nil }
        skipRevokedIds.append(id)
        skipTxCounts.removeValue(forKey: id)
        persistSkipTx()
        return 0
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
        var lifetime: MembershipAssemblyGrant?
        var yearly: MembershipAssemblyGrant?
        for await result in Transaction.currentEntitlements {
            guard let tx = try? check(result), tx.revocationDate == nil, !tx.isUpgraded else { continue }
            if tx.productID == Self.lifetimeId {
                lifetime = .init(tier: .lifetime, transactionID: tx.id, originalID: tx.originalID)
            } else if tx.productID == Self.yearlyId {
                yearly = .init(tier: .yearly, transactionID: tx.id, originalID: tx.originalID)
            }
        }
        hasYearlySubscription = yearly != nil
        let effective = lifetime ?? yearly
        storeTier = effective?.tier ?? .free
        // Migrate the old per-transaction code marker before the next renewal.
        if let effective, effective.wasShown(in: .standard) {
            effective.markShown(in: .standard)
            assemblyGrant = nil
        } else {
            assemblyGrant = effective
        }
        checkedMembership = true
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
        if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
            paperCloudIssue = true
            return
        }
        refreshPaperCloud()
        guard !PaperLedger.onlyPaperChanged(note) else { return }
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

// Each installation writes one KVS key. Merge purchase ceilings by minimum
// (a refund is zero), and cumulative spends by maximum per writer, never by time.
struct PaperLedger: Codable, Equatable {
    static let prefix = "halfcam.paper.v1."
    // A paper delivery is not evidence that the ticket ledger finished its initial download.
    static func onlyPaperChanged(_ note: Notification) -> Bool {
        guard note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int == NSUbiquitousKeyValueStoreServerChange,
              let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String],
              !keys.isEmpty else { return false }
        return keys.allSatisfy { $0.hasPrefix(prefix) }
    }

    struct Part: Codable, Equatable {
        var grants: [String: Int] = [:]
        var spent: [String: Int] = [:]

        var valid: Bool {
            grants.allSatisfy { UInt64($0.key) != nil && (0...50000).contains($0.value) }
                && spent.allSatisfy { UInt64($0.key) != nil && (0...50000).contains($0.value) }
        }

        mutating func merge(_ other: Part) {
            grants.merge(other.grants, uniquingKeysWith: min)
            spent.merge(other.spent, uniquingKeysWith: max)
        }
    }

    private var parts: [String: Part] = [:]
    var writer = UUID().uuidString
    var own: Part { parts[writer] ?? Part() }
    var key: String { Self.prefix + writer }
    var valid: Bool { parts.allSatisfy { UUID(uuidString: $0.key) != nil && $0.value.valid } }

    private var available: [String: Int] {
        var grants = [String: Int]()
        for part in parts.values { grants.merge(part.grants, uniquingKeysWith: min) }
        for part in parts.values {
            for (id, count) in part.spent where grants[id] != nil {
                grants[id] = max(0, grants[id, default: 0] - count)
            }
        }
        return grants
    }

    var balance: Int { available.values.reduce(0, +) }

    mutating func apply(id: String, quantity: Int, revoked: Bool) -> Bool {
        guard UInt64(id) != nil else { return false }
        if revoked {
            parts[writer, default: Part()].grants[id] = 0
            return false
        }
        guard available[id] == nil, (1...10000).contains(quantity) else { return false }
        parts[writer, default: Part()].grants[id] = 5 * quantity
        return true
    }

    var nextSpend: (grant: String, total: Int)? {
        guard let id = available.filter({ $0.value > 0 }).keys.min() else { return nil }
        return (id, own.spent[id, default: 0] + 1)
    }

    // Never substitute a different purchase after an account change or refund.
    mutating func settle(grant: String, writer source: String, total: Int) -> Bool {
        guard let remaining = available[grant], (1...50000).contains(total) else { return false }
        let recorded = parts[source]?.spent[grant] ?? 0
        if recorded >= total || remaining == 0 { return true }
        guard source == writer, total == recorded + 1 else { return false }
        parts[writer, default: Part()].spent[grant] = total
        return true
    }

    mutating func spend() -> Bool {
        guard let next = nextSpend else { return false }
        return settle(grant: next.grant, writer: writer, total: next.total)
    }

    mutating func merge(_ part: Part, from source: String) {
        parts[source, default: Part()].merge(part)
    }

    // Decode the whole incoming batch before accepting any of it. A spend
    // can arrive before its grant, and must survive until that grant arrives.
    mutating func receive(_ values: [String: Any]) throws {
        var next = self
        for (key, raw) in values where key.hasPrefix(Self.prefix) {
            let source = String(key.dropFirst(Self.prefix.count))
            guard UUID(uuidString: source)?.uuidString == source, let data = raw as? Data,
                  let part = try? JSONDecoder().decode(Part.self, from: data), part.valid
            else { throw CocoaError(.fileReadCorruptFile) }
            next.merge(part, from: source)
        }
        self = next
    }

    func upload(comparedTo previous: Data?) throws -> Data? {
        let part = own
        guard part != Part(), part.valid else { return nil }
        if let previous, try JSONDecoder().decode(Part.self, from: previous) == part { return nil }
        return try JSONEncoder().encode(part)
    }
}

// The account binding and the peer cache never leave this device through KVS.
// A new installation gets a distinct writer even after restoring a device backup.
struct PaperWallet: Codable, Equatable {
    private var accounts: [String: PaperLedger] = [:]
    private(set) var scope = ""
    var active: PaperLedger {
        get { accounts[scope] ?? PaperLedger() }
        set { accounts[scope] = newValue }
    }

    mutating func select(account: String, writer: String) {
        if !account.isEmpty, let local = accounts.removeValue(forKey: "") {
            var target = accounts[account] ?? PaperLedger()
            target.merge(local.own, from: writer)
            accounts[account] = target
        }
        scope = account
        // Keep an unbound wallet together until its first sign-in, even
        // when the installation ID changed during a device backup restore.
        if !account.isEmpty || accounts[""] == nil { active.writer = writer }
    }

    private static var file: URL { URL.applicationSupportDirectory.appendingPathComponent("StereoPapers.json") }

    static func writerID() throws -> String {
        let directory = URL.applicationSupportDirectory
        var url = directory.appendingPathComponent("StereoPaperWriter")
        do {
            let id = try String(contentsOf: url, encoding: .utf8)
            guard UUID(uuidString: id)?.uuidString == id else { throw CocoaError(.fileReadCorruptFile) }
            return id
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID().uuidString
            try Data(id.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            return id
        }
    }

    static func decode(_ data: Data, writer: String) throws -> Self {
        struct Legacy: Decodable { let remaining: [String: Int] }
        if let current = try? JSONDecoder().decode(Self.self, from: data) {
            guard current.accounts.values.allSatisfy(\.valid) else { throw CocoaError(.fileReadCorruptFile) }
            return current
        }
        // Old versions knew only each transaction's remaining quantity. Import
        // that exact ceiling, including zero, rather than replaying the purchase.
        let old = try JSONDecoder().decode(Legacy.self, from: data)
        let part = PaperLedger.Part(grants: old.remaining)
        guard part.valid else { throw CocoaError(.fileReadCorruptFile) }
        var result = Self()
        result.active.writer = writer
        result.active.merge(part, from: writer)
        return result
    }

    static func load(writer: String) throws -> Self {
        do { return try decode(Data(contentsOf: file), writer: writer) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return Self() }
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
