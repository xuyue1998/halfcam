import SwiftUI

/// Playback follows foreground time. It can wait at the last bath, but cannot
/// reveal a print until the developer has validated every frame on disk.
struct DevelopTiming {
    let pages: Int
    let reduced: Bool
    var bathEnd: Double { reduced ? 1.98 : 5.20 }
    // Show a short lead-in, never a high-speed scan through the entire roll.
    var proofCount: Int { reduced ? 1 : min(3, pages) }
    var extra: Double { reduced ? 0 : Double(proofCount - 1) * 0.36 }
    var reveal: Double { reduced ? 2.56 : 6.48 + extra }
    var hold: Double { reduced ? 3.40 : 8.25 + extra }
    var duration: Double { hold + (reduced ? 0 : 0.70) }
    // Keep drum geometry and Foley on the same clock. Compress long strips
    // before scaling the foreground clock, leaving the transfer unscaled.
    var rate: Double { reduced ? 1 : 1.33 }
    func advance(from old: Double, delta: Double, ready: Bool, fast: Bool) -> (start: Double, end: Double) {
        // Fast-forward skips only the strip. Never reveal an unverified image.
        let start = fast && ready && !reduced ? max(old, reveal - 0.18) : old
        let gate = ready ? duration : bathEnd
        let increment = max(0, delta) * (old >= hold ? 1 : rate)
        return (start, max(start, min(gate, start + min(0.18, increment))))
    }

    var events: [Double] {
        reduced ? [0, 0.4, 0.96, 1.47, bathEnd, reveal, hold]
                : [0, 1.65, 3.06, 4.15, bathEnd, reveal, hold]
    }

    func step(at elapsed: Double) -> Int {
        min(5, max(0, events.lastIndex(where: { $0 <= elapsed }) ?? 0))
    }

    func progress(at elapsed: Double) -> Double {
        let times = events
        let i = step(at: elapsed)
        if reduced { return Double(i + 1) / 6 }
        return (Double(i) + ramp(elapsed, times[i], times[i + 1])) / 6
    }

    func page(at elapsed: Double) -> Double {
        guard !reduced, pages > 1 else { return 0 }
        let t = ramp(elapsed, bathEnd + 0.42, reveal - 0.32)
        return Double(proofCount - 1) * (1 - smooth(t))
    }

    func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    func image(at elapsed: Double, slot: Int) -> Double {
        if reduced { return elapsed < reveal ? 0 : 1 }
        let start = reveal + Double(slot) * 0.27
        return smooth(ramp(elapsed, start, start + 1.0))
    }

    enum Cue { case feed, lid, lock, pour, bubble, pull, tooth, seat, reveal, right }

    // Use the same foreground clock as the drum and strip. A stalled bath
    // never crosses a cue, and a delayed frame never queues a burst.
    func cue(from old: Double, to now: Double, rightPrint: Bool) -> Cue? {
        func crosses(_ time: Double) -> Bool { old < time && time <= now }
        if crosses(reveal) { return .reveal }
        guard !reduced, now > old else { return nil }
        if crosses(0.64) || crosses(0.94) { return .feed }
        if crosses(1.31) { return .lid }
        if crosses(1.56) { return .lock }
        if crosses(1.86) { return .pour }
        if crosses(2.38) || crosses(events[2]) || crosses(events[3]) { return .bubble }
        if crosses(bathEnd + 0.08) { return .pull }
        if rightPrint && crosses(reveal + 0.47) { return .right }
        guard pages > 1, now > bathEnd, old < reveal else { return nil }
        let center = Int(ceil(page(at: now)))
        guard center < Int(ceil(page(at: old))) else { return nil }
        if center == 0 { return .seat }
        return .tooth
    }

    func ramp(_ time: Double, _ start: Double, _ end: Double) -> Double {
        min(1, max(0, (time - start) / (end - start)))
    }
}

