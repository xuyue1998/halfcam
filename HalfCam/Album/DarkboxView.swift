import SwiftUI
import UserNotifications

struct DarkboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: HalfMotion.restore)) private var hatchY: CGFloat = 0
    @State private var useTicket: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationsDenied = false

    var body: some View {
        // The reminder, ticket and grid share a single sorted snapshot.
        let list = model.darkboxRolls
        let current = model.currentRollId
        let rows = list.filter { $0.id != current } + list.filter { $0.id == current }
        let checkReminders = scenePhase == .active && rows.contains {
            !$0.isTutorial && $0.state == .waiting && $0.waitRemaining > 0
        }
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            let count = layout.split && geo.size.width >= 698 ? 2 : 1
            VStack(spacing: 0) {
                MarkHeader(title: L("暗房"), handle: true, close: close) {
                    Text(model.isOnboarding ? L("教学胶卷") : L("加急券 \(model.skipTickets)"))
                        .contentTransition(.numericText(value: Double(model.skipTickets)))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.32), value: model.skipTickets)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(MarkII.lightGold)
                        .lineLimit(1).minimumScaleFactor(0.78)
                }
                .contentShape(Rectangle())
                .simultaneousGesture(hatchDrag)
                if rows.isEmpty {
                    EmptyLab()
                } else {
                    ScrollView(showsIndicators: false) {
                        if notificationsDenied && checkReminders {
                            Label(L("取件通知已关闭，请回暗房查看进度。"), systemImage: "bell.slash")
                                .font(.footnote).foregroundStyle(MarkII.silver)
                                .padding(.horizontal, 18).padding(.top, 12)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: count), spacing: 14) {
                            ForEach(rows) { roll in
                                LabRollCard(roll: roll, dismiss: close) {
                                    model.feedback.dismissReceipts(for: Entitlements.skipPack3Id)
                                    useTicket = roll.id
                                }
                            }
                        }
                        .frame(maxWidth: count == 1 ? 548 : 1060)
                        .padding(.horizontal, 16).padding(.vertical, 18)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .background { MarkSurface(material: .darkroom).ignoresSafeArea() }
            .opacity(reduceMotion ? 1 : 1 - min(0.16, Double(hatchY) / 1400))
            .offset(y: reduceMotion ? 0 : hatchY)
            .coveredByModal(useTicket != nil)
        }
        .overlay {
            if let id = useTicket, let roll = rows.first(where: { $0.id == id }) {
                ExpressOrder(roll: roll, balance: model.skipTickets, confirm: {
                    guard useTicket == id else { return .unavailable }
                    return model.applySkipTicket(id)
                }, collect: {
                    useTicket = nil
                    model.collectDevelop(id)
                }, cancel: { useTicket = nil })
                .id(id)
                .onChange(of: model.developRuns[id]?.error) { _, error in
                    if error != nil { useTicket = nil }
                }
            }
        }
        .onChange(of: rows.map(\.id)) { _, ids in
            if let id = useTicket, !ids.contains(id) { useTicket = nil }
        }
        .task(id: checkReminders) {
            guard checkReminders else { notificationsDenied = false; return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard !Task.isCancelled else { return }
            notificationsDenied = settings.authorizationStatus == .denied
        }
        .foregroundStyle(MarkII.paper)
        .preferredColorScheme(.dark).statusBarHidden()
        .accessibilityAction(.escape) { if useTicket == nil { close() } }
    }

    private var hatchDrag: some Gesture {
        HalfMotion.pull($hatchY) { close(velocity: $0) }
    }

    private func close() { close(velocity: 0) }

    private func close(velocity: CGFloat) {
        withAnimation(reduceMotion ? nil : HalfMotion.close(velocity)) { model.showDarkbox = false }
    }
}

