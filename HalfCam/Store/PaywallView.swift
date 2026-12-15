import StoreKit
import SwiftUI
import UIKit

struct MembershipOffer {
    let current: MembershipTier
    let requested: Int?
    let used: Int

    var plans: [MembershipTier] {
        guard current != .lifetime else { return [] }
        return [MembershipTier.yearly, .lifetime].filter { tier in
            guard tier != current else { return false }
            if let limit = AppConst.monthlyLimit(tier), used >= limit { return false }
            if let requested, !AppConst.allowedCapacities(tier).contains(requested) { return false }
            return true
        }
    }

    func remaining(_ tier: MembershipTier) -> Int? {
        AppConst.monthlyLimit(tier).map { max(0, $0 - used) }
    }
}

struct PaywallView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: MembershipTier?
    @State private var receipt: Entitlements.Confirmation?
    var onReturn: ((Int?) -> Void)? = nil

    private var store: Entitlements { model.membership }
    private var offer: MembershipOffer {
        MembershipOffer(current: store.tier, requested: model.requestedCapacity, used: model.loadsThisMonth)
    }
    private var pick: MembershipTier {
        if let selection, offer.plans.contains(selection) { return selection }
        return offer.plans.first ?? store.tier
    }
    private var productID: String {
        pick == .yearly ? Entitlements.yearlyId : Entitlements.lifetimeId
    }
    private var frames: Int {
        if let requested = offer.requested, !model.canUseCapacity(requested) { return requested }
        return AppConst.allowedCapacities(pick).max() ?? AppConst.capacity
    }
    private var hasSubscription: Bool { store.hasYearlySubscription || store.tier == .yearly }

    var body: some View {
        VStack(spacing: 0) {
            HatchBar(title: L("会员"), close: close) {
                EntitlementMark(title: store.tier.title, paid: store.tier != .free)
            }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 15) {
                    MembershipFilmStrip()
                    if let receipt {
                        confirmation(receipt)
                    } else {
                        introduction
                        if !offer.plans.isEmpty {
                            VStack(spacing: 10) {
                                ForEach(offer.plans) { planCard($0) }
                            }
                            .disabled(store.purchasing)
                        }
                    }
                    if hasSubscription {
                        subscriptionManagement
                    }
                    ticketTerms
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(receipt?.id)
            .scrollBounceBehavior(.basedOnSize)
            footer
        }
        .background(HalfColor.cavity.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .accessibilityAddTraits(.isModal)
        .task { await store.refresh() }
        .onChange(of: store.confirmation?.id) { _, _ in
            guard let result = store.confirmation,
                  case .membership(let tier, _) = result.kind, tier == store.tier else { return }
            model.syncSkipGrant()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { receipt = result }
        }
        .onChange(of: store.tier) { _, tier in
            if case .membership(let previous, _) = receipt?.kind, tier != previous { receipt = nil }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(headline)
                .font(.system(.title3, design: .serif, weight: .semibold))
                .foregroundStyle(HalfColor.paper)
            if store.tier == .lifetime {
                Text(benefits(.lifetime))
                Text(balance)
            } else {
                Text(contextLine)
                Text(store.tier.title + " · " + benefits(store.tier))
                    .font(.footnote)
                    .foregroundStyle(HalfColor.fog)
            }
        }
        .font(.subheadline)
        .foregroundStyle(HalfColor.ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headline: String {
        if store.tier == .lifetime { return L("已解锁不限装卷") }
        if model.quotaExhausted { return L("本月卷已用尽") }
        return L("一卷 \(frames) 格，留下 \(frames / 2) 张对页")
    }

    private var contextLine: String {
        if model.quotaExhausted {
            if let count = offer.remaining(pick) { return L("升级后，本月还可装 \(count) 卷。") }
            return L("买断后，今天就能继续装卷，以后每月都不限卷。")
        }
        if let requested = offer.requested, !model.canUseCapacity(requested) {
            return L("升级后，回到装卷页继续用 \(requested) 格拍摄。")
        }
        return pick == .yearly ? L("从出发到回家，用一卷拍完周末。") : L("不用每月数着卷拍，想拍就装下一卷。")
    }

    private func benefits(_ tier: MembershipTier) -> String {
        let month = AppConst.monthlyLimit(tier).map { L("一个月 \($0) 卷") } ?? L("不限卷")
        let cap = AppConst.allowedCapacities(tier).max() ?? 12
        return [month, L("一卷最多 \(cap) 格"), L("每月赠 \(AppConst.monthlySkipGrant(tier)) 张加急券")]
            .joined(separator: " · ")
    }

    private func product(_ tier: MembershipTier) -> Product? {
        tier == .yearly ? store.yearlyProduct : store.lifetimeProduct
    }

    private func price(_ tier: MembershipTier) -> String {
        guard let item = product(tier) else { return store.refreshing ? L("正在获取价格") : L("暂无价格") }
        return tier == .yearly ? L("\(item.displayPrice) / 年") : L("\(item.displayPrice) · 一次付清")
    }

    private func planCard(_ tier: MembershipTier) -> some View {
        let selected = tier == pick
        let plate = RoundedRectangle(cornerRadius: HalfRadius.plate, style: .continuous)
        return Button {
            guard !selected else { return }
            selection = tier
            store.clearNotice()
            Haptics.shared.detent()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    Circle()
                        .fill(selected ? HalfChrome.enamelFill : RadialGradient(colors: [.black, HalfColor.tray], center: .center, startRadius: 0, endRadius: 7))
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(HalfChrome.chromeFill, lineWidth: 1.5))
                        .accessibilityHidden(true)
                    Text(tier.title)
                        .font(HalfType.serif(16))
                        .foregroundStyle(selected ? HalfColor.paper : HalfColor.ink)
                    Spacer(minLength: 2)
                    Text(price(tier))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(selected ? HalfColor.paper : HalfColor.ink)
                        .multilineTextAlignment(.trailing)
                }
                Text(benefits(tier))
                    .font(.footnote)
                    .foregroundStyle(Color(white: selected ? 0.89 : 0.72))
                    .fixedSize(horizontal: false, vertical: true)
                Text(tier == .yearly ? L("可选 24 格和 36 格，少换几次卷") : L("可选 54 格和 72 格，适合长途旅行"))
                    .font(.footnote)
                    .foregroundStyle(selected ? HalfColor.brassInk : Color(white: 0.65))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(plate.fill(selected ? HalfChrome.hatchFill : HalfChrome.hatchFillQuiet))
            .overlay(plate.stroke(selected ? HalfColor.brass : HalfColor.strokeDim, lineWidth: selected ? 1.2 : 0.8))
            .metalHighlight(plate, opacity: selected ? 0.44 : 0.20)
            .contentShape(plate)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("membership.\(tier.rawValue)")
    }

    private var balance: String {
        let rolls = offer.remaining(store.tier).map { L("本月还可装 \($0) 卷") } ?? L("不限卷")
        return rolls + " · " + L("可用加急券 \(model.skipTickets) 张")
    }

    private func confirmation(_ result: Entitlements.Confirmation) -> some View {
        VStack(spacing: 12) {
            BrassPlate { Text("HALF CAM") }
            Text(result.title)
                .font(.system(.title2, design: .serif, weight: .semibold))
                .foregroundStyle(HalfColor.paper)
            Text(balance).font(.subheadline.weight(.medium)).foregroundStyle(HalfColor.ink)
            Text(benefits(store.tier)).font(.footnote).foregroundStyle(HalfColor.brassInk)
            if let requested = offer.requested, !model.canUseCapacity(requested) {
                Text(L("当前方案不含 \(requested) 格，可返回选择其他格数。"))
                    .font(.footnote).foregroundStyle(HalfColor.ink)
            } else if let requested = offer.requested, model.canLoadRoll {
                Text(L("已选好 \(requested) 格，回到装卷页即可装入。"))
                    .font(.footnote).foregroundStyle(HalfColor.ink)
            }
        }
        .multilineTextAlignment(.center)
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(HalfChrome.hatchFillQuiet, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(HalfColor.brassMid))
        .metalHighlight(RoundedRectangle(cornerRadius: 5))
        .accessibilityElement(children: .combine)
    }

    private var subscriptionManagement: some View {
        VStack(alignment: .leading, spacing: 4) {
            if store.tier == .lifetime || (pick == .lifetime && receipt == nil) {
                Text(L("购买买断不会自动取消现有年卡。请在系统设置中取消年卡续订，以免继续扣费。"))
                    .foregroundStyle(HalfColor.paper)
            }
            Link(L("管理年卡续订"), destination: Legal.subscriptions)
                .foregroundStyle(HalfColor.brassInk)
                .padding(.vertical, 6)
        }
        .font(.footnote)
    }

    private var ticketTerms: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("加急一张，立刻洗完这一卷。三档都要等，加急只是把等待清掉。"))
            Text(L("赠券当月有效，另购的加急券不过期。"))
        }
        .font(.footnote)
        .foregroundStyle(Color(white: 0.67))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        VStack(spacing: 9) {
            if !store.note.isEmpty {
                Text(store.note)
                    .foregroundStyle(HalfColor.paper)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if receipt != nil || offer.plans.isEmpty {
                Button(action: close) {
                    HatchPlate(title: returnTitle)
                }
                .buttonStyle(.plain)
            } else {
                Text(pick == .yearly ? L("按年自动续订，可在 Apple 账户中取消。") :
                     (hasSubscription ? L("买断不会自动取消年卡续订。") : L("一次购买，长期使用，无需续订。")))
                    .font(.footnote)
                    .foregroundStyle(Color(white: 0.77))
                    .multilineTextAlignment(.center)
                Button(action: checkout) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(white: 0.09))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(HalfChrome.chromeFill, in: RoundedRectangle(cornerRadius: HalfRadius.plate))
                        .metalHighlight(RoundedRectangle(cornerRadius: HalfRadius.plate))
                }
                .buttonStyle(.plain)
                .disabled(store.purchasing || store.isPending(productID) || (store.refreshing && product(pick) == nil))
                .accessibilityIdentifier("membership.purchase")
            }
            HStack(spacing: 16) {
                Button(store.restoring ? L("正在恢复") : L("恢复购买")) {
                    Task { await store.restore() }
                }
                .disabled(store.purchasing)
                Link(L("使用条款"), destination: Legal.terms)
                Link(L("隐私政策"), destination: Legal.privacy)
            }
            .buttonStyle(.plain)
            .font(.footnote)
            .foregroundStyle(Color(white: 0.72))
            .multilineTextAlignment(.center)
            .frame(minHeight: 32)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(HalfColor.cavity)
        .overlay(alignment: .top) { Rectangle().fill(HalfColor.strokeDim).frame(height: 0.5) }
    }

    private var returnTitle: String {
        if let capacity = offer.requested, model.canUseCapacity(capacity), model.canLoadRoll {
            return L("继续装卷 · \(capacity) 格")
        }
        return onReturn != nil ? L("返回装卷页") : L("完成")
    }

    private var actionTitle: String {
        if store.restoring { return L("正在恢复") }
        if store.purchasing { return L("正在购买") }
        if store.isPending(productID) { return L("等待购买确认") }
        guard product(pick) != nil else { return store.refreshing ? L("正在获取价格") : L("重新获取价格") }
        return (pick == .yearly ? L("订阅年卡") : L("买断")) + " · " + price(pick)
    }

    private func checkout() {
        Haptics.shared.chrome()
        let selected = pick
        if product(selected) == nil {
            Task { await store.refresh() }
        } else {
            Task {
                if selected == .yearly { await store.buyYearly() }
                else { await store.buyLifetime() }
            }
        }
    }

    private func close() {
        onReturn?(model.requestedCapacity)
        model.closeMembership()
    }
}