struct DarkroomView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let rollId: UUID
    let roll: Roll
    let handoff: (Roll?) -> Void

    @State private var elapsed: Double = 0
    @State private var fastForward = false
    @State private var primed = false
    @State private var choosingBorder = false
    @State private var dumping = false
    @State private var keepError = ""

    private var live: Roll { model.rolls.first { $0.id == rollId } ?? roll }
    private var recipe: FilmRecipe { FilmCatalog.recipe(id: roll.filmId) }
    private var run: DevelopRun { model.developRuns[rollId] ?? DevelopRun() }
    private var clock: DevelopTiming { .init(pages: (roll.frames.count + 1) / 2, reduced: reduceMotion) }
    private var verified: Bool { run.phase == .completed && live.state == .developing }
    private var canPlay: Bool { scenePhase == .active && run.error == nil && model.ritualRollId == rollId }
    private var stage: Int { needsWait ? 3 : clock.step(at: elapsed) }
    private var revealReady: Bool { verified && primed }
    // During removal the model has already retired the completed run. Keep
    // the last print and its caption in place throughout the transfer.
    private var needsWait: Bool { live.state != .ready && !revealReady && elapsed >= clock.bathEnd - 0.001 }

    private var stages: [String] {
        let baths: [String]
        switch recipe.process {
        case .c41: baths = [L("显影"), L("漂白"), L("水洗")]
        case .e6: baths = [L("一浴"), L("反转"), L("彩显")]
        case .cine, .bw: baths = [L("显影"), L("停显"), L("定影")]
        }
        return [L("入罐")] + baths + [recipe.process == .e6 ? L("正片") : L("负片"), L("揭晓")]
    }

    var body: some View {
        GeometryReader { geo in
            let layout = MarkLayout(geo)
            let split = layout.wide
            let issue = run.error != nil
            let area = split ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            area {
                chamber
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(width: layout.compactSpread ? layout.midX : (split ? geo.size.width * 0.57 : nil),
                           height: layout.desk ? layout.upperPane + 10 : nil)
                if layout.desk { Color.clear.frame(height: 28) }
                Group {
                    if issue || needsWait {
                        let details = VStack(spacing: 12) {
                            meter
                            recoveryControls
                        }
                        ViewThatFits(in: .vertical) {
                            details.fixedSize(horizontal: false, vertical: true)
                            ScrollView { details }.scrollBounceBehavior(.basedOnSize)
                        }
                    } else {
                        meter
                    }
                }
                .frame(maxWidth: 425)
                .padding(.horizontal, layout.short ? 22 : 32)
                .padding(.top, split ? 14 : 3)
                .padding(.bottom, split || layout.short || issue ? 24 : 49)
                .frame(maxWidth: .infinity, maxHeight: layout.desk ? .infinity : nil)
                .layoutPriority(1)
            }
            .padding(.top, 46)
            .overlay(alignment: .topTrailing) {
                if !roll.isTutorial && !issue && !fastForward && !reduceMotion && elapsed < clock.reveal {
                    Button {
                        fastForward = true
                        Haptics.shared.tick()
                        if elapsed < clock.bathEnd {
                            elapsed = clock.bathEnd
                            Soundboard.shared.fadeOut("water")
                            Soundboard.shared.stop("pour")
                        }
                        Soundboard.shared.stop("feed")
                    } label: {
                        Image(systemName: "forward.end.fill").frame(width: 48, height: 46)
                    }
                    .accessibilityLabel(L("快进显影动画"))
                    .accessibilityIdentifier("ritual.fastForward")
                    .padding(.trailing, 16)
                }
            }
            .overlay(alignment: .topLeading) {
                CloseLatch(title: L("合上")) { model.pauseRitual() }
                    .padding(.leading, 16)
                    .disabled(dumping)
                    .accessibilityIdentifier("ritual.pause")
            }
        }
        .background {
            RadialGradient(colors: [Color(hex: 0x3f1810), Color(hex: 0x130e0c), Color(hex: 0x0c0b0a)],
                           center: .topLeading, startRadius: 0, endRadius: 680).ignoresSafeArea()
            Color.black.opacity(stage > 3 ? 0.38 : 0.12).ignoresSafeArea()
        }
        .foregroundStyle(MarkII.paper).buttonStyle(.plain)
        .statusBarHidden().preferredColorScheme(.dark)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { if !dumping { model.pauseRitual() } }
        .task(id: verified) {
            primed = false
            guard verified else { return }
            let current = live
            // The cover and the first frames fed into the viewer must be ready
            // before the image is revealed. Other previews load on demand.
            for (index, frame) in current.frames.prefix(clock.proofCount * 2).enumerated() {
                guard !Task.isCancelled else { return }
                if recipe.process != .e6 { _ = await model.loadNegative(roll: current, frame: frame) }
                if index < 2 || recipe.process == .e6 { _ = await model.loadDisplay(roll: current, frame: frame) }
            }
            if !Task.isCancelled { primed = true }
        }
        .onChange(of: run.error) { _, error in
            if error != nil { Haptics.shared.failure() }
        }
        .task(id: canPlay) { if canPlay { await play() } }
        .onChange(of: reduceMotion) { _, _ in
            let before = DevelopTiming(pages: clock.pages, reduced: !reduceMotion)
            elapsed = clock.events[before.step(at: elapsed)]
        }
        .onDisappear {
            Soundboard.shared.stop("water")
            Soundboard.shared.stop("reveal")
        }
    }

    private var chamber: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let size = max(0, min(w * 0.75, h * 0.84, 405))
            let enter = clock.reduced ? (stage > 3 ? 1.0 : 0.0)
                : clock.smooth(clock.ramp(elapsed, clock.bathEnd, clock.bathEnd + 0.42))
            ZStack {
                if enter < 1 {
                    RadialGradient(colors: [Color(hex: 0x862511).opacity(0.74), .clear],
                                   center: .center, startRadius: 0, endRadius: max(1, size * 0.92))
                    DevelopingDrum(film: recipe, count: roll.frames.count, time: elapsed, stage: stage,
                                   reduced: clock.reduced)
                        .frame(width: size, height: size)
                        .scaleEffect(1 - 0.12 * enter)
                        .opacity(1 - enter)
                }
                if enter > 0 {
                    ProofRun(roll: live, timing: clock, elapsed: elapsed, slide: recipe.process == .e6)
                        .scaleEffect(0.96 + 0.04 * enter)
                        .offset(y: (1 - enter) * h * 0.055).opacity(enter)
                }
            }
            .frame(width: w, height: h).clipped()
        }.accessibilityHidden(true)
    }

    private var meter: some View {
        VStack(spacing: 9) {
            Text(recipe.name).font(.custom("Georgia-Bold", size: 20)).tracking(0.8)
                .lineLimit(1).minimumScaleFactor(0.76)
            Text(recipe.process.label + "    /    " + L("\(roll.frames.count) 格"))
                .font(HalfType.mono(12)).foregroundStyle(MarkII.silver)
            VStack(spacing: 7) {
                HStack(spacing: 0) {
                    ForEach(0..<6, id: \.self) { i in
                        if i > 0 { Spacer(minLength: 5) }
                        Text(verbatim: MarkII.number(i + 1))
                            .font(HalfType.mono(11, weight: .bold))
                            .foregroundStyle(stage == i ? MarkII.lightGold : MarkII.silver.opacity(0.6))
                    }
                }.accessibilityHidden(true)
                GeometryReader { geo in
                    Capsule().fill(.white.opacity(0.17))
                        .overlay(alignment: .leading) {
                            Capsule().fill(MarkII.brass)
                                .frame(width: geo.size.width * clock.progress(at: elapsed))
                        }
                }.frame(height: 3)
                Text(run.error != nil ? L("显影未完成") : (needsWait ? L("正在准备底片") : stages[stage]))
                    .font(.system(size: 15, weight: .semibold, design: .serif))
                    .foregroundStyle(MarkII.lightGold).frame(minHeight: 25)
                    .accessibilityIdentifier("ritual.stage")
            }
            .padding(.top, 14)
        }
    }

    private var progressLabel: String {
        switch run.phase {
        case .retrying, .waitingForMemory: L("正在重试显影")
        case .locked: L("解锁后继续显影")
        case .background: L("回到前台后继续显影")
        case .cooling: L("设备降温后继续显影")
        case .stopped(.storage): L("存储空间不足，请腾出空间后重试")
        case .stopped(.memory): L("可用内存不足，请稍后重试")
        case .stopped(.missing), .stopped(.read), .stopped(.decrypt), .stopped(.decode):
            L("部分底片无法读取，请保留 App")
        case .stopped: L("显影未完成，底片已保留")
        default: L("还在出片")
        }
    }
    private func saveDeveloped(border: Bool) {
        dumping = true
        Task {
            let outcome = await model.exportPrints(rollId: rollId, border: border)
            if case .saved = outcome { Haptics.shared.latch() } else { Haptics.shared.failure() }
            keepError = PhotoExport.toast(outcome)
            dumping = false
        }
    }

    private var recoveryControls: some View {
        VStack(spacing: 9) {
            Text("\(progressLabel) · \(run.verified.count)/\(live.frames.count)")
                .font(.system(size: 13)).multilineTextAlignment(.center)
            if let error = run.error {
                Text(verbatim: error.rawValue).font(HalfType.mono(11)).foregroundStyle(MarkII.silver)
                if !keepError.isEmpty { Text(keepError).font(.system(size: 13)) }
                HStack(spacing: 10) {
                    if !run.verified.isEmpty {
                        Button {
                            Haptics.shared.chrome()
                            choosingBorder = true
                        } label: {
                            MarkAction(dumping ? L("正在导出") : L("保存已显影的照片"), primary: false)
                        }
                        .confirmationDialog(L("保存已显影的照片"), isPresented: $choosingBorder) {
                            Button(L("保留片边")) { saveDeveloped(border: true) }
                            Button(L("净片")) { saveDeveloped(border: false) }
                        }
                    }
                    Button {
                        Haptics.shared.chrome()
                        keepError = ""
                        fastForward = false
                        elapsed = min(elapsed, clock.bathEnd * 0.75)
                        model.retryDevelop(rollId)
                    } label: { MarkAction(L("重试显影")) }
                        .accessibilityIdentifier("ritual.retry")
                }.disabled(dumping)
            } else {
                ProgressView(value: model.developProgress(for: live)).tint(MarkII.gold)
            }
        }
    }

    @MainActor private func play() async {
        let sound = Soundboard.shared
        defer {
            sound.stop("water")
            sound.stop("pour")
            sound.fadeOut("feed")
        }
        if (1...3).contains(stage), !needsWait { sound.play("water") }
        let timer = ContinuousClock()
        var last = timer.now
        while !Task.isCancelled && canPlay && elapsed < clock.duration {
            let wait: Int = needsWait ? 135 : (clock.reduced ? 75 : (elapsed >= clock.bathEnd && elapsed < clock.hold ? 16 : 33))
            do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
            guard !Task.isCancelled, canPlay else { return }
            let now = timer.now
            let delta = last.duration(to: now).components
            last = now
            let old = elapsed
            let increment = Double(delta.seconds) + Double(delta.attoseconds) / 1e18
            let tick = clock.advance(from: old, delta: increment, ready: revealReady, fast: fastForward)
            elapsed = tick.end
            if old < clock.events[1] && elapsed >= clock.events[1] && elapsed < clock.bathEnd {
                sound.play("water")
            }
            if old < clock.bathEnd && elapsed >= clock.bathEnd { sound.fadeOut("water") }
            let haptics = Haptics.shared
            switch clock.cue(from: tick.start, to: elapsed, rightPrint: roll.frames.count > 1 && recipe.process != .e6) {
            case .feed:
                sound.play("feed")
                haptics.tooth(speed: 0, load: 0)
            case .tooth: haptics.tooth(speed: 0, load: 0)
            case .lid:
                sound.play("lid")
                haptics.thud()
            case .lock:
                sound.play("lever")
                haptics.latch()
            case .pour:
                sound.play("pour")
                haptics.pour()
            case .bubble: haptics.soakBubble()
            case .pull:
                sound.play("feed")
                haptics.pair()
            case .seat: haptics.detent()
            case .reveal:
                sound.play("reveal")
                haptics.swell()
            case .right: haptics.soakBubble()
            case nil: break
            }
            if !clock.reduced, old < clock.hold, elapsed >= clock.hold { handoff(live) }
        }
        guard !Task.isCancelled, canPlay, revealReady, elapsed >= clock.duration else { return }
        withAnimation(reduceMotion ? nil : HalfMotion.transfer, completionCriteria: .removed) {
            model.finishRitual()
        } completion: {
            handoff(nil)
        }
    }
}

