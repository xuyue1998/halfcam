"""Exercise the actual ticket journal on isolated, reorderable KVS snapshots."""
import unittest
import test_release_quality
from test_release_quality import source


def journal_source():
    models = source("Models.swift")
    return "import Foundation\n" + models[models.index("struct SkipCloudLedger:"):models.index("// One unit of wear")]


class TicketSyncTests(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_overlapping_devices_legacy_refunds_and_reload(self):
        self.swift(journal_source() + """
        let old = SkipCloudLedger(skipPurchased: 3, skipGranted: 0, skipGrantQuota: 1,
            loadMonthStamp: "2026-12", updatedAt: 100, ticketReceipts: ["1":3])
        let month = old.loadMonthStamp
        func send(_ device: TicketJournal) throws -> [String:Any] {
            [device.key: try JSONEncoder().encode(device.own)]
        }
        func reopen(_ device: TicketJournal) throws -> TicketJournal {
            try JSONDecoder().decode(TicketJournal.self, from: JSONEncoder().encode(device))
        }
        for time in [0.0, 1.0] {
            var journal = TicketJournal()
            journal.importLegacy(SkipCloudLedger(skipPurchased:4, skipGranted:0,
                skipGrantQuota:1, loadMonthStamp:month, updatedAt:time))
            journal.importLegacy(old)
            precondition(journal.balance(month:month).skipPurchased == (time == 0 ? 4 : 3))
        }
        for serial in [true,false] {
            var a = TicketJournal(), b = TicketJournal()
            a.importLegacy(old); b.importLegacy(old)
            let prior = try send(a)
            a.record(3,transaction:"2")
            if serial { b.receive(try send(a)) }
            b.spend(roll: UUID(),free:false,month:month)
            a.receive(try send(b)); b.receive(try send(a))
            b.receive(prior); b.receive(try send(a))
            b = try reopen(b)
            for device in [a,b] {
                let result = device.balance(month:month)
                precondition(result.skipPurchased == 5 && result.skipGranted == 0)
                precondition(result.ticketReceipts == ["1":3,"2":3])
            }
            a.spend(roll: UUID(),free:false,month:month)
            b.spend(roll: UUID(),free:false,month:month)
            a.receive(try send(b)); b.receive(try send(a))
            precondition(a.balance(month:month).skipPurchased == 3)
            a.record(-3,transaction:"2"); b.record(-3,transaction:"2")
            a.receive(try send(b)); b.receive(try send(a))
            precondition(b.balance(month:month).skipPurchased == 0)
            a.record(-3,transaction:"1"); a.record(3,transaction:"3")
            b.receive(try send(a))
            precondition(b.balance(month:month).skipPurchased == 3)
            a.grant(month:month, quota: 3); b.grant(month:month, quota:3)
            a.spend(roll:UUID(),free:true,month:month)
            b.spend(roll:UUID(),free:true,month:month)
            a.receive(try send(b))
            precondition(a.balance(month:month).skipGranted == 0)
            let next = "2027-01"
            b.grant(month:next,quota:3)
            a.receive(try send(b))
            precondition(a.balance(month:next).skipGranted == 3)
            var fresh = TicketJournal()
            fresh.receive(try send(b)); fresh.receive(try send(a))
            precondition(fresh.balance(month:next) == a.balance(month:next))
        }
        var a = TicketJournal(), b = TicketJournal()
        a.record(3,transaction:"4"); b.record(3,transaction:"4")
        a.receive(try send(b))
        precondition(a.balance(month:month).skipPurchased == 3)
        b.record(-3,transaction:"4"); a.receive(try send(b))
        precondition(a.balance(month:month).skipPurchased == 0)
        """)

    def test_production_cloud_roundtrip_purchase_spend_and_reverse_delivery(self):
        app = source("AppModel.swift")
        def function(name):
            start = app.index("func " + name + "(")
            return app[start:app.index("{", start)+1] + test_release_quality.block(app, "func " + name + "(") + "}\n"
        methods = "".join(function(name) for name in (
            "addSkipTickets", "applySkipTicket", "pushSkipCloud", "pullSkipCloud", "mergeSkipLedger"))
        self.swift(journal_source() + """
        final class NSUbiquitousKeyValueStore {
            static let `default` = NSUbiquitousKeyValueStore()
            var dictionaryRepresentation = [String: Any]()
            func synchronize() {}
            func data(forKey key: String) -> Data? { dictionaryRepresentation[key] as? Data }
            func set(_ data: Data, forKey key: String) { dictionaryRepresentation[key] = data }
        }
        enum AppConst { static func monthStamp() -> String { "2026-12" } }
        struct Roll {
            enum State { case waiting }
            let id = UUID(), state = State.waiting, isTutorial = false
            var developReadyAt: Date? = Date().addingTimeInterval(3600)
            var expressSeconds: Int?
        }
        struct Run { var error: String? }
        enum DevelopNotify { static func cancel(rollId: UUID) {} }
        enum DevelopLive { static func sync(rolls: [Roll]) async {} }
        enum UsageAnalytics {
            case express_used
            static let shared = UsageAnalytics.express_used
            func record(_ event: UsageAnalytics) {}
        }
        final class Device {
            static let cloudSkipLedgerKey = "legacy"
            var ticketJournal = TicketJournal()
            var ticketReceipts = [String:Int]()
            var skipPurchased = 0, skipGranted = 0, skipGrantQuota = 0
            var loadMonthStamp = AppConst.monthStamp()
            var persistenceReadFailed = false, lastPersistenceFailed = false
            var rolls = [Roll()], developRuns = [UUID:Run]()
            var skipTickets: Int { skipGranted + skipPurchased }
            enum ExpressResult { case applied, expired, unavailable, saveFailed }
            var membership: Device { self }
            func restoreTicketReceipts(_ ids: [String:Int]) {}
            func resetMonthlyUsageIfNeeded(_ month: String) {}
            func persistNow() {}
            func persist(synchronous: Bool) {}
            METHODS
        }
        let cloud = NSUbiquitousKeyValueStore.default
        let old = SkipCloudLedger(skipPurchased: 3, skipGranted: 0, skipGrantQuota: 1,
            loadMonthStamp: AppConst.monthStamp(), updatedAt: 10, ticketReceipts: ["1": 3])
        for order in ["serial", "purchase-first", "spend-first"] {
            cloud.dictionaryRepresentation = ["legacy": try JSONEncoder().encode(old)]
            let a = Device(), b = Device()
            a.pullSkipCloud(); b.pullSkipCloud()
            if order == "spend-first" { precondition(b.applySkipTicket(b.rolls[0].id) == .applied) }
            precondition(a.addSkipTickets(3, transaction: "2"))
            if order == "serial" { b.pullSkipCloud() }
            if order != "spend-first" { precondition(b.applySkipTicket(b.rolls[0].id) == .applied) }
            a.pullSkipCloud(); b.pullSkipCloud()
            let fresh = Device()
            fresh.pullSkipCloud()
            for d in [a,b,fresh] {
                precondition(d.addSkipTickets(3,transaction:"2"))
                precondition(d.skipPurchased == 5 && d.skipGranted == 0)
            }
            precondition(a.addSkipTickets(-3,transaction:"2"))
            b.pullSkipCloud(); fresh.pullSkipCloud()
            precondition(b.skipPurchased == 2 && fresh.skipPurchased == 2)
        }
        """.replace("METHODS", methods))
