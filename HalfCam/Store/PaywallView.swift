import StoreKit
import SwiftUI
import UIKit

struct MembershipOffer {
    let current: MembershipTier
    let requested: Int?
    let used: Int

    var stereo = false

    var plans: [MembershipTier] {
        guard current != .lifetime else { return [] }
        return [MembershipTier.yearly, .lifetime].filter { tier in
            guard tier != current else { return false }
            if !stereo, let limit = AppConst.monthlyLimit(tier), used >= limit { return false }
            if let requested, !AppConst.allowedCapacities(tier).contains(requested) { return false }
            return true
        }
    }

    func remaining(_ tier: MembershipTier) -> Int? {
        AppConst.monthlyLimit(tier).map { max(0, $0 - used) }
    }
}

struct MembershipCampaign: Decodable, Equatable {
    struct Prices: Decodable, Equatable {
        let sale: Decimal
        let regular: Decimal
    }

    let version: Int
    let enabled: Bool
    let startsAt: Date
    let endsAt: Date
    let storefront: String
    let currency: String
    let badge: [String: String]?
    let yearly: Prices?
    let lifetime: Prices?

    static func decode(_ data: Data) -> Self? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(Self.self, from: data),
              value.version == 1, value.enabled, value.startsAt < value.endsAt,
              value.storefront.count == 3, value.currency.count == 3,
              value.yearly != nil || value.lifetime != nil else { return nil }
        return value
    }

    func label(for language: String) -> String? {
        guard let text = badge?[language]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.count <= 20,
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return text
    }

    func matches(date: Date, country: String?, currency: String, yearly: Bool,
                 price: Decimal, eligibleIntro: Decimal?) -> Bool {
        guard startsAt <= date, date < endsAt, country == storefront, currency == self.currency,
              let prices = yearly ? self.yearly : lifetime,
              prices.sale > 0, prices.regular > prices.sale else { return false }
        return yearly ? price == prices.regular && eligibleIntro == prices.sale : price == prices.sale
    }

    func clock(_ date: Date) -> (days: Int, time: String) {
        let seconds = max(0, Int(ceil(endsAt.timeIntervalSince(date))))
        return (seconds / 86400, String(format: "%02d:%02d:%02d", seconds / 3600 % 24, seconds / 60 % 60, seconds % 60))
    }

    static func fetch() async -> Self? {
        guard let url = URL(string: "https://xuyue1998.github.io/halfcam/offer-v1.json") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == url, http.expectedContentLength <= 16384 else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 16384 else { return nil }
                data.append(byte)
            }
            return decode(data)
        } catch { return nil }
    }
}

struct PaywallView: View {
    @Environment(\.scenePhase) private var phase
    @State private var campaign: MembershipCampaign?
    @State private var campaignDate = Date()
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var benefitsPreference: Bool?
    @State private var selection: MembershipTier?
    @State private var receipt: Entitlements.Confirmation?
    @State private var presentedGrant: MembershipAssemblyGrant?
    @AppStorage(ReleaseNotes.seenKey) private var releaseSeen = false

    private var assemblyTier: MembershipTier? {
        if let presentedGrant { return presentedGrant.tier }
        if case .membership(let tier, restored: false) = receipt?.kind { return tier }
        guard phase == .active, receipt == nil, !previewing, confirming == nil else { return nil }
        return store.pendingAssembly?.tier
    }
    var onReturn: ((Int?) -> Void)? = nil

    private var store: Entitlements { model.membership }
    private var offer: MembershipOffer {
        MembershipOffer(current: store.tier, requested: model.requestedCapacity, used: model.loadsThisMonth, stereo: model.stereoOffer)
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

    @State private var previewing = false
    @State private var confirming: MembershipTier?

    var body: some View {
        ZStack {
            if let tier = assemblyTier {
                MembershipThanks(tier: tier, title: L("\(tier.title)已开通"), returnTitle: deliveryReturnTitle,
                                 showRenewal: tier == .lifetime && hasSubscription, close: close)
                    .id(tier)
                    .onAppear {
                        if let grant = store.pendingAssembly, grant.tier == tier {
                            presentedGrant = grant
                            store.didPresent(grant)
                        }
                        model.syncSkipGrant()
                    }
                    .transition(.opacity)
            } else {
                storePage.onAppear {
                    UsageAnalytics.shared.record(.paywall_view, source: model.stereoOffer ? .stereo :
                        model.requestedCapacity != nil || model.presentingLoadRoll ? .loader :
                        model.showSettings ? .settings : .other)
                }
            }
        }
        .foregroundStyle(MarkII.paper)
        .buttonStyle(.plain)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            if previewing { previewing = false }
            else if confirming != nil { confirming = nil }
            else { close() }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            await store.refresh()
        }
        .task(id: phase) {
            campaign = nil
            guard phase == .active else { return }
            while !Task.isCancelled {
                let next = await MembershipCampaign.fetch()
                guard !Task.isCancelled else { return }
                campaignDate = Date()
                campaign = next
                do { try await Task.sleep(for: .seconds(300)) }
                catch { return }
            }
        }
        .task(id: campaign) {
            guard let campaign else { return }
            for date in [campaign.startsAt, campaign.endsAt] where date > campaignDate {
                do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled else { return }
                campaignDate = Date()
                confirming = nil
                await store.refresh()
            }
        }
        .onChange(of: store.confirmation?.id) { _, _ in
            guard let result = store.confirmation,
                  case .membership(let tier, _) = result.kind, tier == store.tier else { return }
            confirming = nil
            previewing = false
            model.syncSkipGrant()
            withAnimation(reduceMotion ? nil : HalfMotion.paper) { receipt = result }
        }
        .onChange(of: store.tier) { _, tier in
            confirming = nil
            if let presentedGrant, presentedGrant.tier != tier { close() }
            if case .membership(let previous, _) = receipt?.kind, tier != previous { receipt = nil }
        }
    }

