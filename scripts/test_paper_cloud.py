"""Exercise the production Swift paper ledger with isolated files and an in-memory KVS."""
import json
import shutil
import tempfile
import unittest

import test_release_quality as release


@unittest.skipUnless(shutil.which("swift"), "Swift required")
class PaperCloudTests(unittest.TestCase):
    swift = release.NativeReleaseRegressions.swift

    def run_wallet(self, code):
        store = release.source("Store/Entitlements.swift")
        ledger = store[store.index("struct PaperLedger: Codable"):]
        with tempfile.TemporaryDirectory() as folder:
            ledger = ledger.replace("URL.applicationSupportDirectory",
                                    "URL(fileURLWithPath: " + json.dumps(folder) + ")")
            code = code.replace("URL.applicationSupportDirectory",
                                "URL(fileURLWithPath: " + json.dumps(folder) + ")")
            self.swift("import Foundation\n" + ledger + "\n" + code)

    def test_corrupt_wallet_and_unreadable_writer_are_not_replaced(self):
        self.run_wallet(r"""
        let fm = FileManager.default
        let directory = URL.applicationSupportDirectory
        let identity = directory.appendingPathComponent("StereoPaperWriter")
        let ledger = directory.appendingPathComponent("StereoPapers.json")
        try fm.createDirectory(at: identity, withIntermediateDirectories: false)
        do { _ = try PaperWallet.writerID(); fatalError("invalid writer replaced") } catch {}
        let contents = try fm.contentsOfDirectory(atPath: identity.path)
        precondition(contents.isEmpty)
        let broken = Data("invalid".utf8)
        try broken.write(to: ledger)
        do { _ = try PaperWallet.load(writer: UUID().uuidString); fatalError("corrupt wallet accepted") } catch {}
        let preserved = try Data(contentsOf: ledger)
        precondition(preserved == broken)
        """)

    def test_interrupted_debit_never_spends_a_different_grant(self):
        self.run_wallet(r"""
        let writer = try PaperWallet.writerID()
        var wallet = PaperWallet()
        wallet.select(account: "Alice", writer: writer)
        precondition(wallet.active.apply(id: "71", quantity: 1, revoked: false))
        let target = wallet.active.nextSpend!
        try wallet.save()
        wallet.select(account: "Bob", writer: writer)
        precondition(wallet.active.apply(id: "72", quantity: 1, revoked: false))
        precondition(!wallet.active.settle(grant: target.grant, writer: writer, total: target.total))
        precondition(wallet.active.balance == 5)
        wallet = try PaperWallet.load(writer: writer)
        precondition(wallet.active.settle(grant: target.grant, writer: writer, total: target.total))
        try wallet.save()
        wallet = try PaperWallet.load(writer: writer)
        precondition(wallet.active.settle(grant: target.grant, writer: writer, total: target.total))
        precondition(wallet.active.balance == 4)
        let next = wallet.active.nextSpend!
        _ = wallet.active.apply(id: "71", quantity: 1, revoked: true)
        precondition(wallet.active.apply(id: "73", quantity: 1, revoked: false))
        precondition(wallet.active.settle(grant: next.grant, writer: writer, total: next.total))
        precondition(wallet.active.balance == 5)
        """)

    def test_reopen_committed_index_across_wallet_and_ticket_interruptions(self):
        self.run_wallet(release.source("Models.swift") + """
        func L(_ value: String) -> String { value }
        struct FilmRecipe { let name: String }
        """ + release.source("Performance/PerformanceTrace.swift") + release.source("Performance/LibraryIndexWriter.swift") + """
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let primary = root.appendingPathComponent("store.json")
        let backup = root.appendingPathComponent("store.backup.json")
        let index = LibraryIndexWriter()
        var store = PersistStore(rolls: [], currentRollId: nil, flashOn: false,
                                 soundOn: false, hapticOn: false, hasSeenHint: true)
        func reopen() throws -> PersistStore {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode(PersistStore.self, from: Data(contentsOf: primary))
        }
        precondition(index.submit(store, url: primary, backup: backup).wait() == nil)
        let old = try reopen()
        precondition(old.pendingPaperDebits == nil && old.ticketReceipts == nil)
        let writer = try PaperWallet.writerID()
        var wallet = try PaperWallet.load(writer: writer)
        wallet.select(account: "A", writer: writer)
        precondition(wallet.active.apply(id: "23", quantity: 1, revoked: false))
        try wallet.save()
        let frame = UUID()
        let next = wallet.active.nextSpend!
        store.stereoPrinted = [frame]
        store.pendingPaperDebits = [PaperDebit(grant: next.grant, writer: writer, total: next.total)]
        store.skipPurchased = 3
        store.ticketReceipts = ["25": 3]
        precondition(index.submit(store, url: primary, backup: backup).wait() == nil)
        for _ in 0..<2 {
            let recovered = try reopen()
            precondition(recovered.stereoPrinted == [frame])
            precondition(recovered.ticketReceipts?["25"] == 3 && recovered.skipPurchased == 3)
            let debit = recovered.pendingPaperDebits!.first!
            wallet = try PaperWallet.load(writer: writer)
            precondition(wallet.active.settle(grant: debit.grant, writer: debit.writer, total: debit.total))
            try wallet.save()
            precondition(wallet.active.balance == 4)
        }
        store.skipPurchased = 0
        store.ticketReceipts = ["25": 0]
        store.pendingPaperDebits = nil
        precondition(index.submit(store, url: root, backup: backup).wait() != nil)
        let unmodified = try reopen()
        precondition(unmodified.skipPurchased == 3 && unmodified.ticketReceipts?["25"] == 3)
        precondition(index.submit(store, url: primary, backup: backup).wait() == nil)
        let refunded = try reopen()
        precondition(refunded.skipPurchased == 0 && refunded.ticketReceipts?["25"] == 0)
        precondition(refunded.pendingPaperDebits == nil && refunded.stereoPrinted == [frame])
        """)

    def test_merge_reinstall_out_of_order_and_refunds(self):
        self.run_wallet(r"""
        var a = PaperLedger(), b = PaperLedger(), c = PaperLedger()
        precondition(a.apply(id: "101", quantity: 2, revoked: false))
        let grant = try a.upload(comparedTo: nil)!
        try b.receive([a.key: grant])
        precondition(!b.apply(id: "101", quantity: 2, revoked: false))
        precondition(a.spend() && b.spend() && b.spend())
        let spent = try b.upload(comparedTo: nil)!
        try c.receive([b.key: spent])
        precondition(c.balance == 0 && !c.spend())
        let latest = try a.upload(comparedTo: grant)!
        for _ in 0..<3 {
            try c.receive([a.key: latest, b.key: spent, "unrelated": 1])
            try c.receive([a.key: grant])
            precondition(c.balance == 7)
        }
        let echo = try c.upload(comparedTo: nil)
        precondition(echo == nil)
        precondition(b.apply(id: "102", quantity: 1, revoked: false))
        _ = a.apply(id: "101", quantity: 2, revoked: true)
        let refund = try a.upload(comparedTo: latest)!
        let other = try b.upload(comparedTo: spent)!
        try c.receive([a.key: refund, b.key: other])
        try c.receive([a.key: grant, b.key: spent])
        precondition(c.balance == 5 && !c.apply(id: "101", quantity: 2, revoked: false))
        let original = c
        var d = PaperLedger()
        precondition(d.apply(id: "103", quantity: 1, revoked: false))
        let valid = try d.upload(comparedTo: nil)!
        do {
            try c.receive([d.key: valid, a.key: Data(#"{"grants":{"123":-1},"spent":{}}"#.utf8)])
            fatalError("accepted malformed grant")
        } catch { precondition(c == original) }
        for _ in 0..<5 { precondition(c.spend()) }
        precondition(c.balance == 0 && !c.spend())
        """)

    def test_legacy_zero_partial_offline_backup_and_account_isolation(self):
        self.run_wallet(r"""
        let writer = try PaperWallet.writerID()
        let same = try PaperWallet.writerID()
        precondition(writer == same)
        let data = Data(#"{"remaining":{"101":3,"102":0}}"#.utf8)
        var wallet = try PaperWallet.decode(data, writer: writer)
        precondition(wallet.active.balance == 3 && wallet.active.spend())
        try wallet.save()
        let fresh = UUID().uuidString
        wallet = try PaperWallet.load(writer: fresh)
        wallet.select(account: "", writer: fresh)
        wallet.select(account: "Alice", writer: fresh)
        precondition(wallet.active.balance == 2)
        let upload = try wallet.active.upload(comparedTo: nil)!
        precondition(!String(decoding: upload, as: UTF8.self).contains("Alice"))
        var reinstalled = PaperLedger()
        try reinstalled.receive([wallet.active.key: upload])
        precondition(reinstalled.balance == 2)
        precondition(!reinstalled.apply(id: "102", quantity: 1, revoked: false))
        wallet.select(account: "Bob", writer: fresh)
        precondition(wallet.active.balance == 0)
        precondition(wallet.active.apply(id: "103", quantity: 1, revoked: false))
        wallet.select(account: "", writer: fresh)
        precondition(wallet.active.balance == 0)
        wallet.select(account: "Alice", writer: fresh)
        precondition(wallet.active.balance == 2)
        wallet.select(account: "Bob", writer: fresh)
        precondition(wallet.active.balance == 5)
        do {
            _ = try PaperWallet.decode(Data(#"{"remaining":{"101":-1}}"#.utf8), writer: writer)
            fatalError("invalid legacy balance")
        } catch {}
        """)

    def test_refresh_retries_without_regrant_or_echo(self):
        body = release.method(release.source("Store/Entitlements.swift"), "refreshPaperCloud")
        self.run_wallet("""
        final class FakeCloud {
            var dictionaryRepresentation: [String: Any] = [:]
            var writes = 0, online = false
            func set(_ data: Data, forKey key: String) {
                writes += 1
                dictionaryRepresentation[key] = data
            }
            func data(forKey key: String) -> Data? { dictionaryRepresentation[key] as? Data }
            func synchronize() -> Bool { online }
        }
        final class Store {
            let box = FakeCloud()
            var papers: PaperWallet?, paperWriter: String?, paperAccount: String?
            var paperCloudAvailable = false, paperCloudIssue = false
            func refreshPaperCloud() {
        """ + body.replace("NSUbiquitousKeyValueStore.default", "box") + """
            }
        }
        let store = Store()
        store.refreshPaperCloud()
        precondition(!store.paperCloudAvailable && store.box.writes == 0)
        precondition(store.papers!.active.apply(id: "11", quantity: 1, revoked: false))
        store.paperAccount = "A"
        store.refreshPaperCloud()
        precondition(store.paperCloudIssue && store.box.writes == 1)
        store.box.online = true
        store.refreshPaperCloud()
        precondition(!store.paperCloudIssue && store.box.writes == 1)
        var peer = PaperLedger()
        try peer.receive(store.box.dictionaryRepresentation)
        precondition(peer.spend())
        store.box.dictionaryRepresentation[peer.key] = try peer.upload(comparedTo: nil)!
        store.refreshPaperCloud()
        let saved = try PaperWallet.load(writer: store.paperWriter!)
        precondition(saved.active.balance == 4 && store.box.writes == 1)
        store.box.dictionaryRepresentation[peer.key] = Data()
        store.refreshPaperCloud()
        precondition(store.paperCloudIssue && store.papers!.active.balance == 4)
        """)

    def test_paper_notification_does_not_enable_ticket_writes(self):
        self.run_wallet("""
        func change(_ reason: Int, _ keys: [String]) -> Notification {
            Notification(name: Notification.Name("cloud"), userInfo: [
                NSUbiquitousKeyValueStoreChangeReasonKey: reason,
                NSUbiquitousKeyValueStoreChangedKeysKey: keys
            ])
        }
        let key = PaperLedger().key
        let server = NSUbiquitousKeyValueStoreServerChange
        precondition(PaperLedger.onlyPaperChanged(change(server, [key])))
        precondition(!PaperLedger.onlyPaperChanged(change(server, [key, "tickets"])))
        precondition(!PaperLedger.onlyPaperChanged(change(server, [])))
        precondition(!PaperLedger.onlyPaperChanged(change(NSUbiquitousKeyValueStoreInitialSyncChange, [key])))
        """)

    def test_restore_membership_and_consumable_feedback(self):
        body = release.method(release.source("Store/Entitlements.swift"), "restore")
        self.swift("""
        import Foundation
        enum Tier { case free, yearly, lifetime }
        enum Result: Equatable { case membership(Tier, restored: Bool), balances }
        func L(_ text: String) -> String { text }
        enum AppStore { static func sync() async throws {} }
        struct FakeCloud { func synchronize() {} }
        extension Notification.Name {
            static let halfcamSkipCloudRestore = Notification.Name("mock")
        }
        final class Store {
            var purchasing = false, restoring = false, note = ""
            var storeTier = Tier.free, paperBalance = 0, cloudSheets = 0
            var purchasedTickets: (() -> Int)?
            var result: Result?
            func refreshPaperCloud() { paperBalance = cloudSheets }
            func mergeCloudSkipTx() {}
            func persistSkipTx() {}
            func refreshEntitlements() async {}
            func reconcileSkipTransactions() async {}
            func followStoreAfterPurchase() {}
            func confirm(_ value: Result) { result = value }
            func publish(_ text: String) { note = text }
            func restore() async {
        """ + body.replace("NSUbiquitousKeyValueStore.default", "FakeCloud()") + """
            }
        }
        let store = Store()
        await store.restore()
        precondition(store.note.contains("iCloud") && store.result == nil)
        store.cloudSheets = 3
        await store.restore()
        precondition(store.note.isEmpty && store.result == .balances && store.paperBalance == 3)
        store.result = nil
        store.cloudSheets = 0
        store.purchasedTickets = { 2 }
        await store.restore()
        precondition(store.result == .balances)
        for plan in [Tier.yearly, .lifetime] {
            store.storeTier = plan
            await store.restore()
            precondition(store.result == .membership(plan, restored: true))
            precondition(!store.purchasing && !store.restoring)
        }
        """)
