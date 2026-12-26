"""Test the production stereo accounting gates with a fallible Photos writer."""
import unittest

import test_release_quality
from test_release_quality import block, method, source


class StereoChecks(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_focus_from_strip_and_enlarged_view(self):
        code = """
        import Foundation
        import CoreGraphics
        struct Settings { var focus = CGPoint.zero }
        struct Haptics { static let shared = Haptics(); func focus() {} }
        class Preview {
            var zoomSlot: Int? = 1
            var settings = Settings()
            var focused = false, focusToken = 0, requests = 0
            func refresh() { requests += 1 }
            func focus(_ point: CGPoint, in box: CGRect) { FOCUS }
        }
        for box in [CGRect(x: 0, y: 0, width: 240, height: 320),
                    CGRect(x: 196, y: 30, width: 90, height: 120)] {
            let view = Preview()
            view.focus(CGPoint(x: box.minX - 1, y: box.midY), in: box)
            assert(view.requests == 0 && view.zoomSlot == 1)
            view.focus(CGPoint(x: box.minX + box.width / 4, y: box.minY + box.height * 0.75), in: box)
            assert(view.settings.focus == CGPoint(x: 0.25, y: 0.75))
            assert(view.zoomSlot == nil && view.focused && view.focusToken == 1 && view.requests == 1)
        }
        print("focus passed")
        """.replace("FOCUS", block(source("Album/StereoPrinter.swift"), "private func focus("))
        self.assertIn("focus passed", self.swift(code))

    def test_print_policy(self):
        app = source("AppModel.swift")
        code = """
        import Foundation
        enum MembershipTier { case free, yearly, lifetime }
        enum AppConst {
            static func paperLimit(_ tier: MembershipTier) -> Int? { LIMIT }
        }
        enum StereoFormat { case live, video, gif, strip }
        struct StereoSettings { SETTINGS }
        enum StereoError: Error { case image, write }
        struct Roll {}
        struct Frame { let id = UUID() }
        struct StereoDepth { var fails = false }
        struct FilmEdgeMarks { init(roll: Roll, frames: [Frame]) {} }
        final class UsageAnalytics {
            enum Event { case stereo_saved }
            static let shared = UsageAnalytics()
            var saves = 0
            func record(_ event: Event) { saves += 1 }
        }
        enum StereoExport {
            static func save(source: URL, depth: StereoDepth, settings: StereoSettings,
                             marks: FilmEdgeMarks) async throws {
                if depth.fails { throw StereoError.write }
            }
        }
        LEDGER
        struct PaperDebit: Codable, Equatable { DEBIT }
        var walletWritable = true
        extension PaperLedger {
            var paperBalance: Int { balance }
            var nextPaperDebit: PaperDebit? {
                nextSpend.map { PaperDebit(grant: $0.grant, writer: writer, total: $0.total) }
            }
            mutating func settlePaper(_ debit: PaperDebit) -> Bool {
                walletWritable && settle(grant: debit.grant, writer: debit.writer, total: debit.total)
            }
        }
        final class Model {
            var tier: MembershipTier = .free
            var exportBusy = false, persistenceReadFailed = false, waitingForFirstUnlock = false
            var stereoUsed = 0, stereoPrinted = Set<UUID>(), persisted = 0, lastPersistenceFailed = false
            var membership = PaperLedger()
            var pendingPaperDebits: [PaperDebit] = []
            func retryPaperDebits() { RETRY }
            func persist(synchronous: Bool) {}
            var paperLeft: Int? { LEFT }
            var paperDebitPending: Bool { PENDING }
            func rolloverMonth() {}
            func persistNow() { persisted += 1 }
            func exportJPEGURL(roll: Roll, frame: Frame) -> URL? { URL(fileURLWithPath: "/sample.jpg") }
            func printStereo(roll: Roll, frame: Frame, depth: StereoDepth, settings: StereoSettings) async throws { SAVE }
        }
        let m = Model(), a = Frame(), b = Frame(), c = Frame()
        func attempt(_ f: Frame, _ ok: Bool, _ settings: StereoSettings = .init(), fail: Bool = false) async {
            let count = UsageAnalytics.shared.saves
            do {
                try await m.printStereo(roll: Roll(), frame: f, depth: .init(fails: fail), settings: settings)
                assert(ok)
            } catch { assert(!ok) }
            assert(UsageAnalytics.shared.saves == count + (ok ? 1 : 0))
            assert(!m.exportBusy)
        }
        await attempt(a, false, fail: true)
        await attempt(a, false, .init(strength: 0))
        await attempt(a, false, .init(speed: 2))
        assert(StereoSettings.Border.papers == [.paper, .lenticular, .cyanotype])
        assert(StereoSettings.Border.selectable == [.none, .negative, .paper, .lenticular, .cyanotype])
        for style in StereoSettings.Border.papers {
            await attempt(a, false, .init(border: style))
        }
        await attempt(a, false, .init(format: .live))
        assert(m.paperLeft == 2 && m.persisted == 0)
        await attempt(a, true, .init(border: .negative))
        await attempt(a, true)
        await attempt(b, true, .init(format: .strip))
        await attempt(c, false)
        await attempt(a, true, .init(format: .gif))
        assert(m.paperLeft == 0 && m.persisted == 2)
        assert(m.membership.apply(id: "1", quantity: 1, revoked: false))
        assert(!m.membership.apply(id: "1", quantity: 1, revoked: false))
        assert(m.paperLeft == 5)
        let d = Frame()
        await attempt(d, false, fail: true)
        await attempt(d, false, .init(format: .live))
        assert(m.paperLeft == 5)
        m.lastPersistenceFailed = true
        await attempt(d, true)
        assert(m.paperLeft == 5 && !m.stereoPrinted.contains(d.id))
        m.lastPersistenceFailed = false
        walletWritable = false
        await attempt(d, true)
        let journal = try! JSONEncoder().encode(m.pendingPaperDebits)
        assert(m.pendingPaperDebits.count == 1 && m.membership.balance == 5 && m.paperDebitPending)
        await attempt(Frame(), false)
        walletWritable = true
        m.retryPaperDebits()
        assert(m.membership.balance == 4 && m.pendingPaperDebits.isEmpty && !m.paperDebitPending)
        // Reopen after the wallet commit but before journal cleanup.
        m.pendingPaperDebits = try! JSONDecoder().decode([PaperDebit].self, from: journal)
        m.retryPaperDebits()
        assert(m.membership.balance == 4 && m.pendingPaperDebits.isEmpty && !m.paperDebitPending)
        await attempt(d, true)
        assert(m.paperLeft == 4 && m.stereoUsed == 2)
        m.stereoUsed = 0
        assert(m.paperLeft == 6)
        await attempt(Frame(), true)
        await attempt(Frame(), true)
        assert(m.membership.balance == 4)
        assert(!m.membership.apply(id: "1", quantity: 1, revoked: true))
        assert(!m.membership.apply(id: "1", quantity: 1, revoked: false))
        assert(m.paperLeft == 0)
        m.tier = .yearly
        assert(m.paperLeft == 28)
        await attempt(c, true, .init(border: .cyanotype, format: .live))
        for style in StereoSettings.Border.papers {
            await attempt(c, true, .init(border: style))
        }
        for _ in 0..<27 { await attempt(Frame(), true) }
        await attempt(Frame(), false)
        m.tier = .lifetime
        assert(m.paperLeft == nil)
        await attempt(Frame(), true)
        print("stereo passed")
        """.replace("LEDGER", "struct PaperLedger: Codable {" + block(source("Store/Entitlements.swift"), "struct PaperLedger:") + "}").replace("LIMIT", method(source("Models.swift"), "paperLimit")).replace(
            "SETTINGS", block(source("Album/StereoExport.swift"), "struct StereoSettings:")).replace(
            "LEFT", block(app, "var paperLeft:")).replace("SAVE", method(app, "printStereo")).replace(
            "DEBIT", block(source("Models.swift"), "struct PaperDebit:")).replace(
            "RETRY", method(app, "retryPaperDebits")).replace("PENDING", block(app, "var paperDebitPending:"))
        self.assertIn("stereo passed", self.swift(code))

    def test_offer_independent_of_roll_allowance(self):
        code = """
        enum MembershipTier { case free, yearly, lifetime }
        enum AppConst {
            static let capacities = [12,24,36,54,72]
            static func monthlyLimit(_ tier: MembershipTier) -> Int? { LIMIT }
            static func allowedCapacities(_ tier: MembershipTier) -> [Int] { LENGTHS }
        }
        struct MembershipOffer { OFFER }
        assert(MembershipOffer(current: .free, requested: nil, used: 10, stereo: true).plans == [.yearly, .lifetime])
        assert(MembershipOffer(current: .yearly, requested: nil, used: 0, stereo: true).plans == [.lifetime])
        print("offer passed")
        """.replace("LIMIT", method(source("Models.swift"), "monthlyLimit")).replace(
            "LENGTHS", method(source("Models.swift"), "allowedCapacities")).replace(
            "OFFER", block(source("Store/PaywallView.swift"), "struct MembershipOffer "))
        self.assertIn("offer passed", self.swift(code))

    def test_stereo_motion_and_depth_edges(self):
        code = """
        import Foundation
        import CoreGraphics
        struct StereoDepth {
            let width: Int, height: Int
            let pixels: [Float]
            let baseline: Float
            func motion(focus: CGPoint, strength: Int) -> (pivot: Float, span: Float, curve: Float) { MOTION }
            static func disparity(_ z: Float, pivot: Float, curve: Float) -> Float { DISPARITY }
            static func refine(_ values: [Float], width w: Int, height h: Int, image: CGImage) throws -> [Float] { REFINE }
        }
        let size = 60, mid = CGPoint(x: 0.5, y: 0.5)
        var pixels = (0..<3600).map { Float($0 % size < 30 ? 0 : 1) }
        let center = 30 * size + 30
        let layers = StereoDepth(width: size, height: size, pixels: pixels, baseline: 0.0432)
        let m = layers.motion(focus: mid, strength: 1)
        assert(m.pivot == 1 && layers.motion(focus: .zero, strength: 1).pivot == 0)
        assert(layers.motion(focus: CGPoint(x: 1, y: 1), strength: 1).pivot == 1)
        for pivot: Float in [0, 0.37, 0.8, 1] {
            let z = (0...1000).map { StereoDepth.disparity(Float($0) / 1000, pivot: pivot, curve: m.curve) }
            assert(z.first! >= 0 && z.last! <= 1)
            assert(zip(z, z.dropFirst()).allSatisfy { $0 < $1 })
            assert(StereoDepth.disparity(pivot, pivot: pivot, curve: m.curve) == pivot)
        }
        let subtle = StereoDepth.disparity(0.51, pivot: 0.5, curve: 0)
        assert(subtle > 0.506 && subtle < 0.509)
        assert(StereoDepth.disparity(0.55, pivot: 0.5, curve: 0) == 0.55)
        let strong = layers.motion(focus: mid, strength: 2)
        assert(strong.span < 0.05)
        assert(strong.span / (1 + strong.curve) > m.span / (1 + m.curve))
        assert(StereoDepth.disparity(0.8, pivot: 0.5, curve: 0) == 0.8)
        assert(m.span / (1 + m.curve) <= 0.01601)
        assert(m.span / (1 + 0.1 * m.curve) > 0.03)
        assert(layers.motion(focus: mid, strength: 0).span < m.span)
        assert(layers.motion(focus: mid, strength: 2).span > m.span)
        pixels[center + 10] = 0
        let noisy = StereoDepth(width: size, height: size, pixels: pixels, baseline: 0.02)
        assert(noisy.motion(focus: CGPoint(x: 0.69, y: 0.5), strength: 1).pivot == 1)
        let flat = StereoDepth(width: size, height: size, pixels: pixels, baseline: 0)
        assert(flat.motion(focus: mid, strength: 1).span == 0)
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 30, y: 0, width: 30, height: 60))
        pixels[center] = 0.6
        pixels[center - 1] = 0.4
        let refined = try StereoDepth.refine(pixels, width: size, height: size, image: ctx.makeImage()!)
        assert(refined[center] > 0.85 && refined[center - 1] < 0.15)
        assert(refined[center + 15] == 1 && refined[center - 15] == 0)
        print("motion passed")
        """
        depth = source("Album/StereoDepth.swift")
        code = code.replace("MOTION", block(depth, "func motion(")).replace("REFINE", block(depth, "static func refine("))
        code = code.replace("DISPARITY", block(depth, "static func disparity("))
        self.assertIn("motion passed", self.swift(code))