private struct EmptyLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            Cassette(film: FilmCatalog.recipe(id: "kodak_portra_400"), height: 132)
                .rotationEffect(.degrees(-9)).padding(.bottom, 7)
            Text(L("没有待冲洗的胶卷")).font(HalfType.serif(21))
            Text(L("拍满并倒片后，在这里送洗。")).font(.system(size: 14)).foregroundStyle(MarkII.silver)
            Button {
                model.showDarkbox = false
                model.pendingLoadRoll = true
            } label: {
                MarkAction(L("去装一卷")).frame(maxWidth: 236)
            }
            .buttonStyle(.plain).padding(.top, 6).accessibilityIdentifier("lab.load")
        }
        .padding(22).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LabRollCard: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let roll: Roll
    let dismiss: () -> Void
    let ticket: () -> Void
    @Environment(\.isEnabled) private var enabled

    private var film: FilmRecipe { FilmCatalog.recipe(id: roll.filmId) }
    @State private var completedDeadline: Date?
    @State private var pickupImpact: Date?
    private var needsRetry: Bool { model.developRuns[roll.id]?.error != nil }

    var body: some View {
        if roll.state == .waiting, roll.expressSeconds == nil, let at = roll.developReadyAt {
            TimelineView(.periodic(from: .now, by: 1)) { time in
                card(left: completedDeadline == at ? 0 : max(0, at.timeIntervalSince(time.date)))
            }
            .task(id: at) {
                let remaining = at.timeIntervalSinceNow
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                }
                guard !Task.isCancelled, completedDeadline != at else { return }
                let live = remaining > 0 && scenePhase == .active && !needsRetry && enabled
                completedDeadline = at
                if !roll.isTutorial { model.refreshLiveActivities() }
                // A roll already ready when the drawer opens needs only its visual marker.
                guard live else { return }
                if !reduceMotion { pickupImpact = at }
                Haptics.shared.pickupReady()
                Soundboard.shared.play("stamp", strength: 2)
                Soundboard.shared.play("unlatch", rate: 1.08, delay: 0.16)
                UIAccessibility.post(notification: .announcement, argument: roll.albumTitle + " · " + L("可取件"))
            }
        } else {
            card(left: 0)
        }
    }

    private func card(left: TimeInterval) -> some View {
        let pickup = roll.state == .waiting && left <= 0 && !needsRetry
        let animatePickup = pickup && !reduceMotion
        let ready = pickup || (roll.state == .developing && !needsRetry)
        let guide = model.isOnboarding && roll.isTutorial
        return VStack(spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                Cassette(film: film, height: 64)
                    .labeledCassette(name: roll.albumName, ink: roll.labelInk, seed: roll.pickupSeed)
                VStack(alignment: .leading, spacing: 7) {
                    Text(roll.albumTitle).font(roll.titleFont).lineLimit(2)
                        .minimumScaleFactor(0.81)
                    if let frame = roll.frames.last, !roll.isTutorial {
                        Text(frame.shotAt, format: .dateTime.month(.twoDigits).day(.twoDigits)
                            .year(.twoDigits))
                            .environment(\.timeZone, frame.imprintZone)
                            .font(.footnote.monospacedDigit()).foregroundStyle(MarkII.silver)
                    }
                    HStack(spacing: 5) {
                        if ready {
                            Image(systemName: pickup ? "checkmark.circle.fill" : "circle.fill")
                                .font(.system(size: pickup ? 13 : 5))
                                .foregroundStyle(MarkII.lightGold).accessibilityHidden(true)
                        }
                        if pickup {
                            Text(status(left)).bold().accessibilityIdentifier("lab.ready")
                        } else {
                            Text(status(left))
                        }
                        Text(verbatim: roll.extraShots > 0
                             ? "\(roll.capacity) + \(roll.extraShots)"
                             : "\(MarkII.number(roll.shotCount))/\(MarkII.number(roll.capacity))")
                            .font(HalfType.mono(11))
                    }
                    .foregroundStyle(ready ? MarkII.lightGold : MarkII.silver)
                    .font(.footnote.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                let button = action(left).frame(width: 88)
                // Keep the animator mounted across the deadline, only for timed pickups.
                if roll.state == .waiting, roll.expressSeconds == nil, roll.developReadyAt != nil, !reduceMotion {
                    button
                        .keyframeAnimator(initialValue: CGFloat(1), trigger: pickupImpact) { control, scale in
                            control.scaleEffect(animatePickup ? scale : 1)
                        } keyframes: { _ in
                            CubicKeyframe(0.92, duration: 0.07)
                            CubicKeyframe(1.13, duration: 0.11)
                            SpringKeyframe(1, duration: 0.42, spring: .snappy)
                        }
                } else {
                    button
                }
            }
            if !guide {
                sprocketProgress(roll)
            }
            if let seconds = roll.expressSeconds {
                HStack {
                    Text(L("已加急")).font(.footnote.bold())
                    Spacer(minLength: 4)
                    Text(L("已节省") + " " + savedDuration(seconds))
                        .font(.footnote.monospacedDigit()).accessibilityIdentifier("lab.saved")
                    ExpressStamp(compact: true)
                }
                .padding(12).foregroundStyle(MarkII.ink)
                .background { LabPaper(kraft: false).clipShape(RoundedRectangle(cornerRadius: 4)) }
            }
            if roll.state == .waiting, left > 0, !needsRetry, !roll.isTutorial, let date = roll.developReadyAt {
                Label(L("预计取件") + " · " + date.formatted(.dateTime.hour().minute().locale(L10n.shared.locale)),
                      systemImage: "clock")
                    .font(.footnote.monospacedDigit()).foregroundStyle(MarkII.silver)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.skipTickets == 0 {
                    TicketPurchaseButton(inDarkbox: true)
                } else {
                    Button {
                        Haptics.shared.latch()
                        ticket()
                    } label: {
                        ExpressTicketActionLabel(title: L("用加急券"),
                                                 detail: L("可节省时间") + " " + waitClock(left))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("lab.rush")
                }
            }
            if guide {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        Text(verbatim: "05 / 06").font(HalfType.mono(11)).foregroundStyle(MarkII.lightGold)
                        Group {
                            if needsRetry || roll.state == .developing { Text(L("显影未完成")) }
                            else if roll.state == .canDevelop { Text(L("送洗胶卷")) }
                            else if pickup { Text(L("可以取件了")) }
                            else { Text(L("正在冲洗")) }
                        }.font(.subheadline.bold()).foregroundStyle(MarkII.paper)
                    }
                    Group {
                        if needsRetry || roll.state == .developing {
                            Text(needsRetry ? L("重试显影") : L("继续显影"))
                        } else if roll.state == .canDevelop {
                            lessonText(L("点「**送洗**」，开始冲洗刚才拍的照片。"))
                        } else if pickup {
                            lessonText(L("点「**取件**」，看看你拍的第一张照片。"))
                        } else {
                            lessonText(L("教学胶卷只需等 **5 秒**，正式胶卷需要更长时间。"))
                        }
                    }.font(.footnote).foregroundStyle(MarkII.silver).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : HalfMotion.optical, value: left > 0)
                Button(L("暂停引导")) { Haptics.shared.latch(); model.guideMenu = true }
                    .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(MarkII.silver).frame(minHeight: 44)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: pickup)
        .padding(.vertical, 17).padding(.leading, 17).padding(.trailing, 14)
        .background {
            LinearGradient(colors: [Color(hex: 0x302921), Color(hex: 0x201d19)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(alignment: .leading) { (ready ? MarkII.gold : film.pack).frame(width: 4) }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(pickup ? MarkII.gold.opacity(0.85) : .white.opacity(0.16), lineWidth: pickup ? 1.5 : 1))
                .shadow(color: .black.opacity(0.55), radius: 4, y: 4)
                .overlay {
                    RoundedRectangle(cornerRadius: 6).fill(MarkII.gold.opacity(0.22))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(MarkII.lightGold, lineWidth: 2))
                        .shadow(color: MarkII.gold.opacity(0.8), radius: 10)
                        .keyframeAnimator(initialValue: Double(0), trigger: pickupImpact) { highlight, intensity in
                            highlight.opacity(animatePickup ? intensity : 0)
                        } keyframes: { _ in
                            LinearKeyframe(1, duration: 0.12)
                            CubicKeyframe(0, duration: 0.92)
                        }
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
        }
    }

    private func sprocketProgress(_ roll: Roll) -> some View {
        GeometryReader { geo in
            let count = min(74, max(1, roll.capacity, roll.shotCount))
            let gap = min(5, geo.size.width / CGFloat(count) * 0.28)
            let hole = max(0, (geo.size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            HStack(spacing: gap) {
                ForEach(0..<count, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(i < roll.shotCount ? Color(hex: 0xe1bf89) : Color.black.opacity(0.54))
                        .frame(width: hole, height: 7)
                        .shadow(color: .white.opacity(0.20), radius: 0.5, y: 1)
                }
            }
        }
        .frame(height: 7).accessibilityHidden(true)
    }

    private func status(_ left: TimeInterval) -> String {
        switch roll.state {
        case .shooting: L("拍摄中")
        case .needsRewind: L("待倒片")
        case .canDevelop: L("待送洗")
        case .waiting where needsRetry, .developing where needsRetry: L("显影未完成")
        case .waiting: left > 0 ? L("冲洗中") : L("可取件")
        case .developing: L("显影中")
        case .ready: L("已洗好")
        }
    }

    @ViewBuilder private func action(_ left: TimeInterval) -> some View {
        switch roll.state {
        case .shooting, .needsRewind:
            button(roll.state == .shooting ? L("继续拍摄") : L("回去倒片"), "camera", dismiss)
        case .canDevelop:
            button(L("送洗"), "send") { Task { await model.submitDevelop(roll.id) } }
                .disabled(model.submittingRolls.contains(roll.id))
        case .waiting where left > 0:
            let duration = AppConst.waitDuration(capacity: roll.capacity, seed: roll.rollSeed, tutorial: roll.isTutorial)
            let progress = min(1, max(0, 1 - left / max(1, duration)))
            VStack(spacing: 6) {
                Text(waitClock(left))
                    .font(HalfType.mono(21, weight: .semibold))
                    .foregroundStyle(MarkII.paper).lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: waitClock(left))
                    .accessibilityIdentifier("lab.countdown")
                ProgressView(value: progress).progressViewStyle(.linear).tint(MarkII.lightGold)
                    .animation(reduceMotion ? nil : .linear(duration: 0.35), value: progress)
                    .accessibilityHidden(true)
                if needsRetry {
                    button(L("重试显影"), "retry") { model.retryDevelop(roll.id) }
                }
            }
        case .waiting:
            button(needsRetry ? L("重试显影") : L("取件显影"), "collect") { model.collectDevelop(roll.id) }
        case .developing:
            button(needsRetry ? L("重试显影") : L("继续显影"), "resume") { model.resumeRitual(roll.id) }
        case .ready: EmptyView()
        }
    }

    private func button(_ title: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button { Haptics.shared.latch(); action() } label: {
            Text(title).font(name == "collect" ? .headline : .footnote.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 3)
                .foregroundStyle(MarkII.ink)
                .background(name == "collect" && !needsRetry ? MarkII.lightGold : MarkII.paper, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .overlay {
            if (name == "collect" && !needsRetry) ||
                (model.isOnboarding && roll.isTutorial && ["send", "retry", "resume", "collect"].contains(name)) {
                TutorialOutline()
            }
        }
        .accessibilityIdentifier("lab." + name)
    }
}

struct ExpressStamp: View {
    var compact = false

    var body: some View {
        VStack(spacing: 0) {
            Text(L("加急")).font(.system(size: compact ? 12 : 18, weight: .black, design: .serif))
                .tracking(compact ? 1 : 2).lineLimit(1).minimumScaleFactor(0.58)
            if !compact {
                Text(verbatim: "EXPRESS").font(HalfType.mono(9, weight: .bold)).tracking(1.4)
            }
        }
        .frame(width: compact ? 51 : 82, height: compact ? 19 : 40)
        .overlay {
            RoundedRectangle(cornerRadius: 4).strokeBorder(lineWidth: compact ? 1.2 : 2)
            if !compact { RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 0.65).padding(3) }
        }
        .foregroundStyle(Color(hex: 0xa33122))
        .overlay {
            Canvas { context, size in
                var rng = SeededRandom(235)
                var gaps = Path()
                for _ in 0..<(compact ? 58 : 245) {
                    let x = rng.unit() * size.width
                    let y = rng.unit() * size.height
                    gaps.addEllipse(in: CGRect(x: x, y: y, width: 0.35 + rng.unit() * 1.7, height: 0.7))
                }
                context.fill(gaps, with: .color(.black.opacity(0.76)))
            }
            .blendMode(.destinationOut)
        }
        .compositingGroup()
        .rotationEffect(.degrees(-7))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("加急"))
    }
}

func savedDuration(_ seconds: Int) -> String {
    Duration.seconds(seconds).formatted(
        .units(allowed: [.minutes, .seconds], width: .abbreviated).locale(L10n.shared.locale))
}