private struct ProofRun: View {
    let roll: Roll
    let timing: DevelopTiming
    let elapsed: Double
    let slide: Bool

    var body: some View {
        let offset = timing.page(at: elapsed)
        let current = Int(offset.rounded())
        let pages = max(0, current - 1)..<min(timing.proofCount, current + 2)
        GeometryReader { geo in
            let aspect = FilmGeometry(count: 2, bordered: true).aspect
            let width = min(geo.size.width * 0.89, geo.size.height * 0.94 * aspect, 640)
            let h = width / aspect
            ZStack {
                ForEach(pages, id: \.self) { page in
                    let start = page * 2
                    let frames = Array(roll.frames[start..<min(roll.frames.count, start + 2)])
                    let x = Double(page) - offset
                    // Reversal film goes directly to the positive. Other stocks
                    // transition from their own negatives, left first, then right.
                    let lead = page != 0 && !slide
                    FilmStrip(roll: roll, frames: frames, kind: lead ? .negative : .display,
                              negative: !slide && page == 0, reveal: slide || lead ? 1 : timing.image(at: elapsed, slot: 0),
                              rightReveal: slide || lead ? 1 : timing.image(at: elapsed, slot: 1),
                              movingCover: page == 0)
                        .frame(width: width * CGFloat(frames.count) / 2, height: h)
                        .shadow(color: .black.opacity(0.55), radius: 5, y: 4)
                        .opacity(page == 0 ? 1 : 1 - timing.ramp(elapsed, timing.reveal - 0.52, timing.reveal - 0.32))
                        .position(x: geo.size.width / 2 + x * (width + 16), y: geo.size.height / 2)
                }
            }.frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