    private var deliveryReturnTitle: String {
        if onReturn != nil || model.showSettings || model.stereoOffer || model.showAlbum || model.showDarkroom || model.showDarkbox {
            return returnTitle
        }
        return releaseSeen ? L("回到相机") : L("查看更新")
    }

    private var storePage: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            let covered = previewing || confirming != nil
            VStack(spacing: 0) {
                MarkHeader(title: L("会员"), close: close) {
                    Text(store.tier.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(store.tier == .free ? MarkII.silver : MarkII.lightGold)
                }
                if layout.split {
                    let panes = layout.desk ? AnyLayout(VStackLayout(spacing: 28)) : AnyLayout(HStackLayout(spacing: 0))
                    panes {
                        ScrollView(showsIndicators: false) {
                            display(layout)
                                .frame(maxWidth: layout.desk ? 480 : nil,
                                       minHeight: layout.desk ? layout.upperPane : max(0, geo.size.height - 112))
                                .padding(.horizontal, layout.wide ? 26 : 17)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .id(receipt?.id)
                        .frame(width: layout.compactSpread ? layout.midX : nil,
                               height: layout.desk ? layout.upperPane : nil)
                        if !layout.desk { MarkII.line.frame(width: 1) }
                        VStack(spacing: 0) {
                            ScrollView(showsIndicators: false) {
                                options(layout)
                                .padding(.horizontal, 20).padding(.vertical, layout.desk ? 8 : 18)
                                .frame(minHeight: layout.desk ? 0 : max(0, geo.size.height - MarkLayout.header - 180))
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .id(receipt?.id)
                            footer
                        }
                    }.frame(maxWidth: 1120)
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: layout.short ? 13 : 18) {
                            display(layout)
                            options(layout)
                        }
                        .padding(.horizontal, 20).padding(.top, layout.short ? 12 : 18).padding(.bottom, 15)
                        .frame(maxWidth: 520)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .id(receipt?.id)
                    footer
                }
            }
            .frame(maxWidth: .infinity)
            .background { MarkSurface().ignoresSafeArea() }
            .coveredByModal(covered)
            .overlay {
                if previewing { cameraPreview.blocksFeedback().transition(.identity) }
                else if let tier = confirming { purchaseConfirmation(tier) }
            }
        }
    }