private struct MembershipFilmStrip: View {
    // These in-bundle examples show two adjacent pairs from daylight to night.
    private static let photos = [
        "fujifilm_velvia_100/03", "fujifilm_velvia_100/02",
        "cinestill_800t/03", "cinestill_800t/02"
    ].compactMap { Bundle.main.url(forResource: $0, withExtension: "jpg", subdirectory: "samples") }

    var body: some View {
        if Self.photos.count == 4 {
            FilmSprocketFrame(rebates: ["1", "1A", "2", "2A"]) {
                HStack(spacing: 2) {
                    ForEach(Self.photos, id: \.self) { url in
                        Color.black
                            .aspectRatio(3 / 4, contentMode: .fit)
                            .overlay { FilmSampleStill(url: url) }
                            .clipped()
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }
}

struct TicketPurchaseButton: View {
    @Environment(AppModel.self) private var model
    let inDarkbox: Bool
    private var store: Entitlements { model.membership }
    private var pending: Bool { store.isPending(Entitlements.skipPack3Id) }

    private var title: String {
        if pending { return L("等待购买确认") }
        if store.purchasing && !store.restoring { return L("正在购买") }
        guard let product = store.skipPack3 else {
            return L("买加急券") + " · " + (store.refreshing ? L("正在获取价格") : L("重新获取价格"))
        }
        let count = Entitlements.skipCount(for: product.id)
        return L("加急券 \(count) 张 · \(product.displayPrice)")
    }

    var body: some View {
        VStack(alignment: inDarkbox ? .center : .leading, spacing: 6) {
            Button {
                Haptics.shared.chrome()
                if let product = store.skipPack3 {
                    Task { await store.buySkipPack(product) }
                } else {
                    Task { await store.refresh() }
                }
            } label: {
                if inDarkbox {
                    ChromePlate(title: title, prominent: false)
                } else {
                    HStack {
                        Text(title).font(HalfType.mono(14))
                        Spacer()
                        Text("›").font(HalfType.mono(18))
                    }
                    .foregroundStyle(HalfColor.ink)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .disabled(store.purchasing || pending || (store.skipPack3 == nil && store.refreshing))
            Text(L("每张可跳过一卷的等待。购券后手动使用，显影仍需片刻。"))
                .font(.footnote)
                .foregroundStyle(Color(white: 0.65))
                .multilineTextAlignment(inDarkbox ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Keep purchase outcomes visible even when a ticket changes the originating button
/// or an approved transaction arrives after its original screen has closed.
struct StoreFeedback: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var banner = ""
    @State private var feedbackID: UUID?
    @State private var successful = false

    var body: some View {
        ZStack {
            if !banner.isEmpty {
                ChromeToast(text: banner)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 32)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: model.membership.confirmation?.id) { _, id in
            guard let result = model.membership.confirmation else { return }
            successful = true
            switch result.kind {
            case .membership:
                banner = model.showPaywall ? "" : result.title
            case .tickets:
                banner = result.title + " · " + L("可用加急券 \(model.skipTickets) 张")
            }
            feedbackID = id
        }
        .onChange(of: model.membership.noticeID) { _, id in
            successful = false
            banner = model.showPaywall ? "" : model.membership.note
            feedbackID = id
        }
        .task(id: scenePhase == .active ? feedbackID : nil) {
            guard scenePhase == .active, feedbackID != nil else { return }
            if successful {
                Soundboard.shared.play("reveal")
                Haptics.shared.swell()
            }
            let voice = successful ? model.membership.confirmation?.title : model.membership.note
            UIAccessibility.post(notification: .announcement, argument: voice)
            feedbackID = nil
        }
        .task(id: banner) {
            guard !banner.isEmpty else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.18)) { banner = "" } }
        }
    }
}