    private func display(_ layout: MarkLayout) -> some View {
        VStack(alignment: receipt == nil ? .leading : .center, spacing: layout.short ? 9 : 15) {
            if let receipt {
                Text(receipt.title).font(.system(size: 23, weight: .bold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                Text(store.tier == .yearly ? L("黄铜铭牌已装上机身") : L("黑金铭牌已装上机身"))
                    .foregroundStyle(MarkII.silver).font(.system(size: 14))
            }
            MemberCard(tier: receipt == nil ? pick : store.tier, showPreview: receipt == nil) {
                Haptics.shared.chrome()
                previewing = true
            }
            .frame(maxWidth: layout.short || layout.desk ? 326 : 425)
            .frame(maxWidth: .infinity)
            if receipt == nil {
                Text(headline).font(.system(size: layout.short ? 19 : 21, weight: .bold, design: .serif))
                    .lineLimit(2).minimumScaleFactor(0.84).accessibilityAddTraits(.isHeader)
                if !offer.plans.isEmpty || model.stereoOffer {
                    Text(summary)
                        .foregroundStyle(MarkII.silver).font(.footnote).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var summary: String {
        if model.stereoOffer { return L("会员可调节幅度和转速，使用专属片框，导出实况照片。") }
        let total = model.monthlyLimit.map { L("每月 \($0) 卷") } ?? L("每月不限卷")
        let left = offer.remaining(store.tier).map { L("本月剩余 \($0) 卷") } ?? L("本月已装 \(model.loadsThisMonth) 卷")
        var text = [total, left].joined(separator: " · ")
        if let contextLine { text += "\n" + contextLine }
        return text
    }

    @ViewBuilder private func options(_ layout: MarkLayout) -> some View {
        let expandedBenefits = benefitsPreference ?? (layout.split && !layout.short && !layout.desk)
        VStack(alignment: .leading, spacing: layout.short ? 8 : 11) {
            if receipt != nil || offer.plans.isEmpty {
                balance
            } else {
                if let campaign, offer.plans.contains(where: { promotion($0) != nil }) { countdown(campaign) }
                ForEach(offer.plans) { planCard($0, compact: layout.short, expanded: expandedBenefits) }.disabled(store.purchasing)
                Button {
                    benefitsPreference = !expandedBenefits
                    Haptics.shared.tick()
                } label: {
                    HStack {
                        Text(L("方案权益"))
                        Spacer()
                        Image(systemName: expandedBenefits ? "chevron.up" : "chevron.down")
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(MarkII.silver)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("membership.benefits")
                .accessibilityAddTraits(expandedBenefits ? .isSelected : [])
            }
            if receipt == nil {
                Text(L("单独加购"))
                    .font(.system(size: 17, weight: .bold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                if model.stereoOffer && store.tier != .lifetime { paperPack }
                addOnCard(
                    title: L("加急券 ×3"),
                    description: L("每张加急券可跳过一卷的等待，显影仍需片刻。赠券当月有效，另购的加急券不过期。"),
                    notice: L("购买的加急券不过期。开启 iCloud 后，可在同一 Apple 账户下同步未用余量。"),
                    balance: ticketBalance,
                    item: store.skipPack3, id: Entitlements.skipPack3Id
                ) { await store.buySkipPack($0) }
                .accessibilityIdentifier("membership.tickets3")
                if !model.stereoOffer && store.tier != .lifetime { paperPack }
            }
            if hasSubscription { subscriptionManagement }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headline: String {
        if model.stereoOffer { return model.paperLeft == 0 ? L("本月立体相纸已用完") : L("四目立体冲印") }
        if store.tier == .lifetime { return L("已解锁不限装卷") }
        if model.quotaExhausted { return L("本月卷已用尽") }
        return L("一卷 \(frames) 格，留下 \(frames / 2) 张对页")
    }

    private var contextLine: String? {
        if model.quotaExhausted {
            if let count = offer.remaining(pick) { return L("升级后，本月还可装 \(count) 卷。") }
            return L("买断后，今天就能继续装卷，以后每月都不限卷。")
        }
        if let requested = offer.requested, !model.canUseCapacity(requested) {
            return L("升级后，回到装卷页继续用 \(requested) 格拍摄。")
        }
        return nil
    }

    private func benefits(_ tier: MembershipTier) -> [String] {
        let month = AppConst.monthlyLimit(tier).map { L("一个月 \($0) 卷") } ?? L("不限卷")
        let cap = AppConst.allowedCapacities(tier).max() ?? 12
        let paper = AppConst.paperLimit(tier).map { L("每月立体相纸 \($0) 枚") } ?? L("立体冲印不限次")
        return [month, L("一卷最多 \(cap) 格"), paper, L("每月赠 \(AppConst.monthlySkipGrant(tier)) 张加急券")]
    }

    private func product(_ tier: MembershipTier) -> Product? {
        tier == .yearly ? store.yearlyProduct : store.lifetimeProduct
    }

    private func price(_ tier: MembershipTier) -> String {
        guard let item = product(tier) else { return store.refreshing ? L("正在获取价格") : L("暂无价格") }
        if tier == .yearly, store.tier == .free, let promo = store.firstYearPrice {
            return L("首年 \(promo)，续费 \(item.displayPrice) / 年")
        }
        return tier == .yearly ? L("\(item.displayPrice) / 年") : L("\(item.displayPrice) · 一次付清")
    }

    private func promotion(_ tier: MembershipTier) -> (reference: String, sale: String, terms: String)? {
        guard let item = product(tier), !store.refreshing else { return nil }
        let eligible = store.tier == .free && store.firstYearPrice != nil
        guard let campaign, campaign.matches(date: campaignDate, country: store.storefrontCode,
                                   currency: item.priceFormatStyle.currencyCode, yearly: tier == .yearly,
                                   price: item.price, eligibleIntro: eligible ? item.subscription?.introductoryOffer?.price : nil)
        else { return nil }
        if tier == .yearly {
            guard let intro = store.firstYearPrice else { return nil }
            return (item.displayPrice, L("首年 \(intro)"), L("续费 \(item.displayPrice) / 年"))
        }
        guard let reference = campaign.lifetime?.regular else { return nil }
        let regular = reference.formatted(item.priceFormatStyle)
        return (regular, item.displayPrice, L("一次付清 · 活动后 \(regular)"))
    }

    private func countdown(_ campaign: MembershipCampaign) -> some View {
        let language = L10n.shared.language.appleCode ?? Bundle.main.preferredLocalizations.first ?? "en"
        return HStack(spacing: 8) {
            Text(verbatim: campaign.label(for: language) ?? L("限时优惠")).font(.system(size: 13, weight: .bold, design: .serif))
                .foregroundStyle(Color(hex: 0xfff3da))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Color(hex: 0xa33723), in: RoundedRectangle(cornerRadius: 4))
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let clock = campaign.clock(context.date)
                HStack(spacing: 6) {
                    Image(systemName: "hourglass").accessibilityHidden(true)
                    Text(L("剩余 \(clock.days) 天"))
                    Text(verbatim: clock.time)
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                }
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(MarkII.lightGold)
                .accessibilityElement(children: .combine)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .accessibilityIdentifier("membership.countdown")
    }

    private func planCard(_ tier: MembershipTier, compact: Bool, expanded: Bool) -> some View {
        let selected = tier == pick
        let deal = promotion(tier)
        return Button {
            selection = tier
            store.clearNotice()
            Haptics.shared.detent()
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 9) {
                    Circle().fill(selected ? MarkII.gold : Color.black.opacity(0.52))
                        .frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(selected ? MarkII.paper : MarkII.muted, lineWidth: 1))
                        .overlay(Circle().strokeBorder(.black.opacity(0.8), lineWidth: 1.5).padding(1.4))
                        .accessibilityHidden(true)
                    Text(tier.title).font(.system(size: 16, weight: .bold, design: .serif))
                    Spacer(minLength: 2)
                    if let deal {
                        Text(deal.reference).font(.subheadline).strikethrough()
                            .foregroundStyle(MarkII.silver).accessibilityHidden(true)
                        Text(deal.sale).font(.system(size: 21, weight: .bold, design: .serif))
                            .foregroundStyle(MarkII.lightGold).lineLimit(1).minimumScaleFactor(0.75)
                    } else {
                        Text(price(tier)).font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .multilineTextAlignment(.trailing).minimumScaleFactor(0.85)
                    }
                }
                if let deal {
                    Text(deal.terms).font(.footnote.weight(.medium))
                        .foregroundStyle(MarkII.paper).frame(maxWidth: .infinity, alignment: .trailing)
                }
                let details = benefits(tier)
                if expanded {
                    ForEach(details, id: \.self) { item in
                        Label(item, systemImage: "checkmark")
                            .font(.footnote).foregroundStyle(MarkII.silver)
                    }
                } else {
                    Text(model.stereoOffer ? details[2] : details[0] + " · " + details[1])
                        .font(.footnote.monospacedDigit()).foregroundStyle(MarkII.silver)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, compact ? 8 : 13)
            .background(selected ? Color(hex: 0x3b3021) : MarkII.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? MarkII.gold : MarkII.line))
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("membership.\(tier.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var balance: some View {
        let cap = AppConst.allowedCapacities(store.tier).max() ?? 12
        let total = model.monthlyLimit.map { L("每月 \($0) 卷") } ?? L("每月不限卷")
        let left = offer.remaining(store.tier).map { L("本月剩余 \($0) 卷") } ?? L("本月已装 \(model.loadsThisMonth) 卷")
        return VStack(alignment: .leading, spacing: 0) {
            line(total, left)
            line(L("单卷上限"), L("\(cap) 格") + " · " + L("\(cap / 2) 张对页"))
            line(L("立体相纸"), AppConst.paperLimit(store.tier).map { L("本月剩余 \(max(0, $0 - model.stereoUsed)) 枚") } ?? L("立体冲印不限次"))
            if store.paperBalance > 0 {
                line(L("加购立体相纸剩余枚数"), String(store.paperBalance))
            }
            line(L("每月赠送"), L("加急券 \(AppConst.monthlySkipGrant(store.tier)) 张"))
            Text(ticketBalance).monospacedDigit().foregroundStyle(MarkII.silver).padding(.top, 11)
            if let requested = offer.requested {
                if !model.canUseCapacity(requested) {
                    Text(L("当前方案不含 \(requested) 格，可返回选择其他格数。")).padding(.top, 11)
                } else if model.canLoadRoll {
                    Text(L("已选好 \(requested) 格，回到装卷页即可装入。")).padding(.top, 11)
                }
            }
        }.font(.system(size: 14)).lineSpacing(3)
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(MarkII.silver)
            Spacer(minLength: 0)
            Text(value).fontWeight(.semibold).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { MarkII.line.frame(height: 0.6) }
    }

    private var subscriptionManagement: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.tier == .lifetime || (pick == .lifetime && receipt == nil) {
                Text(L("购买买断不会自动取消现有年卡。请在系统设置中取消年卡续订，以免继续扣费。"))
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            Link(L("管理年卡续订"), destination: Legal.subscriptions)
                .foregroundStyle(MarkII.lightGold).frame(minHeight: 44)
        }
        .font(.system(size: 13))
    }

    private var paperNotice: String {
        if store.paperCloudIssue { return L("相纸同步暂停。请检查 iCloud 后点「恢复购买」。") }
        if !store.paperCloudAvailable { return L("请开启 iCloud 云盘同步加购相纸。未同步的余额会随 App 删除。") }
        return L("加购相纸余量通过 iCloud 同步。换机前请先在新设备核对余额。")
    }

    private var ticketBalance: String {
        L("本月赠券剩余 \(model.skipGranted) 张") + "\n" + L("加购加急券剩余张数") + " · " + String(model.skipPurchased)
    }

    private var paperPack: some View {
        let monthly = AppConst.paperLimit(store.tier).map { L("本月剩余 \(max(0, $0 - model.stereoUsed)) 枚") }
        let purchased = L("加购立体相纸剩余枚数") + " · " + String(store.paperBalance)
        return addOnCard(
            title: L("加购立体相纸 ×5"),
            description: L("每枚可冲印一个立体单格，优先使用每月额度。不含装卷次数、加急券或会员功能。"),
            notice: paperNotice,
            balance: [monthly, purchased].compactMap { $0 }.joined(separator: "\n"),
            item: store.paperProduct, id: Entitlements.paperID
        ) { _ in await store.buyPaper() }
        .accessibilityIdentifier("membership.paper5")
    }

    private func addOnCard(title: String, description: String, notice: String, balance: String,
                           item: Product?, id: String, buy: @escaping (Product) async -> Void) -> some View {
        let pending = store.isPending(id)
        let buying = store.purchasingID == id
        let price = item?.displayPrice ?? (store.refreshing ? L("正在获取价格") : L("重新获取价格"))
        let isPaper = id == Entitlements.paperID
        let heading = HStack(spacing: 7) {
            ZStack {
                Image(systemName: "photo.stack").opacity(isPaper ? 1 : 0)
                ExpressTicketIcon().opacity(isPaper ? 0 : 1)
            }
            .accessibilityHidden(true)
            Text(title)
        }
        let priceTag = HStack(spacing: 5) {
            if buying { ProgressView().controlSize(.small) }
            Text(buying ? L("正在购买") : pending ? L("等待购买确认") : price)
                .monospacedDigit()
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(MarkII.gold.opacity(0.13), in: Capsule())
        return Button {
            Haptics.shared.chrome()
            Task {
                guard let item else { await store.refresh(); return }
                await buy(item)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) {
                        heading.fixedSize()
                        Spacer(minLength: 2)
                        priceTag.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        heading
                        priceTag
                    }
                }
                .font(.subheadline.bold()).foregroundStyle(MarkII.lightGold)
                Text(description).foregroundStyle(MarkII.silver).lineSpacing(2)
                Label(notice, systemImage: isPaper && (store.paperCloudIssue || !store.paperCloudAvailable) ? "exclamationmark.icloud" : "icloud")
                    .foregroundStyle(isPaper ? MarkII.lightGold : MarkII.paper)
                    .fixedSize(horizontal: false, vertical: true)
                MarkII.line.frame(height: 0.6)
                Text(balance).monospacedDigit().foregroundStyle(MarkII.paper)
            }
            .font(.footnote).multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true).padding(14)
            .background(MarkII.gold.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .disabled(store.purchasing || pending || (item == nil && store.refreshing))
    }

    private var renewal: String {
        if pick == .yearly { return L("按年自动续订，可在 Apple 账户中取消。") }
        return hasSubscription ? L("买断不会自动取消年卡续订。") : L("一次购买，长期使用，无需续订。")
    }

    private var footer: some View {
        VStack(spacing: 7) {
            if !store.note.isEmpty {
                Text(store.note).font(.system(size: 13)).foregroundStyle(MarkII.lightGold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if receipt != nil || offer.plans.isEmpty {
                Button { Haptics.shared.latch(); close() } label: { MarkAction(returnTitle) }.accessibilityIdentifier("membership.return")
            } else {
                Text(renewal).font(.system(size: 12)).lineSpacing(2).foregroundStyle(MarkII.silver)
                Button {
                    guard !store.purchasing, !store.isPending(productID) else { return }
                    Haptics.shared.chrome()
                    if product(pick) == nil { Task { await store.refresh() } }
                    else { confirming = pick }
                } label: { MarkAction(actionTitle).dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                .disabled(store.purchasing || store.isPending(productID) || (store.refreshing && product(pick) == nil))
                .accessibilityIdentifier("membership.purchase")
            }
            HStack(spacing: 12) {
                Button {
                    Haptics.shared.chrome()
                    Task { await store.restore() }
                } label: {
                    footerLink(store.restoring ? L("正在恢复") : L("恢复购买"))
                }.disabled(store.purchasing)
                Link(destination: Legal.terms) { footerLink(L("使用条款")) }
                Link(destination: Legal.privacy) { footerLink(L("隐私政策")) }
            }
            .font(.system(size: 13)).foregroundStyle(MarkII.silver)
            .lineLimit(2).minimumScaleFactor(0.78)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20).padding(.top, 10)
        .frame(maxWidth: 520)
        .reserveFeedbackSpace()
        .background(MarkII.black.opacity(0.93).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { MarkII.line.frame(height: 0.6) }
    }

    private func footerLink(_ title: String) -> some View {
        Text(title)
            .padding(.horizontal, 2)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private var returnTitle: String {
        if let capacity = offer.requested, model.canUseCapacity(capacity), model.canLoadRoll {
            return L("继续装卷 · \(capacity) 格")
        }
        if onReturn != nil { return L("返回装卷页") }
        return model.showSettings ? L("返回机身设置") : L("完成")
    }

    private var actionTitle: String {
        if store.restoring { return L("正在恢复") }
        if store.purchasingID == productID { return L("正在购买") }
        if store.isPending(productID) { return L("等待购买确认") }
        guard product(pick) != nil else { return store.refreshing ? L("正在获取价格") : L("重新获取价格") }
        return (pick == .yearly ? L("订阅年卡") : L("买断")) + " · " + price(pick)
    }

    private func purchaseConfirmation(_ tier: MembershipTier) -> some View {
        ChromeConfirm(
            title: tier.title + " · " + price(tier),
            message: benefits(tier).joined(separator: " · ") + "\n" + renewal,
            confirmTitle: tier == .yearly ? L("订阅年卡") : L("买断"),
            confirm: {
                confirming = nil
                guard offer.plans.contains(tier), product(tier) != nil, !store.purchasing,
                      tier == pick, !store.isPending(productID) else { return }
                Task {
                    if tier == .yearly { await store.buyYearly() } else { await store.buyLifetime() }
                }
            },
            cancel: { MarkII.dismiss { confirming = nil } }
        )
    }

    private var cameraPreview: some View {
        CameraView(previewTrim: pick)
            .overlay(alignment: .top) {
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Text(pick.title + " · " + L("预览机身"))
                            .font(.system(size: 13, weight: .semibold))
                        Button { Haptics.shared.chrome(); MarkII.dismiss { previewing = false } } label: {
                            Text(L("返回会员页")).font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(MarkII.lightGold).frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("membership.endPreview")
                    }
                    .padding(.horizontal, 17)
                    .background(.black.opacity(0.86), in: Capsule())
                    .overlay(Capsule().strokeBorder(MarkII.line))
                }.padding(.top, 79)
            }
            .background { MarkSurface().ignoresSafeArea() }
            .contentShape(Rectangle())
            .accessibilityAddTraits(.isModal)
    }

    private func close() {
        MarkII.dismiss {
            onReturn?(model.requestedCapacity)
            model.closeMembership()
        }
    }
}

enum AssemblyLayout {
    // Match the expanded phone threshold used by CameraSceneDelegate.
    // iPad keeps the same canvas even when its window becomes narrow.
    static func fillsWindow(_ size: CGSize, isPad: Bool) -> Bool {
        isPad || min(size.width, size.height) >= 520
    }
}

struct MembershipThanks: View {
    @Environment(\.coverCameraInset) private var coverInset
    let tier: MembershipTier
    let title: String
    let returnTitle: String
    let showRenewal: Bool
    let close: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var renderer: AssemblyRenderer?
    @State private var stage = Stage.preparing

    private enum Stage: Int {
        case preparing, assembling, logo, greeting, wish, complete
    }

    private var showStatic: Bool { reduced || voiceOver }
    private var ready: Bool { stage == .complete || showStatic }
    private var serial: String { model.bodyHistory.serial(tier) }

    private var wish: String {
        tier == .lifetime ? L("愿这台相机，陪你拍很多年。") : L("愿接下来的一年，留下许多喜欢的照片。")
    }

    var body: some View {
        GeometryReader { geo in
            if AssemblyLayout.fillsWindow(geo.size, isPad: UIDevice.current.userInterfaceIdiom == .pad) {
                fullScreen(geo)
            } else {
                standard(geo)
            }
        }
        .multilineTextAlignment(.center)
        .overlay(alignment: .topTrailing) {
            if !ready {
                Button { finish() } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 14)).foregroundStyle(MarkII.paper)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .accessibilityLabel(L("跳过动画"))
                .accessibilityIdentifier("membership.skip")
                .padding(.trailing, coverInset)
                .padding(.horizontal, 14).padding(.top, 6)
            }
        }
        .blocksFeedback()
        .accessibilityIdentifier("membership.thanks")
        .task(id: phase == .active && !ready) {
            guard !ready, phase == .active else { return }
            await assemble()
        }
        .onChange(of: showStatic) { _, value in if value { finish() } }
        .onChange(of: phase) { _, value in
            if value != .active && stage != .preparing { finish() }
        }
        .onDisappear { Soundboard.shared.fadeOut("assembly") }
    }

    private func finish() {
        Soundboard.shared.fadeOut("assembly")
        stage = .complete
    }

    @MainActor private func assemble() async {
        do {
            let player = try await AssemblyRenderer.prepare(tier: tier, serial: serial)
            try Task.checkCancellation()
            guard !ready else { return }
            renderer = player
            stage = .assembling
            Soundboard.shared.play("assembly")
            // Keep the haptics and native type on the same clock as the camera move.
            func wait(until seconds: Double) async throws {
                let left = player.start + seconds - CACurrentMediaTime()
                if left > 0 { try await Task.sleep(for: .seconds(left)) }
                try Task.checkCancellation()
            }
            try await wait(until: 1.04)
            Haptics.shared.latch()
            try await wait(until: 1.79)
            Haptics.shared.detent()
            try await wait(until: 4.32)
            withAnimation(.easeOut(duration: 0.56)) { stage = .logo }
            try await wait(until: 4.58)
            Haptics.shared.swell()
            withAnimation(.easeOut(duration: 0.62)) { stage = .greeting }
            try await wait(until: 4.98)
            withAnimation(.easeOut(duration: 0.58)) { stage = .wish }
            try await wait(until: 5.24)
            withAnimation(.easeOut(duration: 0.54)) { stage = .complete }
        } catch is CancellationError {
            return
        } catch {
            renderer = nil
            finish()
        }
    }

    private func fullScreen(_ geo: GeometryProxy) -> some View {
        let wide = geo.size.width > geo.size.height
        let topInset = wide ? min(28, max(14, geo.size.height * 0.07 - 32)) : 20
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                VStack(spacing: wide ? 10 : 26) {
                    wordmark
                    greeting
                }
                .padding(.top, topInset)
                .shadow(color: .black, radius: 6)
                Spacer(minLength: max(120, geo.size.width * 0.33))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L("机身编号") + " " + serial)
                receipt
                    .shadow(color: .black, radius: 6)
            }
            .frame(maxWidth: .infinity, minHeight: geo.size.height)
            .background { assemblyCanvas }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollClipDisabled()
        .background(Color(hex: 0x100e0c).ignoresSafeArea())
    }

    // Keep the controls and camera together when text or a short window needs scrolling.
    private var assemblyCanvas: some View {
        GeometryReader { canvas in
            ZStack {
                Color(hex: 0x100e0c)
                if let renderer, !showStatic {
                    MembershipAssembly(renderer: renderer, finished: ready, fullCanvas: true) {
                        self.renderer = nil
                        finish()
                    }
                } else if ready {
                    camera(canvas.size.width / 390)
                }
                if stage.rawValue >= Stage.logo.rawValue || showStatic {
                    LinearGradient(colors: [.black.opacity(0.56), .clear, .clear, .black.opacity(0.72)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .frame(width: canvas.size.width, height: canvas.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func standard(_ geo: GeometryProxy) -> some View {
        let layout = MarkLayout(geo)
        let wide = (layout.compactSpread || geo.size.width > geo.size.height * 1.25) && !typeSize.isAccessibilitySize
        let scale = min(1.35, geo.size.width * (wide ? 0.48 : 1) / 390)
        return ScrollView(showsIndicators: false) {
            if wide {
                HStack(spacing: 0) {
                    artwork(scale, wide: wide)
                        .frame(width: layout.midX, height: geo.size.height)
                        .clipped().zIndex(-1)
                    VStack(spacing: 22) {
                        wordmark
                        greeting
                        receipt
                    }.padding(.vertical, 16).frame(maxWidth: .infinity)
                }
                .frame(minHeight: geo.size.height)
            } else if layout.desk && !typeSize.isAccessibilitySize {
                VStack(spacing: 28) {
                    artwork(scale, wide: true)
                        .frame(maxWidth: .infinity, minHeight: layout.midY - 14)
                        .clipped()
                    VStack(spacing: 26) {
                        wordmark
                        greeting
                        receipt
                    }
                    .frame(maxWidth: .infinity, minHeight: layout.lowerPane)
                }
            } else {
                VStack(spacing: 0) {
                    wordmark.padding(.top, 20)
                    Spacer(minLength: 26)
                    greeting
                    Spacer(minLength: 22)
                    artwork(scale, wide: wide).zIndex(-1)
                    Spacer(minLength: 18)
                    receipt
                }
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background {
            ZStack {
                Color(hex: 0x100e0c)
                EllipticalGradient(colors: [Color(hex: 0x402b18).opacity(0.46), .clear],
                                   center: UnitPoint(x: 0.65, y: 0.44), startRadiusFraction: 0, endRadiusFraction: 0.62)
                Image(uiImage: MarkII.leather).resizable(resizingMode: .tile).opacity(0.055)
            }.ignoresSafeArea()
        }
    }

    private func artwork(_ scale: CGFloat, wide: Bool) -> some View {
        let width = 390 * scale
        return Color.clear.frame(width: width, height: 253 * scale)
            .overlay {
                if let renderer, !showStatic {
                    MembershipAssembly(renderer: renderer, finished: ready) {
                        self.renderer = nil
                        finish()
                    }
                    .frame(width: width, height: width * (wide ? 1.16 : 2.17))
                    .mask(LinearGradient(colors: [.clear, .white, .white, .white, .white, .white, .clear],
                                         startPoint: .top, endPoint: .bottom))
                } else if ready {
                    camera(scale)
                }
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("机身编号") + " " + serial)
    }

    private var wordmark: some View {
        HStack(spacing: 7) {
            Text(verbatim: "HALF CAM").font(.system(size: 16, weight: .heavy)).tracking(2.2)
            Text(verbatim: "Mark II").font(.custom("Georgia-BoldItalic", fixedSize: 18))
        }
        .foregroundStyle(MarkII.paper)
        .opacity(ready || stage.rawValue >= Stage.logo.rawValue ? 1 : 0)
    }

    private var greeting: some View {
        VStack(spacing: 15) {
            Text(L("谢谢你的支持"))
                .font(.custom("SongtiSC-Semibold", size: 35, relativeTo: .largeTitle))
                .tracking(1.5).minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
                .opacity(ready || stage.rawValue >= Stage.greeting.rawValue ? 1 : 0)
                .offset(y: ready || stage.rawValue >= Stage.greeting.rawValue ? 0 : 8)
            Text(wish).font(.body).lineSpacing(5).foregroundStyle(MarkII.silver)
                .opacity(ready || stage.rawValue >= Stage.wish.rawValue ? 1 : 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 480).padding(.horizontal, 22)
    }

    private var receipt: some View {
        VStack(spacing: 16) {
            Label(title, systemImage: "checkmark.circle")
                .font(.headline).foregroundStyle(MarkII.lightGold)
            if showRenewal {
                VStack(spacing: 0) {
                    Text(L("购买买断不会自动取消现有年卡。请在系统设置中取消年卡续订，以免继续扣费。"))
                        .font(.footnote).foregroundStyle(MarkII.silver)
                    Link(L("管理年卡续订"), destination: Legal.subscriptions)
                        .font(.subheadline).foregroundStyle(MarkII.lightGold).frame(minHeight: 44)
                }
            }
            Button {
                Haptics.shared.latch()
                close()
            } label: {
                MarkAction(returnTitle, height: 54)
            }
            .accessibilityIdentifier("membership.return")
        }
        .frame(maxWidth: 440).padding(.horizontal, 24).padding(.bottom, 22)
        .opacity(ready ? 1 : 0)
        .allowsHitTesting(ready)
        .accessibilityHidden(!ready)
    }

    // A low, grazing view of the top edge, above the camera's three front controls.
    private var topEdge: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 4)
                .fill(MarkII.steel)
                .frame(width: 66, height: 14)
                .overlay {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(LinearGradient(colors: [.black, Color(hex: 0x51493c), .black],
                                             startPoint: .leading, endPoint: .trailing))
                        .padding(1)
                }
                .offset(y: 5)
            Canvas { context, size in
                let width = size.width
                let rim = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 6)
                context.clip(to: rim)
                context.fill(rim, with: .color(Color(hex: 0x100f0e)))
                // Foreshorten the cut edges toward the sides of the wheel.
                for i in 0..<46 {
                    let x = width * (1 - cos(.pi * Double(i) / 46)) / 2
                    let next = width * (1 - cos(.pi * Double(i + 1) / 46)) / 2
                    let ridge = CGRect(x: x, y: 2, width: (next - x) * 0.83, height: size.height - 4)
                    context.fill(Path(roundedRect: ridge, cornerRadius: 0.8),
                                 with: .linearGradient(Gradient(colors: [Color(hex: 0xb7ada0), Color(hex: 0x403a32), .black]),
                                                       startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: next, y: 0)))
                }
                context.fill(rim, with: .linearGradient(Gradient(colors: [.black.opacity(0.86), MarkII.gold.opacity(0.2),
                                                                         .black.opacity(0.25), .black.opacity(0.82)]),
                                                        startPoint: .zero, endPoint: CGPoint(x: width, y: 0)))
                context.stroke(rim, with: .linearGradient(Gradient(colors: [.black, MarkII.paper, MarkII.gold, .black]),
                                                           startPoint: .zero, endPoint: CGPoint(x: width, y: 0)), lineWidth: 2.5)
            }
            .frame(width: 117, height: 27)
            .offset(x: 143, y: 3)
        }
        .frame(width: 390, height: 28, alignment: .bottom)
        .clipped()
    }

    private func camera(_ scale: CGFloat) -> some View {
        let serial = model.bodyHistory.serial(tier)
        let finish = model.bodyHistory.finish(tier, surface: .plate)
        return VStack(spacing: 0) {
            topEdge
            HStack(spacing: 0) {
                Crank(finish: model.bodyHistory.finish(tier, .rewind), active: false,
                      progress: .constant(0), complete: {})
                Spacer()
                MarkPlate(title: "HALF CAM  Mark II", tier: tier, film: true, width: 150,
                          serial: serial, wear: finish)
                    .scaleEffect(1.56)
                    .frame(width: 234, height: 52)
                    .shadow(color: .black, radius: 5, y: 5)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.6)))
                Spacer()
                CameraLamp(lit: false)
            }
            .padding(.horizontal, 10)
            .frame(width: 390, height: 113)
            .background {
                MarkSurface(material: .metal)
                LinearGradient(colors: [MarkII.lightGold.opacity(0.16), .clear, .black.opacity(0.16)],
                               startPoint: .top, endPoint: .bottom)
                LinearGradient(colors: [.black.opacity(0.45), MarkII.gold.opacity(0.09), .black.opacity(0.36)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .overlay(alignment: .top) {
                LinearGradient(colors: [.clear, MarkII.gold, .white, MarkII.gold, .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 200, height: 1.5)
                    .shadow(color: MarkII.gold, radius: 6)
                    .offset(x: 77)
            }
            MarkSurface(material: .leather).frame(height: 112)
                .overlay(alignment: .top) { Color.black.frame(height: 4) }
                .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom))
        }
        .frame(width: 390, height: 253)
        .scaleEffect(scale)
        .frame(width: 390 * scale, height: 253 * scale)
    }
}

private struct MemberCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let tier: MembershipTier
    let showPreview: Bool
    let preview: () -> Void

    var body: some View {
        let life = tier == .lifetime
        let ink = life ? Color(hex: 0xf0ce94) : Color(hex: 0x38240f)
        let maxFrames = AppConst.allowedCapacities(tier).max() ?? 12
        let face = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return Color.clear.aspectRatio(2.02, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    let s = geo.size.width / 350
                    ZStack {
                        LinearGradient(colors: life
                                       ? [Color(hex: 0x3d3b35), Color(hex: 0x151411), Color(hex: 0x2e2a23)]
                                       : [Color(hex: 0xa27843), Color(hex: 0xf5d9a2), Color(hex: 0xc39352)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(uiImage: MarkII.brush).resizable(resizingMode: .tile)
                            .blendMode(.overlay).opacity(0.92)
                        HStack(alignment: .top, spacing: 6) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 7 * s) {
                                    Image(systemName: "rectangle.split.2x1")
                                    Text(verbatim: "HALF CAM")
                                }
                                .font(.system(size: 21 * s, weight: .black))
                                Text(verbatim: "Mark II")
                                    .font(typeSize.isAccessibilitySize
                                          ? .custom("Georgia-BoldItalic", fixedSize: 28 * s)
                                          : .custom("Georgia-BoldItalic", size: 28 * s))
                                Spacer(minLength: 1)
                                Text(verbatim: (life ? "LIFETIME" : "ANNUAL") + "    /    " + tier.title)
                                    .font(.system(size: 12 * s, weight: .bold, design: .monospaced))
                                    .tracking(s).padding(.bottom, 3 * s)
                            }
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(verbatim: "\(maxFrames)")
                                    .font(typeSize.isAccessibilitySize
                                          ? .custom("Georgia-Italic", fixedSize: 51 * s)
                                          : .custom("Georgia-Italic", size: 51 * s))
                                Text(L("单卷上限")).font(.system(size: 12 * s, weight: .semibold))
                                Spacer(minLength: 1)
                                if showPreview {
                                    Button(action: preview) {
                                        Text(L("预览机身") + "  ›").font(.system(size: max(11, 13 * s), weight: .bold))
                                            .frame(minWidth: 70, minHeight: 44, alignment: .bottomTrailing)
                                            .contentShape(Rectangle())
                                    }
                                    .accessibilityIdentifier("membership.preview")
                                }
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(22 * s)
                        .foregroundStyle(ink)
                        .shadow(color: .white.opacity(life ? 0 : 0.26), radius: 0.3, y: 1)
                    }
                    .compositingGroup().clipShape(face)
                    .overlay(face.strokeBorder(MarkII.brass, lineWidth: 1.5))
                    .overlay(face.inset(by: 6).strokeBorder(ink.opacity(0.38), lineWidth: 0.8))
                    .metalHighlight(face)
                    .shadow(color: .black.opacity(0.5), radius: 7, y: 5)
                }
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
        if store.purchasingID == Entitlements.skipPack3Id { return L("正在购买") }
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
                    ExpressTicketActionLabel(title: title, busy: store.purchasingID == Entitlements.skipPack3Id)
                } else {
                    HStack {
                        ExpressTicketIcon()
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
            Text(L("每张可跳过一卷的等待。购券后手动使用，显影仍需片刻。") + "\n" + L("购买的加急券不过期。开启 iCloud 后，可在同一 Apple 账户下同步未用余量。"))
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
    @State private var feedbackID: UUID?
    @State private var successful = false

    var body: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
        .onChange(of: model.membership.confirmation?.id) { _, id in
            guard let result = model.membership.confirmation else { return }
            successful = true
            switch result.kind {
            case .membership(let tier, _):
                let product = tier == .lifetime ? Entitlements.lifetimeId : Entitlements.yearlyId
                if model.showPaywall { model.feedback.resolvePurchase(product) }
                else { model.feedback.post(result.title, .purchase, productID: product) }
            case .balances:
                let paper = L("加购立体相纸剩余枚数") + " · " + String(model.membership.paperBalance)
                let tickets = L("加购加急券剩余张数") + " · " + String(model.skipPurchased)
                model.feedback.post([result.title, paper, tickets].joined(separator: "\n"), .purchase)
            case .paper:
                model.feedback.post(result.title + "\n" + L("加购立体相纸剩余枚数") + " · " + String(model.membership.paperBalance),
                                    .purchase, productID: Entitlements.paperID)
            case .tickets:
                model.feedback.post(result.title + "\n" + L("加购加急券剩余张数") + " · " + String(model.skipPurchased),
                                    .purchase, productID: Entitlements.skipPack3Id)
            }
            feedbackID = id
        }
        .onChange(of: model.membership.noticeID) { _, id in
            successful = false
            let message = model.membership.note
            switch model.membership.notice {
            case .pending(let product):
                if !model.showPaywall { model.feedback.post(message, .pendingPurchase, productID: product) }
            case .failure:
                if !model.showPaywall { model.feedback.post(message, .failure) }
            }
            feedbackID = id
        }
        .task(id: scenePhase == .active ? feedbackID : nil) {
            guard scenePhase == .active, feedbackID != nil else { return }
            let delivering: Bool
            if model.showPaywall, case .membership(_, restored: false) = model.membership.confirmation?.kind {
                delivering = true
            } else { delivering = false }
            if successful && !delivering {
                Soundboard.shared.play("receipt")
                Haptics.shared.swell()
            }
            // The paywall renders its own receipt and errors. Other messages
            // are announced by the foreground host only when actually visible.
            if model.showPaywall {
                if successful, let result = model.membership.confirmation {
                    if case .membership = result.kind {
                        UIAccessibility.post(notification: .announcement, argument: result.title)
                    }
                } else if !successful {
                    UIAccessibility.post(notification: .announcement, argument: model.membership.note)
                }
            }
            feedbackID = nil
        }
    }
}
