import CoreLocation
import OSLog
import SwiftUI
import UIKit

// A new customer can already own a body before their first launch.
// Do not expose the tutorial between the entitlement read and either presentation.
enum CameraOpening: Equatable {
    case checking, assembly, updates, camera

    init(checked: Bool, grant: Bool, showingMembership: Bool, seen: Bool, showingUpdates: Bool) {
        if !checked { self = .checking }
        else if grant || showingMembership { self = .assembly }
        else if !seen || showingUpdates { self = .updates }
        else { self = .camera }
    }
}

@MainActor @Observable
final class CaptureLocation: NSObject, CLLocationManagerDelegate {
    static let shared = CaptureLocation()
    private let manager = CLLocationManager()
    private var cameraActive = false
    private var latest: CLLocation?
    private(set) var enabled = UserDefaults.standard.object(forKey: "recordShotLocation") as? Bool ?? true
    private(set) var blocked = false

    private override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.delegate = self
        refresh()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: "recordShotLocation")
        refresh(requestPermission: value)
    }

    func setCameraActive(_ value: Bool) {
        cameraActive = value
        refresh(requestPermission: value)
    }

    private var authorized: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    private func refresh(requestPermission: Bool = false) {
        // A previous “Allow Once” grant can expire between camera sessions.
        if requestPermission && enabled && manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        blocked = enabled && manager.authorizationStatus != .notDetermined &&
            (!authorized || manager.accuracyAuthorization == .reducedAccuracy)
        if cameraActive && enabled && authorized && !blocked {
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            latest = nil
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last else { return }
        Task { @MainActor in
            guard self.enabled, self.cameraActive, self.authorized, !self.blocked else { return }
            self.latest = fix
        }
    }

    func snapshot() -> Frame.Position? {
        guard enabled, cameraActive, authorized, !blocked, let fix = latest,
              abs(fix.timestamp.timeIntervalSinceNow) <= 30,
              (0...50).contains(fix.horizontalAccuracy),
              CLLocationCoordinate2DIsValid(fix.coordinate) else { return nil }
        return .init(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
    }
}

struct CameraView: View {
    @AppStorage(PhotoAssignment.preferenceKey) private var assignmentsEnabled = false
    @Environment(AppModel.self) private var model
    @State private var trail: CGFloat = 0
    @State private var counterKick: CGFloat = 0
    @State private var curtain: CGFloat = 0
    @AppStorage(ReleaseNotes.seenKey) private var releaseSeen = false
    @State private var showingRelease = false
    @State private var presentingIntroduction = false
    @State private var presentingReturn = false
    @State private var deferredUpdates = false
    @State private var windMisses = 0
    @State private var backwards = false
    @State private var replay = 0
    @State private var coaching = false
    @State private var showLoader = false
    @State private var showUnload = false
    @AppStorage("halfcam.markII.seen.plate") private var seenPlate = false
    @State private var plateLit = false
    @AppStorage("halfcam.markII.seen.mx") private var openedMX = false
    @AppStorage("halfcam.markII.seen.reference") private var seenReferenceTip = false
    @State private var referenceTipID: UUID?
    @State private var mxRollID: UUID?
    @State private var referenceID: UUID?
    @State private var referenceImage: UIImage?
    private var visibleReferenceID: UUID? {
        guard let referenceID, previewTrim == nil, scenePhase == .active,
              !needsCameraAccess, model.currentRoll?.pendingExposure?.id == referenceID else { return nil }
        return referenceID
    }
    @State private var keepExposureID: UUID?
    private var mxPending: Bool { model.currentRoll?.pendingExposure != nil }
    private var mxActive: Bool { mxPending || (mxRollID != nil && mxRollID == model.currentRollId) }
    @State private var showStatus = false
    @State private var filmLink = FilmLink()
    @State private var rewindDoneFlash = false
    private var ev: Float { model.ev }
    @State private var evAtStart: Float = 0
    @State private var lastEVTick: Int = 0
    @State private var draggingEV = false
    @State private var emptyShutterFlash = false
    @State private var missedWindFrame: UUID?
    @State private var missedWindCount = -1
    @State private var note = ""
    @State private var noteTick = 0
    @State private var teachingNote = false
    @AppStorage(FeatureOutline.preference) private var featureHints = true
    @AppStorage("halfcam.guide.flash") private var flashExplained = false
    @AppStorage("halfcam.guide.manual") private var manualExplained = false
    @State private var requesting = false
    @State private var insertion: RollInsertion?
    @State private var wakingRoll: UUID?
    @State private var insertionTask: Task<Void, Never>?
    private var lessonFilm: FilmRecipe { FilmCatalog.recipe(id: "kodak_portra_400") }
    @State private var removal: RollRemoval?
    @State private var unloadRollID: UUID?
    var previewTrim: MembershipTier?
    private var loadingChamber: FilmChamber? {
        guard let insertion else { return nil }
        return FilmChamber(phase: insertion.phase, film: insertion.film, name: insertion.name,
                           ink: insertion.ink, seed: insertion.seed)
    }
    enum InspectionDetail { case controls, plate }
    var inspectionDetail: InspectionDetail?
    var factoryPreview = false
    private var finishHistory: BodyHistory {
        previewTrim != nil && factoryPreview ? model.bodyHistory.factoryPreview : model.bodyHistory
    }
    private var trim: MembershipTier { previewTrim ?? model.tier }
    private var manual: Bool { model.manualMode && !extraLocked }
    @State private var shutterDown = false
    @State private var shutterZone: Int?
    @State private var releaseAt: TimeInterval?
    @State private var shutterStroke: TimeInterval = 0
    @State private var saving = false
    @State private var slowSave = false
    @State private var captureFailureMessage: String?
    private var captureFailed: Bool { captureFailureMessage != nil }
    @State private var cameraBusy = false
    @State private var rewindHint = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var holeFrames: [TutorialHole: [CGRect]] = [:]
    @Environment(\.metalLight) private var metalLight
    @Environment(\.scenePhase) private var scenePhase

    private var offerReturn: Bool {
        model.returningGuidePending && model.canStartGuide && !mxPending && !model.pipelineRunning
    }

    private var opening: CameraOpening {
        CameraOpening(checked: model.membership.checkedMembership,
                      grant: model.membership.pendingAssembly != nil,
                      showingMembership: model.showPaywall,
                      seen: !model.guideIntroduction && !offerReturn && (releaseSeen || model.isOnboarding
                          || deferredUpdates || model.currentRoll != nil),
                      showingUpdates: showingRelease)
    }

    private var canShowRelease: Bool {
        opening == .updates && !showingRelease && scenePhase == .active
            && showsMetalHighlights && !model.showPaywall && !model.showDarkroom
            && !model.isCapturing && !shutterDown && !saving && !captureFailed
            && !requesting && !mxPending && !draggingEV && !filmLink.rewinding
    }

    private var showsMetalHighlights: Bool {
        removal == nil && insertion == nil && !showLoader && !showUnload && keepExposureID == nil && !showStatus && !model.showDarkbox && !model.showAlbum && !model.showSettings
    }

    @ViewBuilder var body: some View {
        if previewTrim != nil {
            GeometryReader { geo in
                if inspectionDetail == nil {
                    cameraBody(CameraLayout(geo))
                } else {
                    inspectionCloseUp(geo.size)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        } else {
            liveCamera
        }
    }

    private var advanceWheel: some View {
        let active = inspectionDetail == nil && needsWind
        let wear = finishHistory.finish(trim, .advance)
        return WinderView(enabled: active, finish: wear, renderScale: inspectionDetail == .controls ? 2 : 1,
                          linkToCrank: reduceMotion && !showFirstRollMask ? nil : filmLink, tension: model.transportTension, onAdvanced: advanceFilm)
            .id(model.currentRollId)
            .frame(width: 88, height: 88)
            .metalHighlight(Circle().inset(by: 6), lineWidth: 2.1,
                            opacity: 0.55 * wear.level)
            .brightness(inspectionDetail == .controls || needsWind ? 0 : -0.09)
            .overlay(Circle().strokeBorder(active ? MarkII.lightGold : .black.opacity(0.55), lineWidth: 1.4))
            .shadow(color: active ? MarkII.gold.opacity(0.38) : .black, radius: active ? 6 : 2, y: 2)
    }

    @ViewBuilder private func inspectionCloseUp(_ size: CGSize) -> some View {
        if inspectionDetail == .plate {
            let zoom = min(size.width / 177, size.height / 76)
            ZStack {
                MarkSurface(material: .leather)
                MarkSurface(material: .metal).contrast(0.86).brightness(-0.05)
                    .overlay { BodyWear(finish: finishHistory.finish(trim, surface: .plate),
                                        serial: model.bodyHistory.serial(trim)) }
                    .frame(height: 58 * zoom)
                    .shadow(color: .black.opacity(0.75), radius: 4, y: 5)
                nameplate.scaleEffect(zoom)
            }
        } else {
            let zoom = min(size.width / 246, size.height / 124)
            // Draw over the entire visible leather. A translated, fixed-size canvas
            // ends inside the crop and cuts the right-hand burnish off mid-gradient.
            MarkSurface(material: .leather)
                .frame(width: size.width, height: size.height)
                .overlay {
                    ContactWear(part: .grip, finish: finishHistory.gripFinish(trim), inspectionScale: zoom)
                        .equatable()
                }
                .overlay {
                    HStack(spacing: 39) {
                        shutterButton.frame(width: 88, height: 88)
                        advanceWheel
                    }.fixedSize().scaleEffect(zoom)
                }
        }
    }

    private var cameraSurface: some View {
        GeometryReader { geo in
            let layout = CameraLayout(geo)
            cameraBody(layout)
        }
        // The panel moves independently of the finder, highlights and camera hints.
        .animation(nil, value: model.showAlbum || model.showSettings || model.showDarkbox)
        .environment(\.metalLight, showsMetalHighlights ? metalLight : nil)
        .coordinateSpace(name: "cameraBody")
        .onPreferenceChange(HoleFrameKey.self) { if showFirstRollMask && holeFrames != $0 { holeFrames = $0 } }
        .statusBarHidden()
        .blocksFeedback(showsMetalHighlights && (!finderHint.isEmpty || referenceTipID != nil || model.isCapturing))
        .onChange(of: showsMetalHighlights && !model.showPaywall && !model.showDarkroom) { _, visible in
            if !visible { note = ""; rewindHint = false; referenceTipID = nil }
        }
        .task(id: noteTick) {
            guard !note.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(teachingNote ? 3400 : 1800))
            if !Task.isCancelled { note = ""; rewindHint = false }
        }
        .onChange(of: model.currentRoll?.pendingExposure?.id) { _, _ in hideReference() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { hideReference() }
        }
        .task(id: visibleReferenceID) {
            guard let id = visibleReferenceID, let roll = model.currentRoll,
                  let first = roll.pendingExposure, first.id == id else { return }
            let url = model.originalURL(rollId: roll.id, fileName: first.fileName)
            let image = await ImageStore.mxReference(at: url)
            guard !Task.isCancelled, visibleReferenceID == id else { return }
            if let image { referenceImage = image }
            else { hideReference(); showNote(L("无法读取首曝参考")) }
        }
        .onChange(of: model.currentRollId) { _, id in
            if id != nil { endRemoval(); rewindDoneFlash = false }
            filmLink = FilmLink()
            mxRollID = nil
            keepExposureID = nil
            note = ""
            showStatus = false
            showUnload = false
        }
        .modifier(GuideCoaching(link: filmLink, hole: tutorialHole,
                                 caption: tutorialCaption, misses: $windMisses,
                                 backwards: $backwards, replay: $replay, coaching: $coaching))
        .onChange(of: locationActive, initial: true) { _, active in
            if previewTrim == nil { CaptureLocation.shared.setCameraActive(active) }
        }
        // Opening settings over an album must not stop the same session twice.
        .onChange(of: model.showAlbum || model.showSettings || model.showDarkbox) { _, _ in syncCamera() }
        .onChange(of: model.showPaywall) { _, _ in syncCamera() }
        .onChange(of: model.isCapturing) { _, active in
            if !active, !showsMetalHighlights { syncCamera() }
        }
        .coveredByModal(!showsMetalHighlights || captureFailed || model.showDarkroom || model.showPaywall
                        || (extraLocked && opening != .camera))
        .task(id: removal?.roll.id) {
            if let removal { await playRemoval(removal) }
        }
        .task(id: saving) {
            slowSave = false
            guard saving else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled && saving { slowSave = true }
        }
        .task(id: cameraBusy) {
            guard cameraBusy else { return }
            try? await Task.sleep(for: .milliseconds(850))
            if !Task.isCancelled { cameraBusy = false }
        }
    }

    private var liveCamera: some View {
        cameraSurface.overlay {
            ZStack {
                if model.showDarkbox && removal == nil {
                    DarkboxView()
                        .animation(nil, value: model.showAlbum || model.showSettings)
                        .coveredByModal(model.showAlbum || model.showSettings)
                        .environment(\.metalLight, model.showAlbum || model.showSettings ? nil : metalLight)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                }
                if model.showAlbum {
                    AlbumView(focusID: model.tutorialDumpRollId ?? model.albumFocusID)
                        .animation(nil, value: model.showSettings)
                        .coveredByModal(model.showSettings)
                        .environment(\.metalLight, model.showSettings ? nil : metalLight)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // The outgoing darkroom fades away over an opaque
                        // viewer. A second fade here would expose the camera.
                        .transition(model.albumFocusID != nil ? .identity :
                                        (reduceMotion ? .opacity : .move(edge: .bottom)))
                        .zIndex(1)
                }
                if model.showSettings {
                    SettingsPanel()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                        .zIndex(2)
                }
                if let captureFailureMessage {
                    ChromeConfirm(
                        title: L("拍摄未保存，请重试"),
                        message: captureFailureMessage,
                        confirmTitle: L("返回取景"), cancelTitle: nil,
                        confirm: dismissCaptureFailure,
                        cancel: dismissCaptureFailure
                    )
                } else if let id = keepExposureID {
                    ChromeConfirm(
                        title: L("只保留第一次曝光？"),
                        confirmTitle: L("保留单张并结束"),
                        cancelTitle: L("继续拍第二次"),
                        confirm: { Task { await finishSingleExposure(id) } },
                        cancel: { keepExposureID = nil }
                    )
                } else if showUnload {
                    unloadConfirm
                } else if showStatus {
                    rollStatus
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                syncCamera()
                UIApplication.shared.isIdleTimerDisabled = true
            } else {
                if previewTrim == nil { CaptureLocation.shared.setCameraActive(false) }
                guard phase == .background else { return }
                endRemoval()
                insertionTask?.cancel()
                model.camera.stop()
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if model.currentRoll != nil || model.showDarkroom || model.showDarkbox || model.showAlbum {
                deferredUpdates = true
            }
            syncCamera()
            if model.pendingLoadRoll {
                model.pendingLoadRoll = false
                openLoaderIfAllowed()
            }
        }
        .onChange(of: model.camera.syncedFocusLens) { _, value in
            guard let value, !model.focusAuto, model.focusLens == value.from else { return }
            model.setFocusLens(value.to)
        }
        .onChange(of: model.camera.availableApertures, initial: true) { _, stops in
            guard let stops, let aperture = model.aperture, !stops.contains(aperture) else { return }
            model.setAperture(nil)
            if manual && showsMetalHighlights && !model.isCapturing && !mxPending {
                showNote(L("光圈已恢复自动"))
            }
        }
        .onChange(of: model.showDarkroom) { _, _ in
            syncCamera()
        }
        .onDisappear {
            endRemoval()
            insertionTask?.cancel()
            if previewTrim == nil { CaptureLocation.shared.setCameraActive(false) }
            UIApplication.shared.isIdleTimerDisabled = false
            Soundboard.shared.stop("rewind")
        }
        .blocksFeedback(removal != nil || showingRelease || requesting || saving || shutterDown || draggingEV || filmLink.rewinding)
        .task(id: canShowRelease) {
            guard canShowRelease else { return }
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, canShowRelease else { return }
            presentingIntroduction = model.guideIntroduction
            presentingReturn = offerReturn
            showingRelease = true
        }
        .onChange(of: model.showDarkbox) { _, open in
            if open { showingRelease = false }
        }
        .onChange(of: model.membership.pendingAssembly) { _, grant in
            if grant != nil { showingRelease = false }
        }
        .sheet(isPresented: $showingRelease, onDismiss: {
            if !presentingIntroduction && !presentingReturn && model.membership.pendingAssembly == nil { releaseSeen = true }
        }) {
            if presentingReturn {
                GuideIntroduction(returning: true, resuming: model.guideRoll != nil,
                                  begin: { closeReturningGuide(start: true) },
                                  skip: { closeReturningGuide(start: false) })
            } else if presentingIntroduction {
                GuideIntroduction(begin: { closeIntroduction(start: true) },
                                  skip: { closeIntroduction(start: false) })
            } else {
                ReleaseNotes(reviewing: false)
            }
        }
        .confirmationDialog(L("暂停引导"), isPresented: Binding(
            get: { model.guideMenu }, set: { model.guideMenu = $0 }), titleVisibility: .visible) {
            Button(L("稍后继续")) { model.pauseGuide() }
            Button(L("跳过引导")) { model.skipGuide() }
            Button(L("继续体验"), role: .cancel) {}
        } message: {
            Text(L("进度会保留。轻点机身铭牌，在设置中继续体验。"))
        }
        .overlay {
            if showLoader {
                // Keep the shelf task alive while the real finder shows the chamber.
                // No modal or second camera can slide away after the latch closes.
                LoadRollView(insertion: $insertion, close: {
                    withAnimation(.easeOut(duration: 0.16)) { showLoader = false }
                }, onLoaded: {
                    MarkII.dismiss {
                        if insertion != nil { wakingRoll = model.currentRollId }
                        insertion = nil
                        showLoader = false
                    }
                })
                .opacity(insertion == nil ? 1 : 0)
                .animation(.easeOut(duration: RollInsertion.shelfFade), value: insertion != nil)
                .allowsHitTesting(insertion == nil)
                .accessibilityHidden(insertion != nil)
                .transition(.opacity)
            }
        }
        .overlay {
            if insertion != nil {
                Color.clear.contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L("装入机身"))
                    .transition(.identity)
            }
        }
        .onChange(of: showLoader) { _, on in
            model.presentingLoadRoll = on
            syncCamera()
        }
        .onChange(of: model.pendingLoadRoll) { _, on in
            if on {
                model.pendingLoadRoll = false
                openLoaderIfAllowed()
            }
        }
    }

    private func cameraBody(_ layout: CameraLayout) -> some View {
        let split = layout.layout.split
        return ZStack(alignment: .topLeading) {
            MarkSurface(material: .leather)
                .overlay {
                    if !layout.layout.outer {
                        GeometryReader { leather in
                            // The leather extends under the safe area. Convert the control rect into its local space.
                            let origin = leather.frame(in: .named("leatherBody")).origin
                            ContactWear(part: .grip, finish: finishHistory.gripFinish(trim),
                                        grip: layout.grip.offsetBy(dx: -origin.x, dy: -origin.y),
                                        controlScale: layout.gripScale).equatable()
                        }
                    }
                }
                .ignoresSafeArea()
            MarkSurface(material: .metal).contrast(0.86).brightness(-0.05)
                .overlay { BodyWear(finish: finishHistory.finish(trim, surface: .plate), serial: model.bodyHistory.serial(trim)).equatable() }
                .placed(in: layout.topPlate)
            topBar
                .frame(height: MarkLayout.headerControls)
                .padding(.top, split ? 0 : MarkLayout.headerInset)
                .frame(width: layout.topBarWidth)
                .placed(in: layout.deck)
            if let slot = layout.signature {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.split.2x1")
                    Text("HALF CAM").font(.system(size: 19, weight: .black))
                    Text("Mark II").font(.custom("Georgia-BoldItalic", size: 20))
                }
                .foregroundStyle(MarkII.silver.opacity(0.72)).shadow(color: .black, radius: 1, y: 1)
                .placed(in: slot).accessibilityHidden(true)
            }
            Group {
                if let loadingChamber = removalChamber ?? loadingChamber {
                    ZStack {
                        finderRim(finderW: layout.finder.width, finderH: layout.finder.height)
                        loadingChamber.frame(width: layout.finder.width, height: layout.finder.height)
                    }
                } else {
                    finderStack(finderW: layout.finder.width, finderH: layout.finder.height)
                        .overlay {
                            if let wakingRoll, wakingRoll == model.currentRollId {
                                FinderGlass()
                                    .frame(width: layout.finder.width, height: layout.finder.height)
                                    .transition(.opacity)
                                    .task(id: wakingRoll) {
                                        await revealFinder(for: wakingRoll)
                                    }
                            }
                        }
                }
            }
                .position(x: layout.finder.midX, y: layout.finder.midY)
                .allowsHitTesting(guideAllowsTouch() || needsCameraAccess ||
                                  tutorialHole == .shutter)
            counterRow(layout)
                .placed(in: layout.meter)
            bottomBar(fixedLever: layout.fixedLever, rail: layout.layout.outer, mxFaceOffset: layout.mxFaceOffset)
                .scaleEffect(layout.gripScale)
                .placed(in: layout.grip)
                .background {
                    if layout.layout.outer {
                        MarkSurface(material: .metal).ignoresSafeArea(edges: .vertical).placed(in: layout.grip)
                    }
                }
            if loadingChamber == nil, showFirstRollMask, !model.isCapturing, let hole = tutorialHole, !needsCameraAccess,
               let frames = holeFrames[hole], !frames.isEmpty {
                TutorialSpotlight(frames: frames, hole: hole).id(replay)
            }
        }
        .coordinateSpace(name: "leatherBody")
    }

    private func closeReturningGuide(start: Bool) {
        guard model.answerReturningGuide(start: start) else { return }
        releaseSeen = true
        showingRelease = false
    }

    private func closeIntroduction(start: Bool) {
        guard model.isOnboarding else { showingRelease = false; return }
        UsageAnalytics.shared.finishIntroduction()
        UsageAnalytics.shared.record(start ? .guide_start : .guide_skip)
        if !start {
            model.skipGuide()
            if model.isOnboarding { return }
        }
        UserDefaults.standard.set(true, forKey: "halfcam.introduction.seen")
        releaseSeen = true
        model.guideIntroduction = false
        showingRelease = false
    }

    private func showNote(_ value: String) {
        showNote(value, teaching: false)
    }

    private func showNote(_ value: String, teaching: Bool) {
        teachingNote = teaching
        note = value
        noteTick += 1
        UIAccessibility.post(notification: .announcement, argument: value)
    }

    private var needsLoad: Bool { model.currentRoll == nil }

    // Privacy settings can be reset while a roll is still in the camera.
    private var needsCameraAccess: Bool {
        if model.isOnboarding && (needsDarkbox || needsRewind) { return false }
        return model.camera.cameraDenied || (!needsLoad && model.camera.cameraAccessPending)
    }

    private func requestCameraAccess() {
        guard !requesting else { return }
        if model.camera.cameraDenied {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            return
        }
        requesting = true
        Task { @MainActor in
            defer { requesting = false }
            if await model.camera.ensureAuthorized() { syncCamera() }
        }
    }

    private var needsWind: Bool {
        guard let roll = model.currentRoll else { return false }
        return roll.canWind && !model.isCapturing
    }

    private var needsShoot: Bool {
        model.currentRoll?.canShoot == true && !model.isCapturing
    }

    private var needsRewind: Bool {
        model.currentRoll?.canRewind == true
    }

    private var extraLocked: Bool { model.tutorialLocked }

    private var canAdjustEV: Bool {
        !extraLocked && model.currentRoll != nil && (!needsRewind || needsShoot)
    }

    private var needsDarkbox: Bool {
        model.tutorialLocked
            && model.currentRoll == nil
            && !model.darkboxRolls.isEmpty
    }

    private var showFirstRollMask: Bool {
        removal == nil && insertion == nil && extraLocked && opening == .camera && !needsCameraAccess
            && !showLoader
            && !model.showDarkbox
            && !model.showAlbum
            && !model.showSettings
            && !model.showDarkroom
    }

    // Keep reminders off the UIKit shutter and dial recognizers.
    @ViewBuilder private func guideReminder(_ disabled: Bool) -> some View {
        if disabled && tutorialHole != nil && !model.isCapturing {
            Color.clear.contentShape(Rectangle()).onTapGesture {
                if tutorialHole == .wind { coaching = true }
                replay += 1
                Haptics.shared.tick()
                UIAccessibility.post(notification: .announcement, argument: tutorialCaption)
            }.accessibilityHidden(true)
        }
    }

    private func guideAllowsTouch(_ holes: TutorialHole...) -> Bool {
        guard let tutorialHole else { return true }
        return holes.contains(tutorialHole)
    }

    private var tutorialHole: TutorialHole? {
        if showFirstRollMask {
            if model.isCapturing { return .shutter }
            if needsRewind { return .rewind }
            if needsDarkbox { return .darkbox }
            if needsLoad { return .load }
            if needsWind { return .wind }
            if needsShoot { return .shutter }
        }
        return nil
    }

    private var guideStep: Int {
        if needsDarkbox { return 4 }
        if needsRewind { return 4 }
        if needsLoad { return 1 }
        return model.currentRoll?.shotCount == 0 ? 2 : 3
    }

    private var lessonHeading: String {
        if tutorialHole == .load { return L("装入胶卷") }
        if model.isCapturing { return L("正在写入胶片…") }
        if needsDarkbox { return L("倒片完成") }
        if needsRewind { return L("胶卷拍完了") }
        if needsWind { return guideStep == 2 ? L("拍摄前，先过片") : L("第一张拍好了") }
        return guideStep == 2 ? L("拍第一张照片") : L("拍第二张照片")
    }

    private var tutorialCaption: String {
        styledCaption.replacingOccurrences(of: "**", with: "")
    }

    private var styledCaption: String {
        if tutorialHole == .load { return L("点左下角的「**装卷**」，自动装入教学胶卷。") }
        if model.isCapturing { return L("正在写入胶片…") }
        if needsDarkbox { return L("点左侧的**胶卷图标**，进入暗房冲洗照片。") }
        if needsRewind { return L("**顺时针**转动左上角的**倒片钮**一圈，把胶片收回胶卷里。") }
        if needsWind {
            if backwards { return L("方向反了，请**顺时针**转动。") }
            if windMisses >= 3 { return L("试着**快速顺时针拨动**，让转轮靠惯性转完。") }
            if windMisses > 0 { return L("中途松手会回弹。**手指别离开**，连续转一圈。") }
            return guideStep == 2 ? L("按住右下角的转轮，**顺时针转一圈**。") : L("再**顺时针转一圈**，过片后就能拍第二张。")
        }
        if needsShoot {
            return guideStep == 2 ? L("先拍一个场景。按下**红色快门**，画面会放在**左边**。") : L("靠近一点，拍个细节。再按**红色快门**，画面会放在**右边**。")
        }
        return ""
    }

    private var shouldShowWinderCoach: Bool {
        needsWind && ((showFirstRollMask && (guideStep == 2 || coaching || windMisses > 0 || backwards)) || emptyShutterFlash)
    }

    private var finderHint: String {
        if needsCameraAccess { return "" }
        if cameraBusy { return L("相机准备中，请重试") }
        if slowSave { return L("正在保存") }
        if rewindDoneFlash && (showFirstRollMask || reduceMotion || UIAccessibility.isVoiceOverRunning) { return L("已倒片") }
        if draggingEV { return String(format: "%+.1f EV", ev) }
        return note
    }

    private var frameStatus: String {
        if model.currentRoll?.canTryAnotherFrame == true { return L("可倒片，也可以再试着过片") }
        if model.currentRoll?.isFull == true {
            return model.hasSeenRewindHint && !showFirstRollMask ? L("胶卷已满，请倒片") : L("已拍满，请转动左上倒片钮")
        }
        if mxPending { return L("无需过片，再拍一次") }
        if needsWind { return L("请先过片") }
        if needsLoad { return L("请先装卷") }
        if needsCameraAccess { return L("打开相机权限") }
        if let roll = model.currentRoll { return L("第 \(roll.shotCount + 1) 格 · 可拍") }
        return ""
    }

    private func openLoaderIfAllowed() {
        guard removal == nil, model.currentRoll == nil, !requesting, !model.isCapturing else { return }
        if model.tutorialInProgress { openDarkroom(); return }
        if !model.isOnboarding {
            Haptics.shared.chrome()
            withAnimation(.easeOut(duration: 0.16)) { showLoader = true }
            return
        }
        if model.camera.cameraDenied {
            requestCameraAccess()
            return
        }
        requesting = true
        insertionTask = Task { @MainActor in
            defer { insertionTask = nil }
            defer { requesting = false }
            let allowed = await model.camera.ensureAuthorized()
            UsageAnalytics.shared.record(allowed ? .camera_allowed : .camera_denied)
            guard !Task.isCancelled, allowed, model.isOnboarding, model.currentRoll == nil else { return }
            defer { insertion = nil }
            Haptics.shared.chrome()
            guard await RollInsertion.play($insertion, reduced: reduceMotion, cassette: .init(film: lessonFilm), active: {
                scenePhase != .background && model.isOnboarding && model.currentRoll == nil
            }) else { return }
            let film = lessonFilm
            if await model.loadRoll(film: film, grain: film.grain, leak: .off, dateStamp: false,
                              capacity: AppConst.tutorialCapacity, isTutorial: true, needsLatchFeedback: insertion == nil) {
                if insertion != nil { wakingRoll = model.currentRollId }
                syncCamera()
            } else {
                Haptics.shared.failure()
            }
        }
    }

    private var rollStatus: some View {
        MarkDrawer(cancel: { showStatus = false }) {
            VStack(alignment: .leading, spacing: 12) {
                if let roll = model.currentRoll {
                    let film = FilmCatalog.recipe(id: roll.filmId)
                    let paper = roll.printStock
                    Text(film.name).font(.custom("Georgia-Bold", size: 21))
                    if assignmentsEnabled, let assignment = roll.photoAssignment {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(assignment.title, systemImage: "ticket").font(.headline)
                            if let prompt = roll.assignmentPrompt { Text(prompt).fixedSize(horizontal: false, vertical: true) }
                            if roll.shotCount < roll.capacity, assignment.prompt(at: roll.shotCount) != nil {
                                Button(roll.promptsPaused == true ? L("继续提示") : L("暂停提示")) {
                                    note = ""
                                    model.toggleAssignmentPrompts()
                                }.frame(minHeight: 44).accessibilityIdentifier("camera.assignment.pause")
                            }
                        }.foregroundStyle(MarkII.lightGold)
                    }
                    if let name = roll.albumName { Text(name) }
                    if !roll.labelInk.isEmpty {
                        RollTape(name: nil, ink: roll.labelInk, seed: roll.pickupSeed)
                            .frame(width: 180, height: 60)
                            .rotationEffect(.degrees(-1.5))
                            .padding(.vertical, 4)
                    }
                    Text(L("已拍 \(roll.shotCount) / \(roll.capacity) 格"))
                    Text(paper + "   ·   " + L("颗粒") + " " + roll.grain.title)
                        .foregroundStyle(MarkII.silver)
                    if needsShoot && !needsCameraAccess && !mxPending {
                        let pair = roll.shotCount / 2 + 1
                        Text(roll.shotCount.isMultiple(of: 2) ? L("第 \(pair) 对 · 左格待拍") : L("第 \(pair) 对 · 右格待拍"))
                            .foregroundStyle(MarkII.lightGold)
                    } else {
                        Text(frameStatus).foregroundStyle(MarkII.lightGold)
                    }
                } else {
                    Text(L("未装卷")).font(.headline)
                }
            }
            .foregroundStyle(MarkII.paper)
        } actions: {
            Button { Haptics.shared.chrome(); showStatus = false } label: { MarkAction(L("合上")) }
                .buttonStyle(.plain).accessibilityIdentifier("camera.status.close")
        }
    }

    private var unloadConfirm: some View {
        let remaining = model.currentRoll?.remaining ?? 0
        let shot = model.currentRoll?.shotCount ?? 0
        let effect = shot == 0 ? L("这卷还没拍，卸下后不会送入暗房。")
            : L("已拍 \(shot) 格，剩下 \(remaining) 格将作废。")
        return ChromeConfirm(
            title: L("卸下这卷？"),
            message: effect
                + (model.monthlyLimit == nil ? "" : "\n" + L("卸卷不会返还本月已使用的装卷额度。")),
            confirmTitle: L("卸卷"),
            confirm: {
                showUnload = false
                if unloadRollID == model.currentRollId { finishUnload(early: true) }
            },
            cancel: { showUnload = false }
        )
    }

    // Wait until the update sheet and membership presentation have both closed.
    private var locationActive: Bool {
        previewTrim == nil && scenePhase == .active && opening == .camera &&
            !model.isOnboarding && model.currentRoll?.isTutorial == false &&
            model.camera.previewing && !model.showDarkroom && !showLoader &&
            !model.showSettings && !model.showAlbum && !model.showDarkbox && !model.showPaywall
    }

    // A full-screen film picker stops the capture session. Keep the closed
    // glass over the real preview until it starts, with a bounded fallback
    // for denied access and interrupted sessions.
    @MainActor private func revealFinder(for id: UUID) async {
        let ready = await waitForFinder {
            #if targetEnvironment(simulator)
            true
            #else
            model.camera.previewing || needsCameraAccess || scenePhase != .active
            #endif
        }
        guard ready, wakingRoll == id else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.34)) {
            wakingRoll = nil
        }
    }

    private func syncCamera() {
        guard previewTrim == nil else { return }
        if scenePhase == .background || model.showDarkroom ||
            (!model.isCapturing && (showLoader || model.showSettings || model.showAlbum || model.showDarkbox || model.showPaywall)) {
            model.camera.stop()
        } else if scenePhase == .active {
            model.camera.start()
        }
    }

    private var rawBadge: some View {
        let active = model.camera.proRAWActive
        let shape = RoundedRectangle(cornerRadius: 3)
        return Text(verbatim: "ProRAW").font(HalfType.mono(11, weight: .bold))
            .strikethrough(!active)
            .foregroundStyle(active ? MarkII.lightGold : MarkII.silver)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(.black.opacity(0.76), in: shape)
            .overlay(shape.strokeBorder(MarkII.lightGold.opacity(active ? 0.65 : 0), lineWidth: 0.7))
            .accessibilityLabel(active ? "Apple ProRAW" : L("ProRAW 暂不可用，使用普通格式"))
            .accessibilityIdentifier("camera.proRAW")
    }

    private var canExplainReference: Bool {
        scenePhase == .active && !model.isCapturing && !showLoader && !showUnload &&
        !model.showDarkroom && !model.showSettings && !model.showAlbum &&
        !model.showDarkbox && !model.showPaywall && keepExposureID == nil &&
        !showStatus && !captureFailed && finderHint.isEmpty && model.feedback.current == nil
    }

    private func finderRim(finderW: CGFloat, finderH: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: HalfRadius.finder, style: .continuous)
                .fill(
                    LinearGradient(
                        stops: [.init(color: Color(hex: 0x94938c), location: 0),
                                .init(color: Color(hex: 0x575753), location: 0.22),
                                .init(color: Color(hex: 0x353535), location: 0.75),
                                .init(color: Color(hex: 0x716f69), location: 1)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: finderW + 18, height: finderH + 18)
                .overlay { ContactWear(part: .finder, finish: finishHistory.finish(trim)).equatable() }
                .overlay {
                    let rim = RoundedRectangle(cornerRadius: HalfRadius.finder, style: .continuous)
                    rim.inset(by: -1).stroke(Color(hex: 0x0a0908), lineWidth: 2)
                    rim.strokeBorder(LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0.15)],
                                                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.67), radius: 8, y: 5)
                .metalHighlight(RoundedRectangle(cornerRadius: HalfRadius.finder, style: .continuous).inset(by: 3.5),
                                lineWidth: 5, opacity: 0.36)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.black)
                .frame(width: finderW + 4, height: finderH + 4)
                .shadow(color: .white.opacity(0.45), radius: 0.6, y: 1)
        }
    }

    private func finderStack(finderW: CGFloat, finderH: CGFloat) -> some View {
        ZStack {
            finderRim(finderW: finderW, finderH: finderH)
            ViewfinderView(
                session: model.camera,
                hasFilm: previewTrim != nil || model.currentRoll != nil,
                hint: previewTrim == nil ? finderHint : "",
                grid: model.showsGrid && model.currentRoll != nil,
                mxReference: visibleReferenceID == nil ? nil : referenceImage,
                monochrome: model.currentRoll.map { FilmCatalog.recipe(id: $0.filmId).process == .bw } ?? false,
                showEmpty: !extraLocked && !pointToAlbum,
                trimPreview: previewTrim != nil,
                trail: trail,
                curtain: $curtain,
                allowTapFocus: !model.isCapturing && (!model.manualMode || model.focusAuto),
                cameraDenied: previewTrim == nil && needsCameraAccess,
                panelCovered: model.showAlbum || model.showSettings || model.showDarkbox,
                onEmptyTap: {
                    openLoaderIfAllowed()
                },
                onPermissionTap: {
                    requestCameraAccess()
                    Haptics.shared.chrome()
                }
            )
            .frame(width: finderW, height: finderH)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay {
                if previewTrim != nil || model.currentRoll != nil {
                    SurfaceReflection(material: .glass)
                }
            }
            .overlay(alignment: .bottom) {
                if model.currentRoll != nil && !needsCameraAccess && (!extraLocked || tutorialHole == .shutter) {
                    lensStops(width: finderW)
                        .padding(.bottom, 4)
                        .allowsHitTesting(!model.isCapturing)
                }
            }
            .overlay(alignment: .topLeading) {
                if mxActive && previewTrim == nil {
                    if let first = model.currentRoll?.pendingExposure, !needsCameraAccess {
                        Button {
                            referenceTipID = nil
                            seenReferenceTip = true
                            toggleReference(first.id)
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: "MX 2/2")
                                Image(systemName: visibleReferenceID == nil ? "eye.slash" : "eye")
                            }
                            .font(HalfType.mono(12, weight: .bold))
                            .foregroundStyle(MarkII.ink)
                            .padding(.horizontal, 7).padding(.vertical, 5)
                            .background(MarkII.lightGold, in: RoundedRectangle(cornerRadius: 3))
                            .padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isCapturing)
                        .accessibilityLabel(visibleReferenceID == nil ? L("显示首曝参考") : L("隐藏首曝参考"))
                        .accessibilityIdentifier("camera.mx.reference")
                        .task(id: canExplainReference ? first.id : nil) {
                            referenceTipID = nil
                            guard featureHints, canExplainReference, !seenReferenceTip, !Task.isCancelled else { return }
                            seenReferenceTip = true
                            referenceTipID = first.id
                            UIAccessibility.post(notification: .announcement, argument: L("轻点 MX 2/2，查看首曝参考"))
                            try? await Task.sleep(for: .seconds(4))
                            guard !Task.isCancelled else { return }
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                                referenceTipID = nil
                            }
                        }
                    } else if !mxPending {
                        Text(verbatim: "MX 1/2").font(HalfType.mono(11, weight: .bold))
                            .foregroundStyle(MarkII.lightGold)
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
                            .padding(8).allowsHitTesting(false)
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if let referenceTipID, referenceTipID == model.currentRoll?.pendingExposure?.id,
                   canExplainReference, previewTrim == nil, !needsCameraAccess {
                    MXReferenceTip(manual: manual, raw: model.proRAW && model.camera.proRAWSupported)
                        .allowsHitTesting(false).transition(.opacity)
                }
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    if model.proRAW, model.camera.proRAWSupported, model.currentRoll != nil,
                       previewTrim == nil, !needsCameraAccess, !showFirstRollMask {
                        rawBadge
                    }
                    if manual {
                        Text("M").font(HalfType.mono(11, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 3))
                    }
                }.padding(8).allowsHitTesting(false)
            }
            .overlay {
                if extraLocked && needsCameraAccess && opening == .camera {
                    VStack(spacing: 10) {
                        Text(L("试拍需要相机权限，开启后可继续。"))
                            .font(.footnote).multilineTextAlignment(.center)
                        Button(action: requestCameraAccess) { MarkAction(L("打开相机权限")) }
                            .accessibilityIdentifier("guide.permission")
                        Button(L("稍后继续")) { model.pauseGuide() }.frame(minHeight: 44)
                    }
                    .foregroundStyle(MarkII.paper).buttonStyle(.plain).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(MarkII.panel)
                } else if pointToAlbum {
                    if needsLoad {
                        Color.black.opacity(0.58).allowsHitTesting(false)
                    }
                    VStack {
                        Spacer()
                        HStack {
                            Text(L("点计数器右边的相册图标，找到冲洗好的照片。"))
                                .font(.footnote.weight(.medium)).foregroundStyle(MarkII.paper)
                                .accessibilityIdentifier("album.coach.entry")
                            Button {
                                model.markAlbumHint()
                                model.albumLessonID = nil
                            } label: {
                                Image(systemName: "xmark").frame(width: 44, height: 44)
                            }.buttonStyle(.plain).foregroundStyle(MarkII.silver)
                                .accessibilityLabel(L("关闭"))
                        }
                        .padding(.leading, 12).padding(.vertical, 4)
                        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 9))
                        .padding(12)
                    }
                } else if showFirstRollMask {
                    FilmLesson(step: guideStep, heading: lessonHeading, title: styledCaption,
                               action: tutorialHole, link: filmLink)
                        .disabled(requesting)
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                }
            }
        }
        .background(holeAnchor(.finder))
    }

    private func lensStops(width: CGFloat) -> some View {
        let row = HStack(spacing: 0) {
            ForEach(model.camera.lensStops) { stop in
                let on = abs(model.camera.currentZoom - stop.factor) < 0.08
                Button {
                    guard !on else { return }
                    model.camera.setZoom(stop.factor)
                    Haptics.shared.tick()
                } label: {
                    VStack(spacing: 1) {
                        Text(stop.zoomLabel).font(HalfType.mono(on ? 12 : 11, weight: on ? .bold : .medium))
                        Text(stop.mmLabel).font(HalfType.mono(8)).opacity(on ? 0.72 : 0.68)
                    }
                    .foregroundStyle(on ? MarkII.ink : .white)
                    .frame(width: on ? 44 : 40, height: 32)
                    .background(on ? MarkII.paper : .black.opacity(0.66), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.6))
                    .frame(width: CameraLayout.stopWidth, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .id(stop.id)
            }
        }
        let available = max(1, width - 2 * CameraLayout.lensInset)
        let stopsWidth = CGFloat(model.camera.lensStops.count) * CameraLayout.stopWidth
        return ZStack(alignment: .bottomLeading) {
            Group {
                if stopsWidth > available {
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) { row }
                            .frame(width: available, height: 44)
                            .onChange(of: model.camera.currentZoom, initial: true) { _, factor in
                                reader.scrollTo(factor, anchor: .center)
                            }
                    }
                } else { row }
            }
            .frame(maxWidth: .infinity)
            if model.camera.macroControlVisible && model.focusAuto {
                Button {
                    model.setAutoMacro(!model.autoMacro)
                    Haptics.shared.chrome()
                } label: {
                    Image(systemName: "camera.macro")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(model.camera.macroLocked ? Color.white : Color(hex: 0xffda3f))
                        .frame(width: 28, height: 28)
                        .overlay {
                            if model.camera.macroLocked {
                                Capsule().fill(Color.white).frame(width: 21, height: 1.8)
                                    .background(Capsule().fill(Color.black).padding(-1))
                                    .rotationEffect(.degrees(45))
                            }
                        }
                        .background(.black.opacity(0.55), in: Circle())
                        .overlay(Circle().strokeBorder(model.camera.macroLocked ? .white.opacity(0.25) : .yellow.opacity(0.65)))
                        .frame(width: CameraLayout.macroTarget, height: CameraLayout.macroTarget).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.autoMacro ? L("关闭自动微距") : L("开启自动微距"))
                .padding(.leading, CameraLayout.lensInset)
                .padding(.bottom, CameraLayout.macroLift(width: width, stops: model.camera.lensStops.count))
            }
        }
        .animation(nil, value: model.camera.macroControlVisible)
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            rewindCrank.allowsHitTesting(guideAllowsTouch(.rewind))
                .overlay { guideReminder(!guideAllowsTouch(.rewind)) }
            Spacer(minLength: 2)
            nameplate.allowsHitTesting(guideAllowsTouch() && !model.isCapturing)
                .accessibilityHidden(!guideAllowsTouch() || model.isCapturing)
                .overlay { guideReminder(true) }
            Spacer(minLength: 2)
            if extraLocked {
                Button { Haptics.shared.latch(); model.guideMenu = true } label: {
                    CameraKnob {
                        Image(systemName: "pause.fill").font(.system(size: 17, weight: .medium))
                            .foregroundStyle(MarkII.paper)
                    }
                }
                    .buttonStyle(.plain).frame(width: 60).accessibilityLabel(L("暂停引导"))
                    .disabled(model.isCapturing || requesting).accessibilityIdentifier("guide.pause")
            } else {
                flashLamp.frame(width: 60)
            }
        }.frame(height: 60)
    }

    private var canHintPlate: Bool {
        previewTrim == nil && !seenPlate && !showingRelease && !canShowRelease && !model.isOnboarding && !extraLocked &&
        scenePhase == .active && showsMetalHighlights && !model.showPaywall && !model.showDarkroom &&
        needsLoad && !needsCameraAccess && !model.isCapturing
    }

    private var nameplate: some View {
        let loaded = (removal?.roll ?? model.currentRoll).map { FilmCatalog.recipe(id: $0.filmId).name }
        let title = (insertion?.phase == .locked ? insertion?.film.name : nil) ?? loaded ?? "NO FILM"
        return Button {
            guard !extraLocked else { return }
            InteractionMonitor.shared.begin(.settings)
            seenPlate = true
            withAnimation(HalfMotion.panel) { model.showSettings = true }
            Haptics.shared.tick()
        } label: {
            MarkPlate(title: title, tier: trim, film: true, width: 146, serial: model.bodyHistory.serial(trim),
                      wear: finishHistory.finish(trim, surface: .plate))
                .overlay {
                    BodyWear(finish: finishHistory.finish(trim, surface: .plate),
                             serial: model.bodyHistory.serial(trim), plate: true).equatable()
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(MarkII.lightGold, lineWidth: 1)
                        .shadow(color: MarkII.lightGold, radius: 4)
                        .opacity(plateLit ? 0.95 : 0).allowsHitTesting(false)
                }
                .frame(height: 46).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .task(id: canHintPlate) {
            plateLit = false
            guard canHintPlate else { return }
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, canHintPlate else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) { plateLit = true }
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45)) { plateLit = false }
            seenPlate = true
        }
        .accessibilityLabel(L("机身设置")).accessibilityValue(title + ", " + L("机身编号") + " " + model.bodyHistory.serial(trim))
        .accessibilityIdentifier("camera.settings")
    }

    private var rewindCrank: some View {
        RewindControl(link: filmLink, finish: finishHistory.finish(trim, .rewind),
                      active: needsRewind && !model.isCapturing, complete: finishRewind,
                      frames: (model.currentRoll?.shotCount ?? 0) + (model.currentRoll?.armed == true ? 1 : 0),
                      capacity: model.currentRoll?.frameLimit ?? 1, armed: model.currentRoll?.armed == true,
                      coach: model.currentRoll?.isFull == true && (showFirstRollMask || !model.hasSeenRewindHint || rewindHint),
                      replay: replay, automaticTurn: removal?.turn ?? 0)
            .onChange(of: model.currentRoll?.isFull) { old, full in
                guard old == false, full == true, previewTrim == nil else { return }
                Soundboard.shared.play("lever")
                Haptics.shared.chrome()
            }
            .background(holeAnchor(.rewind))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if needsRewind { finishRewind() } }
            .accessibilityIdentifier("camera.rewind")
            .disabled(!needsRewind || model.isCapturing)
            .accessibilityHidden(!needsRewind)
    }

    private var removalChamber: FilmChamber? {
        guard let removal else { return nil }
        let roll = removal.roll
        return FilmChamber(phase: removal.stage.door, film: FilmCatalog.recipe(id: roll.filmId),
                           name: roll.albumName, ink: roll.labelInk, seed: roll.id.paperSeed,
                           removal: removal.stage)
    }

    private func finishRewind() { finishUnload(early: false) }

    private func finishUnload(early: Bool) {
        guard removal == nil, !model.isCapturing, let roll = model.currentRoll,
              early ? model.canUnloadEarly : roll.canRewind else { return }
        rewindHint = false
        Soundboard.shared.fadeOut("rewind")
        if early {
            model.forceUnload()
        } else {
            model.markRewindHint()
            PerformanceTrace.measure("RewindCommit") { model.rewind() }
        }
        guard model.currentRollId == nil else {
            filmLink.rewindProgress = 0
            Haptics.shared.failure()
            return
        }
        if !early {
            Soundboard.shared.play("unspool")
            Haptics.shared.rewindComplete()
        }
        guard !reduceMotion, scenePhase == .active else {
            if early {
                Soundboard.shared.play("doorLock")
                Haptics.shared.closeFilmBack()
            } else { flashRewindDone() }
            return
        }
        removal = RollRemoval(roll: roll)
    }

    private func endRemoval() {
        guard removal != nil else { return }
        Soundboard.shared.stop("rewind")
        removal = nil
    }

    @MainActor private func playRemoval(_ snapshot: RollRemoval) async {
        func active() -> Bool {
            !Task.isCancelled && removal?.roll.id == snapshot.roll.id &&
                scenePhase != .background && !reduceMotion && model.currentRollId == nil
        }
        func move(_ stage: RollRemoval.Stage, _ animation: Animation) async -> Bool {
            guard active() else { return false }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                withAnimation(animation, completionCriteria: .removed) {
                    removal?.stage = stage
                } completion: { done.resume() }
            }
            return active()
        }
        defer { if removal?.roll.id == snapshot.roll.id { endRemoval() } }
        do {
            // Present the closed back before starting the first mechanical movement.
            try await Task.sleep(for: .milliseconds(35))
            guard active() else { return }
            if snapshot.automatic {
                withAnimation(.easeInOut(duration: 0.35)) { removal?.stage = .winding }
                for _ in 0..<5 {
                    Soundboard.shared.followRewind(speed: 12, load: 0.5)
                    Haptics.shared.tooth(speed: 9, load: 0.35)
                    try await Task.sleep(for: .milliseconds(70))
                    guard active() else { return }
                }
                Soundboard.shared.fadeOut("rewind")
            }
            Soundboard.shared.play("unlatch")
            Haptics.shared.latch()
            guard await move(.released, .easeOut(duration: 0.055)),
                  await move(.open, .easeInOut(duration: 0.245)) else { return }
            Soundboard.shared.play("eject")
            Haptics.shared.cassetteSeat()
            guard await move(.lifted, .easeOut(duration: 0.115)),
                  await move(.out, .timingCurve(0.42, 0, 0.77, 0.66, duration: 0.29)) else { return }
            try await Task.sleep(for: .milliseconds(45))
            guard await move(.closing, .timingCurve(0.41, 0.02, 0.71, 0.70, duration: 0.295)) else { return }
            Soundboard.shared.play("doorLock")
            Haptics.shared.closeFilmBack()
            counterKick = 0.78
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) { counterKick = 0 }
            guard await move(.locked, .easeOut(duration: 0.055)) else { return }
            try await Task.sleep(for: .milliseconds(100))
            if active(), snapshot.roll.canRewind { flashRewindDone() }
        } catch { return }
    }

    private func flashRewindDone() {
        rewindDoneFlash = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(980))
            rewindDoneFlash = false
        }
    }

    private var canTeachControl: Bool {
        featureHints && canExplainReference && showsMetalHighlights && !needsCameraAccess &&
        opening == .camera && !showingRelease && previewTrim == nil && !extraLocked &&
        !model.isOnboarding && model.currentRoll?.isTutorial == false && !mxActive && !shutterDown
    }

    private var flashLamp: some View {
        Button {
            model.toggleFlash()
            if model.flashOn && !flashExplained && canTeachControl {
                model.markFlashHint()
                flashExplained = true
                showNote(L("按快门时闪光，再点一次关闭。"), teaching: true)
            }
            Soundboard.shared.play("lever")
            Haptics.shared.detent()
        } label: {
            CameraLamp(lit: model.flashOn)
        }
        .buttonStyle(.plain)
        .opacity(extraLocked ? 0.45 : 1)
        .allowsHitTesting(!model.isCapturing && !extraLocked && guideAllowsTouch(.flash))
        .background(holeAnchor(.flash))
        .overlay {
            FeatureOutline("flash", eligible: canTeachControl && !flashExplained && !model.flashOn &&
                           needsWind && model.currentRoll?.shotCount == 0, radius: 32)
        }
        .accessibilityLabel(L("补光"))
        .accessibilityValue(model.flashOn ? L("开") : L("关"))
        .accessibilityIdentifier("camera.flash")
    }

    private func finishSingleExposure(_ id: UUID) async {
        guard keepExposureID == id else { return }
        keepExposureID = nil
        if await model.keepFirstExposure(id) {
            mxRollID = nil
            Haptics.shared.latch()
            showNote(frameStatus)
        } else {
            showNote(L("拍摄未保存，请重试"))
        }
    }

    private func hideReference() {
        referenceID = nil
        referenceImage = nil
    }

    private func toggleReference(_ id: UUID) {
        guard !model.isCapturing, model.currentRoll?.pendingExposure?.id == id else { return }
        if referenceID == id { hideReference() } else { referenceID = id }
        Haptics.shared.tick()
    }

    private func toggleMX() {
        guard needsShoot else { showNote(frameStatus); return }
        Haptics.shared.latch()
        if let first = model.currentRoll?.pendingExposure {
            seenReferenceTip = true
            referenceTipID = nil
            note = ""
            keepExposureID = first.id
        } else {
            mxRollID = mxActive ? nil : model.currentRollId
            let firstUse = mxActive && !openedMX
            if mxActive { openedMX = true }
            if firstUse && featureHints {
                showNote(L("同一格拍两次。先拍轮廓，再拍纹理。"), teaching: true)
            } else {
                showNote(mxActive ? L("双曝已开启") : L("单次曝光"))
            }
        }
    }

    private func mxKey(faceOffset: CGFloat?) -> some View {
        let showLamp = canTeachControl && !openedMX && needsShoot
        return Button {
            if needsShoot { model.bodyHistory.touch(.mx, on: trim) }
            toggleMX()
        } label: {
            MXKey(finish: finishHistory.finish(trim, .mx), active: mxActive, faceOffset: faceOffset, showLamp: showLamp)
                .opacity(needsShoot || mxActive ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(model.isCapturing || extraLocked || model.currentRoll?.isTutorial == true)
        .accessibilityLabel(L("MX 双重曝光"))
        .accessibilityHint(showLamp ? L("新功能") : "")
        .accessibilityAddTraits(mxActive ? .isSelected : [])
        .accessibilityValue(mxPending ? L("无需过片，再拍一次") : (mxActive ? L("双曝已开启") : L("单次曝光")))
        .accessibilityIdentifier("camera.mx")
    }

    private func counterRow(_ layout: CameraLayout) -> some View {
        GeometryReader { geo in
            let fixedLever = layout.fixedLever
            let keyInset = layout.keyInset
            let upperLever = manual && !fixedLever
            let height = geo.size.height
            let zoom: CGFloat = height >= 120 && (fixedLever || geo.size.width >= 326) ? 1.16 : 1
            let stripHeight = CameraLayout.stripHeight(height)
            let gap = min(15, max(2, height - 44 * zoom - stripHeight))
            let readoutWidth: CGFloat = 46 * 2 + 100 + 6 * 2
            let clearance = 88 + keyInset + readoutWidth * zoom / 2 - geo.size.width / 2
            VStack(spacing: gap) {
                HStack(spacing: 6) {
                    darkboxWindow
                    counter
                    albumWindow
                }
                // Only the full-width manual strip needs the lever in the upper row.
                .scaleEffect(zoom)
                .frame(width: readoutWidth * zoom, height: 44 * zoom)
                .offset(x: upperLever ? max(0, clearance) : 0)
                if manual {
                    ManualStrip(height: stripHeight, hint: showNote)
                        .allowsHitTesting(!model.isCapturing && guideAllowsTouch())
                } else {
                    Button(action: resetEV) {
                        Text(String(format: "%+.1f EV", ev)).font(HalfType.mono(zoom > 1 ? 14 : 12))
                            .foregroundStyle(abs(ev) < 0.01 ? MarkII.paper : MarkII.lightGold)
                            .padding(.top, 18)
                            .frame(width: 98, height: stripHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .top) { halfWindows.padding(.top, 4) }
                    .disabled(model.isCapturing || extraLocked)
                    .accessibilityLabel("EV")
                    .accessibilityValue(String(format: "%+.1f", ev))
                    .accessibilityHint(L("曝光归零"))
                    .accessibilityAdjustableAction { direction in
                        guard canAdjustEV, !model.isCapturing, !captureFailed else { return }
                        let current = Int((ev * 3).rounded())
                        let next = current + (direction == .increment ? 1 : -1)
                        guard (-6...6).contains(next) else { return }
                        model.setEV(Float(next) / 3)
                        model.bodyHistory.dragEV(trim, upward: next > current)
                        model.markEVHint()
                        Soundboard.shared.play("dial")
                        Haptics.shared.dialStep(zero: next == 0)
                    }
                    .accessibilityIdentifier("camera.ev")
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay(alignment: .leading) {
                if !fixedLever {
                    let rowCenter = upperLever ? -(stripHeight + gap) / 2 : (44 * zoom + gap) / 2
                    amLever.offset(x: keyInset + 1, y: rowCenter)
                }
            }
        }
    }

    private func openDarkroom() {
        guard guideAllowsTouch(.darkbox), !model.isCapturing, !model.showDarkbox else { return }
        InteractionMonitor.shared.begin(.darkbox)
        withAnimation(HalfMotion.heavyDrawer) { model.showDarkbox = true }
        model.markDarkboxHint()
        Haptics.shared.latch()
    }

    private var darkboxWindow: some View {
        let rolls = model.darkboxRolls
        let waiting = rolls.filter { $0.state == .waiting }
        let ticking = !waiting.isEmpty && scenePhase == .active && showsMetalHighlights &&
            !model.showPaywall && !model.showDarkroom
        let interval: TimeInterval = waiting.contains(where: \.isTutorial) ? 1 : 5
        return TimelineView(.animation(minimumInterval: interval, paused: !ticking)) { context in
            let signal = LabSignal.resolve(rolls, now: ticking ? context.date : .now)
            Button(action: openDarkroom) {
                ReadoutSymbol(kind: .lab(signal))
                    .overlay(alignment: .topTrailing) {
                        if signal == .ready {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(MarkII.lightGold, MarkII.ink)
                                .background(MarkII.ink, in: Circle())
                                .accessibilityHidden(true)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("暗房"))
            .accessibilityValue(signal.description)
            .accessibilityIdentifier("camera.lab")
        }
        .simultaneousGesture(DragGesture(minimumDistance: 12, coordinateSpace: .global).onEnded { value in
            if value.translation.height < -24 && -value.translation.height > abs(value.translation.width) { openDarkroom() }
        })
        .disabled(!guideAllowsTouch(.darkbox) || model.isCapturing)
        .background(holeAnchor(.darkbox))
        .overlay { guideReminder(!guideAllowsTouch(.darkbox)) }
    }

    private var pointToAlbum: Bool {
        !model.hasSeenAlbumHint && !model.isOnboarding && !model.showAlbum && !model.showDarkroom &&
        !model.showDarkbox && !model.showSettings && !showLoader && !showingRelease && !model.isCapturing &&
        (model.albumLessonID != nil || model.currentRoll == nil) && !model.albumRolls.isEmpty
    }

    private var albumWindow: some View {
        Button {
            InteractionMonitor.shared.begin(.album)
            withAnimation(HalfMotion.panel) { model.showAlbum = true }
            model.markAlbumHint()
            Haptics.shared.chrome()
        } label: {
            ReadoutSymbol(kind: .album(empty: !model.albumRolls.contains { !$0.frames.isEmpty }))
        }
        .buttonStyle(.plain)
        .allowsHitTesting(guideAllowsTouch() && !model.isCapturing)
        .accessibilityHidden(!guideAllowsTouch() || model.isCapturing)
        .accessibilityLabel(L("相册")).accessibilityIdentifier("camera.album")
        .overlay { if pointToAlbum { TutorialOutline(radius: 5) } }
        .overlay { guideReminder(true) }
    }

    private var halfWindows: some View {
        HalfWindows(active: needsShoot ? (model.currentRoll?.shotCount ?? 0) % 2 : nil, compact: manual)
    }

    private var currentPrompt: String? {
        assignmentsEnabled ? model.currentRoll?.assignmentPrompt : nil
    }

    private var counter: some View {
        let capacity = removal?.roll.capacity ?? model.currentRoll?.capacity
        // In M the half-frame lamps already balance the trailing capacity.
        let readoutOffset: CGFloat = !manual && capacity != nil ? -4.5 : 0
        return Button {
            showStatus = true
            Haptics.shared.chrome()
        } label: {
            SevenSegment(text: removal?.stage == .locked ? "00" : (removal?.roll.counter ?? model.counterText))
                .offset(y: reduceMotion ? 0 : counterKick * -3)
                .frame(width: 94, height: 40)
                .overlay(alignment: .leading) {
                    if manual { halfWindows.padding(.leading, 7) }
                }
                .overlay(alignment: .trailing) {
                    if let cap = capacity {
                        HStack(spacing: 1) {
                            Capsule().fill(Color(hex: 0xdc734d)).frame(width: 1, height: 12)
                                .rotationEffect(.degrees(17)).frame(width: 4)
                            SevenSegment(text: String(cap), small: true).scaleEffect(0.49)
                                .frame(width: cap < 10 ? 7.5 : 16.5, height: 13)
                        }
                        .opacity(0.90).padding(.trailing, 6).offset(y: 6)
                    }
                }
                .offset(x: readoutOffset)
                .background(ReadoutBezel(led: true))
                .overlay { CounterCover() }
                .overlay(alignment: .topTrailing) {
                    if currentPrompt != nil {
                        Image(systemName: "ticket.fill").font(.system(size: 11))
                            .foregroundStyle(MarkII.lightGold).offset(x: 2, y: -2)
                    }
                }
                .frame(width: 100, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(extraLocked || model.isCapturing)
        .accessibilityLabel(L("当前胶卷"))
        .accessibilityValue(model.counterText + " / " + (model.currentRoll.map { String($0.capacity) } ?? "–") + " " + frameStatus)
        .accessibilityHint(currentPrompt ?? "")
        .accessibilityIdentifier("camera.counter")
    }

    private func bottomBar(fixedLever: Bool, rail: Bool, mxFaceOffset: CGFloat?) -> some View {
        GeometryReader { geo in
            let flow = rail ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            let scale: CGFloat = !rail && geo.size.height < 98 ? 0.93 : 1
            flow {
                VStack(spacing: rail ? 0 : CameraLayout.leverGap) {
                    if fixedLever { amLever }
                    mxKey(faceOffset: mxFaceOffset)
                    backCover
                }
                .frame(width: 88)
                Spacer(minLength: 0)
                ZStack {
                    shutterButton
                    if draggingEV {
                        evMeter.offset(x: -54).allowsHitTesting(false)
                    }
                }
                .frame(width: 88, height: 88)
                .scaleEffect(scale)
                .allowsHitTesting(guideAllowsTouch(.shutter, .ev) || tutorialHole == .wind)
                .opacity(guideAllowsTouch(.shutter) ? 1 : 0.68)
                .overlay { guideReminder(!guideAllowsTouch(.shutter, .wind)) }
                Spacer(minLength: 0)
                ZStack {
                    advanceWheel
                    if showFirstRollMask && needsWind {
                        WindLessonRing(link: filmLink, showArrow: shouldShowWinderCoach, misses: windMisses, replay: replay)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    } else if shouldShowWinderCoach {
                        WinderCoachMark(diameter: 86).allowsHitTesting(false)
                    }
                }
                .frame(width: 88, height: 88)
                .scaleEffect(scale)
                .opacity(guideAllowsTouch(.wind) ? 1 : 0.57)
                .background(holeAnchor(.wind))
                .allowsHitTesting(guideAllowsTouch(.wind))
                .contentShape(Circle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("顺时针过片"))
                .accessibilityHint(showFirstRollMask ? tutorialCaption : "")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { advanceFilm() }
                .accessibilityHidden(!needsWind)
                .accessibilityIdentifier("camera.wind")
                .overlay { guideReminder(!guideAllowsTouch(.wind)) }
            }
            .frame(width: geo.size.width, height: rail ? min(geo.size.height - 60, 422) : geo.size.height)
            .position(x: geo.size.width / 2, y: geo.size.height / 2 + (rail ? 20 : 0))
        }
    }

    private func advanceFilm(_ sector: Int? = nil, travel: [Int] = [], impact: CGFloat = 0.5) {
        guard needsWind else { return }
        filmLink.touching = false
        filmLink.travel = 0
        // Advancing after a partial optional rewind starts a new physical cycle.
        if filmLink.rewinding { filmLink.rewindProgress = 0 }
        model.wind(sector: sector, travel: travel, impact: impact)
        if model.counterText.hasPrefix("+") { showNote(model.counterText) }
        else if let prompt = currentPrompt { showNote(prompt) }
        guard !reduceMotion else { return }
        counterKick = 0.62 + impact * 0.48
        withAnimation(.spring(response: 0.18, dampingFraction: 0.86)) { counterKick = 0 }
        trail = 0
        withAnimation(.linear(duration: 0.08)) { trail = 1 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            trail = 0
        }
    }

    private var backCover: some View {
        Button {
            if needsLoad || model.canUnloadEarly { model.bodyHistory.touch(.latch, on: trim) }
            if needsRewind {
                rewindHint = model.currentRoll?.isFull == true
                showNote(needsShoot ? L("可拍摄，也可倒片") : frameStatus)
                Haptics.shared.tick()
            } else if needsLoad {
                openLoaderIfAllowed()
            } else if !model.strictMode && mxPending {
                toggleMX()
            } else if model.canUnloadEarly {
                Haptics.shared.latch()
                unloadRollID = model.currentRollId
                showUnload = true
            } else {
                showNote(L("未拍满前不允许卸卷"))
                Haptics.shared.empty()
            }
        } label: {
            BackLatch(finish: finishHistory.finish(trim, .latch), empty: needsLoad, dim: !needsLoad && !needsRewind && !model.canUnloadEarly, tier: trim)
        }
        .buttonStyle(.plain)
        .disabled(model.isCapturing || requesting)
        .allowsHitTesting(needsRewind ? guideAllowsTouch(.rewind) : guideAllowsTouch(.load))
        .background(holeAnchor(.load))
        .accessibilityIdentifier("camera.latch")
    }

    private var evMeter: some View {
        VStack(spacing: 3) {
            ForEach([2, 1, 0, -1, -2], id: \.self) { step in
                Circle()
                    .fill(evTickOn(step) ? Color.white : Color(white: 0.35))
                    .frame(width: step == 0 ? 6 : 4, height: step == 0 ? 6 : 4)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
        .background(Color.black.opacity(0.45))
        .clipShape(Capsule())
    }

    private func evTickOn(_ step: Int) -> Bool {
        let current = Int((ev * 3).rounded())
        if step == 0 { return current == 0 }
        if step > 0 { return current >= step * 3 }
        return current <= step * 3
    }

    private var shutterButton: some View {
        let history = finishHistory
        let rim = history.finish(trim, surface: .shutter)
        let cap = history.shutterFinish(trim)
        return ZStack {
            Circle().fill(MarkII.chrome).frame(width: 82, height: 82)
                .overlay {
                    if trim == .lifetime {
                        Circle().strokeBorder(MarkII.brass, lineWidth: 5)
                    }
                }
                .metalHighlight(Circle(), lineWidth: 2.5, opacity: 0.38 + 0.4 * rim.level)
                .overlay { ContactWear(part: .rim, finish: rim).equatable() }
                .shadow(color: .black, radius: 3, y: 3)
            Circle().fill(Color(hex: 0x100e0e)).frame(width: 71, height: 71)
                .overlay(Circle().strokeBorder(LinearGradient(colors: [.black, Color(white: 0.28)],
                                                              startPoint: .top, endPoint: .bottom), lineWidth: 1.1))
            Circle()
                .fill(RadialGradient(colors: [Color(hex: 0xff7259), Color(hex: 0xe62e1e),
                                              Color(hex: 0xc7140b), Color(hex: 0x770905)],
                                     center: UnitPoint(x: 0.35, y: 0.21), startRadius: 0, endRadius: 49))
                .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                .frame(width: 61, height: 61)
                .overlay { SurfaceReflection(material: .lacquer, finish: cap) }
                .overlay { ContactWear(part: .shutter, finish: cap).equatable() }
                .modifier(ShutterTravel(pressed: shutterDown, firing: model.isCapturing && !saving,
                                        stroke: $shutterStroke, session: model.camera,
                                        inspecting: inspectionDetail == .controls, armed: needsShoot))
            ShutterHitView(
                allowEV: canAdjustEV,
                onDown: { zone in
                    shutterZone = zone
                    shutterDown = true
                },
                onPress: pressShutter,
                onRelease: {
                    shutterZone = nil
                    if !model.isCapturing { shutterDown = false }
                },
                onEVChanged: { translation in
                    if extraLocked { return }
                    shutterDown = false
                    if !draggingEV {
                        draggingEV = true
                        evAtStart = ev
                        lastEVTick = Int((ev * 3).rounded())
                    }
                    let raw = evAtStart + Float(-translation) / 22
                    var next = (raw * 3).rounded() / 3
                    next = min(2, max(-2, next))
                    if abs(next) < 0.12 { next = 0 }
                    let tick = Int((next * 3).rounded())
                    guard tick != lastEVTick else { return }
                    lastEVTick = tick
                    Soundboard.shared.play("dial")
                    Haptics.shared.dialStep(zero: next == 0)
                    model.setEV(next)
                },
                onEVEnded: {
                    guard draggingEV else { return }
                    draggingEV = false
                    if ev != evAtStart { model.bodyHistory.dragEV(trim, upward: ev > evAtStart) }
                    model.markEVHint()
                },
                canResetEV: { false },
                onResetEV: resetEV
            )
            .frame(width: 76, height: 76)
            .allowsHitTesting(!model.isCapturing)
        }
        .background(holeAnchor(.shutter, .ev))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(voiceOver || !canAdjustEV ? L("快门") : L("快门，上下滑动调曝光"))
        .accessibilityValue(frameStatus)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { pressShutter(trace: PerformanceTrace.makeID()) }
        .accessibilityIdentifier("camera.shutter")
    }

    private func resetEV() {
        model.setEV(0)
        Soundboard.shared.play("lever")
        Haptics.shared.detent(zero: true)
    }

    private func dismissCaptureFailure() {
        captureFailureMessage = nil
    }

    private func pressShutter(trace: OSSignpostID) {
        guard !model.isCapturing, !captureFailed else { return }
        guard let roll = model.currentRoll, roll.canShoot else {
            Soundboard.shared.play("empty")
            Haptics.shared.empty()
            // Keep the first missed advance quiet once the wheel is familiar.
            let repeatMiss = missedWindFrame == model.currentRollId && missedWindCount == model.currentRoll?.shotCount
            if !needsWind || !model.hasCompletedOnboarding || model.bodyHistory.advances(model.tier) == 0 ||
                repeatMiss || reduceMotion || UIAccessibility.isVoiceOverRunning {
                showNote(frameStatus)
            }
            if needsWind {
                UsageAnalytics.shared.record(repeatMiss ? .wind_repeat : .wind_missed)
                if showFirstRollMask { replay += 1; coaching = true }
                missedWindFrame = model.currentRollId
                missedWindCount = model.currentRoll?.shotCount ?? -1
            }
            emptyShutterFlash = needsWind
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                emptyShutterFlash = false
            }
            shutterDown = false
            return
        }
        guard !needsCameraAccess else {
            shutterDown = false
            if model.camera.cameraAccessPending { requestCameraAccess() }
            else { Haptics.shared.failure() }
            return
        }
        note = ""
        model.isCapturing = true
        saving = false
        cameraBusy = false
        let firstPass = mxActive && roll.pendingExposure == nil && !roll.isTutorial
        let position = roll.isTutorial ? nil : CaptureLocation.shared.snapshot()
        let zone = shutterZone
        let wear = Float(FinishWear.depth(model.bodyHistory.wear(trim)))
        releaseAt = nil
        let rate = 1 - wear * 0.035 + (trim == .free ? 0.014 : trim == .yearly ? -0.012 : 0)
        model.camera.capture(trace: trace, onRejected: {
            model.isCapturing = false
            shutterDown = false
            cameraBusy = true
            Haptics.shared.empty()
        }, onExposureBegan: {
            var hard = Transaction()
            hard.disablesAnimations = true
            withTransaction(hard) { curtain = 1 }
            shutterStroke = ProcessInfo.processInfo.systemUptime
            releaseAt = shutterStroke
            PerformanceTrace.event("ShutterReleaseFeedback", id: trace)
            Soundboard.shared.play("release", rate: rate)
            Haptics.shared.shutterRelease(wear: wear)
        }, onExposureEnded: {
            saving = true
            shutterDown = false
            // Only the feedback has a minimum mechanical travel time. Never defer capture.
            let now = ProcessInfo.processInfo.systemUptime
            let delay = releaseAt.map { max(0, 0.022 - (now - $0)) } ?? 0
            PerformanceTrace.event("ShutterCatchScheduled", id: trace)
            openCurtain(after: delay)
            Soundboard.shared.play("shutter", rate: rate, delay: delay)
            Haptics.shared.shutterCatch(wear: wear, delay: delay)
            releaseAt = nil
        }, completion: { data in
            openCurtain()
            Task { await finishShutter(data, roll: roll, firstPass: firstPass, trace: trace, zone: zone, position: position) }
        })
    }

    private func openCurtain(after delay: TimeInterval = 0) {
        guard curtain > 0.001 else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.084).delay(delay)) { curtain = 0 }
    }

    private func finishShutter(_ data: Data?, roll: Roll, firstPass: Bool, trace: OSSignpostID, zone: Int?, position: Frame.Position?) async {
        let willFill = !firstPass && roll.shotCount + 1 >= roll.frameLimit
        var shotSaved = false
        if let data, await model.commitShot(data, rollId: roll.id, doubleExposure: firstPass, zone: zone, position: position) {
            shotSaved = true
            mxRollID = nil
            if firstPass {
                if model.bodyHistory.doubles(model.tier) == 0 || UIAccessibility.isVoiceOverRunning {
                    showNote(L("无需过片，再拍一次"))
                }
            } else {
                if roll.pendingExposure != nil {
                    Haptics.shared.latch()
                    if !willFill && (model.bodyHistory.doubles(model.tier) <= 1 || UIAccessibility.isVoiceOverRunning) {
                        showNote(L("双曝完成，请过片"))
                    }
                }
                animateCounter()
            }
            if model.hasCompletedOnboarding {
                model.markEVHint()
            }
        } else {
            if data != nil { PerformanceTrace.event("ShutterSaveFailed", id: trace) }
            let reason: String
            if model.camera.cameraDenied {
                reason = L("请在系统设置中允许使用相机。")
            } else if data?.isEmpty != false {
                reason = L("未收到照片。请等取景恢复后再按快门。")
            } else {
                reason = L("写入失败。请检查可用空间后再拍。")
            }
            let stillPending = roll.pendingExposure.map { model.currentRoll?.pendingExposure?.id == $0.id } ?? false
            let status = stillPending ? L("本格未消耗，仍在等待第二次曝光。") : L("本格未消耗，无需过片。")
            captureFailureMessage = status + "\n" + reason
            Haptics.shared.failure()
        }
        if willFill && shotSaved {
            Haptics.shared.detent()
        }
        model.isCapturing = false
        saving = false
        slowSave = false
        shutterDown = false
        if shotSaved {
            PerformanceTrace.event("ShutterRollUpdated", id: trace)
        }
        if shotSaved && !firstPass && !extraLocked && (willFill || model.currentRoll?.canTryAnotherFrame == true) {
            showNote(frameStatus)
        }
    }

    private func animateCounter() {
        var kick = Transaction()
        kick.disablesAnimations = true
        withTransaction(kick) { counterKick = 1 }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) { counterKick = 0 }
    }

    private func toggleExposureMode() {
        let next = !model.manualMode
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22), completionCriteria: .removed) {
            model.setManualMode(next)
        } completion: {
            guard scenePhase == .active, model.manualMode == next else { return }
            Soundboard.shared.play("lever")
            Haptics.shared.detent(zero: !next)
        }
        if next && !manualExplained && canTeachControl {
            model.markManualHint()
            manualExplained = true
            showNote(L("点「快门」选速度，点 A 恢复自动。"), teaching: true)
        }
    }

    private var amLever: some View {
        Button(action: toggleExposureMode) { ModeLever(finish: finishHistory.finish(trim, .mode), manual: manual) }
        .buttonStyle(.plain)
        .allowsHitTesting(!model.isCapturing && !extraLocked && guideAllowsTouch(.manual))
        .accessibilityHidden(extraLocked)
        .accessibilityLabel(L("切换自动与手动曝光"))
        .accessibilityValue(manual ? "M" : "A")
        .accessibilityIdentifier("camera.mode")
        .overlay {
            FeatureOutline("manual", eligible: canTeachControl && !manualExplained && !manual &&
                           needsWind && model.currentRoll?.shotCount == 1)
        }
    }

    @ViewBuilder private func holeAnchor(_ holes: TutorialHole...) -> some View {
        if showFirstRollMask {
            GeometryReader { geo in
                let frame = geo.frame(in: .named("cameraBody"))
                Color.clear.preference(
                    key: HoleFrameKey.self,
                    value: Dictionary(uniqueKeysWithValues: holes.map { ($0, [frame]) })
                )
            }
        }
    }

}

private struct RewindControl: View {
    @Bindable var link: FilmLink
    let finish: FinishWear
    let active: Bool
    let complete: () -> Void
    let frames: Int
    let capacity: Int
    let armed: Bool
    let coach: Bool
    let replay: Int
    let automaticTurn: Double

    var body: some View {
        Crank(finish: finish, active: active, progress: $link.rewindProgress, complete: complete,
              filmLink: link, frames: frames, capacity: capacity, armed: armed, automaticTurn: automaticTurn)
            .overlay {
                if coach && link.rewindProgress < 0.02 {
                    WinderCoachMark(diameter: 56).id(replay).allowsHitTesting(false)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("顺时针转动倒片钮"))
            .accessibilityValue(Text(link.rewindProgress, format: .percent.precision(.fractionLength(0))))
    }
}

struct WinderCoachMark: View {
    var diameter: CGFloat = 86
    var duration: Double = 1.4
    var flick = false
    @State private var spin = false

    private let tip: CGFloat = 0.32

    var body: some View {
        let radius = diameter * 0.5
        let theta = tip * 2 * CGFloat.pi
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1.4, dash: [3, 4]))
                .frame(width: diameter, height: diameter)
            Circle()
                .trim(from: 0.04, to: tip)
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .frame(width: diameter, height: diameter)
                .rotationEffect(.degrees(-90))
            Image(systemName: "chevron.right")
                .font(.system(size: max(10, diameter * 0.13), weight: .bold))
                .foregroundStyle(Color.white.opacity(0.92))
                .rotationEffect(.degrees(Double(tip * 360)))
                .offset(x: sin(theta) * radius, y: -cos(theta) * radius)
        }
        .overlay {
            Circle().fill(MarkII.lightGold).frame(width: 9, height: 9)
                .shadow(color: .black, radius: 2).offset(y: -radius)
                .opacity(flick && spin ? 0 : 1)
        }
        .rotationEffect(.degrees(spin ? 360 : 0))
        .onAppear {
            guard !Haptics.reduceMotion else { return }
            let motion = flick ? Animation.easeOut(duration: 1.1) : .linear(duration: duration)
            withAnimation(motion.repeatCount(2, autoreverses: false)) {
                spin = true
            }
        }
    }
}

enum TutorialHole: Hashable {
    case load, wind, shutter, rewind, darkbox, flash, manual, ev, finder

    var pad: CGFloat {
        switch self {
        case .load: 6
        case .wind: 4
        case .shutter, .ev: 4
        case .rewind: 3
        case .darkbox: 10
        case .flash: 8
        case .manual: 10
        case .finder: 0
        }
    }

    var corner: CGFloat {
        switch self {
        case .load: 8
        case .wind, .shutter, .ev, .rewind, .flash: 32
        case .darkbox: 8
        case .manual: 16
        case .finder: 8
        }
    }

    var captionBelow: Bool {
        switch self {
        case .rewind, .flash: true
        default: false
        }
    }
}

struct HoleFrameKey: PreferenceKey {
    static var defaultValue: [TutorialHole: [CGRect]] = [:]

    static func reduce(value: inout [TutorialHole: [CGRect]], nextValue: () -> [TutorialHole: [CGRect]]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct TutorialOutline: View {
    var radius: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: radius)
            .strokeBorder(MarkII.lightGold, lineWidth: 1.8)
            .shadow(color: MarkII.gold.opacity(0.85), radius: 5)
        Group {
            if reduced || scenePhase != .active {
                outline
            } else {
                outline.phaseAnimator([true, false]) { ring, lit in
                    ring.opacity(lit ? 1 : 0.32)
                } animation: { _ in .easeInOut(duration: 0.72) }
            }
        }
        .padding(-4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TutorialSpotlight: View {
    var frames: [CGRect]
    var hole: TutorialHole

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .named("cameraBody")).origin
            ForEach(frames.indices, id: \.self) { i in
                let target = frames[i].offsetBy(dx: -origin.x, dy: -origin.y)
                let radius = hole == .load ? hole.corner : (hole == .darkbox ? 12.0 : 60.0)
                TutorialOutline(radius: radius)
                    .placed(in: target)
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(false)
    }
}

struct PulseScaleModifier: ViewModifier {
    var amount: CGFloat
    var active: Bool
    var pulses: Int = 3
    var repeats: Bool = false
    @State private var on = false
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .scaleEffect(active && on ? amount : 1)
            .onAppear { startIfNeeded() }
            .onChange(of: active) { _, next in
                if next { startIfNeeded() } else { stop() }
            }
            .onDisappear { stop() }
    }

    private func startIfNeeded() {
        guard active, task == nil else { return }
        if Haptics.reduceMotion { return }
        task = Task { @MainActor in
            let count = repeats ? 3 : pulses
            for _ in 0..<count {
                if Task.isCancelled { return }
                withAnimation(.easeInOut(duration: 0.45)) { on = true }
                try? await Task.sleep(for: .milliseconds(450))
                if Task.isCancelled { return }
                withAnimation(.easeInOut(duration: 0.45)) { on = false }
                try? await Task.sleep(for: .milliseconds(450))
            }
            task = nil
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        on = false
    }
}

private enum SegmentLayer { case unlit, glow, core }

private struct SevenSegment: View {
    let text: String
    var small = false

    var body: some View {
        ZStack {
            // Keep the dormant segments out of the glow mask.
            digits(.unlit)
            digits(.glow)
                .shadow(color: Color(hex: 0xff461e).opacity(small ? 0.44 : 0.73), radius: 0.85)
                .shadow(color: Color(hex: 0xff3814).opacity(small ? 0.23 : 0.46), radius: 2.05)
                .shadow(color: Color(hex: 0xff4014).opacity(small ? 0.08 : 0.21), radius: 4.2)
            digits(.core).blur(radius: 0.23).opacity(small ? 0.38 : 0.69)
        }
    }

    private func digits(_ layer: SegmentLayer) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(text.enumerated()), id: \.offset) { _, ch in
                Digit(char: ch, layer: layer)
                    .id(ch)
                    .transition(.opacity)
                    .animation(Haptics.reduceMotion ? nil : .easeOut(duration: 0.067), value: ch)
            }
        }
    }
}

private struct Digit: View {
    let char: Character
    let layer: SegmentLayer

    var body: some View {
        let segs = segments(char)
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let t: CGFloat = 2.15
            let inset: CGFloat = 1.15
            func horiz(_ y: CGFloat) -> Path {
                var p = Path()
                p.addRoundedRect(in: CGRect(x: inset + t * 0.4, y: y - t / 2, width: w - (inset + t * 0.4) * 2, height: t), cornerSize: CGSize(width: 1, height: 1))
                return p
            }
            func vert(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat) -> Path {
                var p = Path()
                p.addRoundedRect(in: CGRect(x: x - t / 2, y: y0 + t * 0.3, width: t, height: y1 - y0 - t * 0.6), cornerSize: CGSize(width: 1, height: 1))
                return p
            }
            let paths: [(Int, Path)] = [
                (0, horiz(inset + t / 2)),
                (1, vert(w - inset - t / 2, inset, h / 2)),
                (2, vert(w - inset - t / 2, h / 2, h - inset)),
                (3, horiz(h - inset - t / 2)),
                (4, vert(inset + t / 2, h / 2, h - inset)),
                (5, vert(inset + t / 2, inset, h / 2)),
                (6, horiz(h / 2))
            ]
            func illuminate(_ path: Path) {
                switch layer {
                case .unlit:
                    ctx.fill(path, with: .color(Color(hex: 0x461917).opacity(0.39)))
                case .glow:
                    ctx.fill(path, with: .color(HalfColor.segment))
                case .core:
                    let core = path.boundingRect.insetBy(dx: 0.37, dy: 0.37)
                    ctx.fill(Path(roundedRect: core, cornerRadius: 0.75), with: .color(Color(hex: 0xffe2ae)))
                }
            }
            if char == "+" {
                guard layer != .unlit else { return }
                illuminate(Path(roundedRect: CGRect(x: (w - 13) / 2, y: (h - t) / 2, width: 13, height: t), cornerRadius: t / 2))
                illuminate(Path(roundedRect: CGRect(x: (w - t) / 2, y: (h - 13) / 2, width: t, height: 13), cornerRadius: t / 2))
                return
            }
            for (i, path) in paths where segs.contains(i) == (layer != .unlit) {
                illuminate(path)
            }
        }
        .frame(width: 15, height: 26)
    }

    private func segments(_ c: Character) -> Set<Int> {
        switch c {
        case "0": [0, 1, 2, 3, 4, 5]
        case "1": [1, 2]
        case "2": [0, 1, 6, 4, 3]
        case "3": [0, 1, 6, 2, 3]
        case "4": [5, 6, 1, 2]
        case "5": [0, 5, 6, 2, 3]
        case "6": [0, 5, 6, 2, 3, 4]
        case "7": [0, 1, 2]
        case "8": [0, 1, 2, 3, 4, 5, 6]
        case "9": [0, 1, 2, 3, 5, 6]
        case "-": [6]
        default: []
        }
    }
}

private struct ShutterTravel: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let pressed: Bool
    let firing: Bool
    @Binding var stroke: TimeInterval
    let session: CameraSession
    let inspecting: Bool
    let armed: Bool
    private var ready: Bool { inspecting || (armed && session.readyToShoot) }
    @State private var settling = false

    func body(content: Content) -> some View {
        let stage = firing || settling ? 2 : pressed ? 1 : 0
        let depth: CGFloat = reduced ? 0 : stage == 2 ? 2.55 : stage == 1 ? 1.55 : 0
        // A rigid cap travels within a fixed collar. Its exposed skirt shortens
        // as the cap goes down; the diameter and the 76 pt touch area stay fixed.
        content
            .brightness(-0.035 * Double(stage))
            .overlay(alignment: .top) {
                Circle().strokeBorder(LinearGradient(colors: [.black.opacity(0.32), .clear],
                                                     startPoint: .top, endPoint: .center),
                                      lineWidth: 0.45 + depth * 0.57)
            }
            .background {
                Circle().fill(LinearGradient(colors: [Color(hex: 0x852415), Color(hex: 0x440d08), Color(hex: 0x210706)],
                                             startPoint: .leading, endPoint: .trailing))
                    .offset(y: 3.15 - depth)
            }
            .shadow(color: .black.opacity(0.88), radius: 1.75 - 0.43 * depth, y: 3.6 - depth)
            .offset(y: depth - 1.2)
            .opacity(ready || stage > 0 ? 1 : 0.56)
            .animation(reduced ? nil : stage == 0 ? HalfMotion.mechanical
                                                    : .easeOut(duration: stage == 1 ? 0.065 : 0.043), value: stage)
            // Very short exposures can begin and end in the same UI update.
            // Latch only the visual travel; capture, saving and hit testing never wait.
            .task(id: stroke) {
                let remaining = stroke + 0.054 - ProcessInfo.processInfo.systemUptime
                guard remaining > 0, !reduced else { settling = false; return }
                settling = true
                defer { settling = false }
                try? await Task.sleep(for: .seconds(remaining))
            }
    }
}

struct BodyWear: View, Equatable {
    let finish: FinishWear
    private var tier: MembershipTier { finish.tier }
    let serial: String
    var plate = false

    var body: some View {
        Canvas { context, size in
            guard finish.level > 0, size.width > 0, size.height > 0 else { return }
            let level = max(0, (finish.level - 0.13) / 0.87)
            // Stable for this body across launches. Growing wear reveals more of
            // the same edge profile rather than replacing existing marks.
            let seed = serial.utf8.reduce(UInt64(plate ? 37 : 71)) { ($0 &* 131) &+ UInt64($1) }
            var rng = SeededRandom(seed)
            let w = size.width, h = size.height
            let bounds = CGRect(origin: .zero, size: size)
            let clip = Path(roundedRect: bounds, cornerRadius: plate ? 2.5 : 0)
            context.clip(to: clip)
            if plate {
                // Keep both lines of engraving and the screw heads clear.
                var mask = Path(bounds)
                mask.addRect(bounds.insetBy(dx: 8, dy: 2.5))
                context.clip(to: mask, style: FillStyle(eoFill: true))
            }

            let alloy = FinishPalette(tier)
            let bright = alloy.glint, metal = alloy.metal
            let dark = alloy.recess, patina = alloy.oxide
            let edge = h - (plate ? 0.4 : 2.3)
            // Dust settles in the seam, independently of the permanent wear pattern.
            if finish.dust > 0 {
                var dirt = SeededRandom(seed &+ 907)
                for i in 0..<(plate ? 34 : 54) {
                    let x = dirt.unit() * w
                    let y = plate && i % 4 == 0 ? 0.7 : edge - dirt.unit() * 1.6
                    let d = 0.34 + dirt.unit() * 0.78
                    let speck = Path(ellipseIn: CGRect(x: x, y: y, width: d * 1.25, height: d))
                    let alpha = finish.dust * (0.24 + dirt.unit() * 0.45)
                    context.fill(speck.offsetBy(dx: 0, dy: 0.36), with: .color(.black.opacity(alpha)))
                    context.fill(speck, with: .color(Color(hex: 0xd6cbb6).opacity(alpha)))
                }
            }
            guard level > 0 else { return }
            // Most of the brushed seam stays intact even on a well-used body.
            func contactX(_ i: Int, _ unit: Double) -> CGFloat {
                if i < 2 { return CGFloat(i) * w }
                if plate { return unit * w }
                let distance = min(w * 0.19, 70) * unit * unit
                return i.isMultiple(of: 2) ? distance : w - distance
            }

            // Localized burnishing and tarnish, strongest at the corners.
            for i in 0..<(plate ? 8 : 6) {
                let x = contactX(i, rng.unit())
                let y = plate && i % 3 == 2 ? 0 : edge
                let radius = (plate ? 8 : 17) + rng.unit() * 12
                let tint = tier == .free ? bright : tier == .yearly ? (i % 2 == 0 ? patina : dark) : metal
                let strength = tier == .yearly ? 0.20 + 0.26 * finish.oxidation : 0.15
                var wash = context
                wash.translateBy(x: x, y: y)
                wash.scaleBy(x: 1.65, y: plate ? 0.25 : 0.45)
                let spot = CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)
                wash.fill(Path(ellipseIn: spot), with: .radialGradient(Gradient(colors: [tint.opacity(level * strength), .clear]),
                                                                    center: .zero, startRadius: 0, endRadius: radius))
            }

            // Small areas of exposed metal with an irregular lip and a polished ridge.
            for i in 0..<(plate ? 19 : 14) {
                let x = contactX(i, rng.unit())
                let top = plate && i > 1 && i % 4 == 0
                let y = top ? 0.35 : edge
                let growth = max(0, level - (i < 2 ? 0 : rng.unit() * 0.82))
                let span = (5 + rng.unit() * (plate ? 17 : 16)) * growth
                let depth = (i < 2 ? 4.6 : 0.6 + rng.unit() * (plate ? 1.6 : 2.4)) * growth
                // Restrict tarnish to the recessed lip. The contact ridge stays burnished.
                let lip = tier == .yearly && i % 3 == 0 ? patina : dark
                var ridge = Path()
                ridge.move(to: CGPoint(x: x - span, y: y))
                for step in 1...24 {
                    let t = CGFloat(step) / 24
                    let noise = rng.unit()
                    let rise = sin(t * .pi) * depth * (noise < 0.17 ? 0 : 0.24 + noise * 0.76)
                    ridge.addLine(to: CGPoint(x: x + (2 * t - 1) * span, y: y + (top ? rise : -rise)))
                }
                guard growth > 0 else { continue }
                let reflection = 0.68 + 0.20 * cos(x * 0.14)
                let rub = min(1, max(0, 0.5 + (x / w - 0.5) * finish.thumb))
                let oxide = finish.oxidation * (tier == .yearly ? 1 : tier == .free ? 0.22 : 0.62) * (1 - 0.48 * rub)
                if tier == .lifetime {
                    context.stroke(ridge.offsetBy(dx: 0, dy: top ? 0.48 : -0.48),
                                   with: .color(Color(hex: 0x241e19).opacity(level * 0.89)), lineWidth: 1.14)
                }
                context.stroke(ridge, with: .color(lip.opacity(0.65 * level)), lineWidth: 0.66)
                if oxide > 0 {
                    context.stroke(ridge.offsetBy(dx: 0, dy: top ? 0.45 : -0.45),
                                   with: .color(patina.opacity(oxide * 0.64)), lineWidth: 0.7 + oxide)
                }
                context.fill(ridge, with: .linearGradient(Gradient(colors: [
                    metal, bright.opacity(reflection), metal, bright.opacity(0.74), metal
                ]), startPoint: CGPoint(x: x - span, y: y), endPoint: CGPoint(x: x + span, y: y)))
                var glint = Path()
                glint.move(to: CGPoint(x: x - span, y: y))
                glint.addLine(to: CGPoint(x: x + span, y: y))
                context.stroke(glint, with: .color(bright.opacity(reflection * level)), lineWidth: 0.42)
            }

            // Paired highlight and recess for fine abrasions along the grain.
            for i in 0..<Int(level * (plate ? 95 : 68)) {
                let x = contactX(i, rng.unit())
                let distance = pow(rng.unit(), 3) * (plate ? 6 : 14)
                let y = plate && i % 4 == 0 ? distance : edge - distance
                if tier == .yearly {
                    let pit = CGFloat(0.25 + rng.unit() * 0.95)
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: pit, height: pit * 0.78)),
                                 with: .color(patina.opacity(level * 0.18)))
                }
                let length = 0.4 + pow(rng.unit(), 2) * (tier == .free ? 11 : 4)
                var line = Path()
                line.move(to: CGPoint(x: x, y: y))
                line.addLine(to: CGPoint(x: x + length, y: y + (rng.unit() - 0.5) * 1.6))
                let strength = level * (0.19 + rng.unit() * 0.48)
                context.stroke(line, with: .color(dark.opacity(strength)), lineWidth: 0.54)
                context.stroke(line.offsetBy(dx: 0, dy: 0.38), with: .color(bright.opacity(strength)), lineWidth: 0.34)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct CameraKnob<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            Circle().fill(MarkII.chrome).frame(width: 44, height: 44)
            Circle().fill(RadialGradient(colors: [Color(white: 0.43), Color(white: 0.13), Color(white: 0.06)],
                                         center: .topLeading, startRadius: 0, endRadius: 49))
                .frame(width: 40, height: 40)
                .overlay(Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1.4))
            content()
        }
        .shadow(color: .black, radius: 2, y: 2)
        .frame(width: 60, height: 60).contentShape(Circle())
    }
}

struct CameraLamp: View {
    let lit: Bool

    var body: some View {
        CameraKnob {
            Circle()
                .fill(Color.yellow.opacity(lit ? 0.5 : 0))
                .frame(width: 32, height: 32)
                .blur(radius: 6)
            Circle()
                .fill(
                    RadialGradient(
                        colors: lit
                            ? [Color(red: 1, green: 0.96, blue: 0.78), Color(red: 0.88, green: 0.58, blue: 0.1)]
                            : [Color(white: 0.28), Color(white: 0.1)],
                        center: UnitPoint(x: 0.38, y: 0.32),
                        startRadius: 1,
                        endRadius: 11
                    )
                )
                .frame(width: 28, height: 28)
                .overlay {
                    ForEach(1..<7) { i in
                        Circle().stroke(Color.white.opacity(0.10), lineWidth: 0.55)
                            .frame(width: CGFloat(i * 4))
                    }
                }
        }
    }
}

private struct WindLessonRing: View {
    let link: FilmLink
    let showArrow: Bool
    let misses: Int
    let replay: Int

    var body: some View {
        if link.touching || link.travel > 0 {
            ZStack {
                Circle().stroke(Color.black.opacity(0.6), lineWidth: 4)
                Circle().trim(from: 0, to: link.travel)
                    .stroke(MarkII.lightGold, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }.frame(width: 85, height: 85)
        } else if showArrow {
            WinderCoachMark(duration: misses == 2 ? 2.25 : 1.4, flick: misses >= 3)
                .id(replay)
        }
    }
}

private struct GuideCoaching: ViewModifier {
    let link: FilmLink
    let hole: TutorialHole?
    let caption: String
    @Binding var misses: Int
    @Binding var backwards: Bool
    @Binding var replay: Int
    @Binding var coaching: Bool
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .onChange(of: hole) { _, _ in
                misses = 0
                backwards = false
                coaching = false
            }
            .onChange(of: link.reversals) { old, value in
                guard hole == .wind, value > old else { return }
                UsageAnalytics.shared.record(.wind_reverse)
                backwards = true
                replay += 1
                Haptics.shared.empty()
            }
            .onChange(of: link.touching) { _, down in
                if down && hole == .wind { backwards = false }
            }
            .onChange(of: link.returns) { old, value in
                guard hole == .wind, value > old else { return }
                UsageAnalytics.shared.record(.wind_short)
                misses += 1
                replay += 1
            }
            .onChange(of: caption) { _, text in
                if hole != nil && !text.isEmpty && UIAccessibility.isVoiceOverRunning {
                    UIAccessibility.post(notification: .announcement, argument: text)
                }
            }
            .task(id: hole) {
                guard let hole, hole != .load else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(6)) } catch { return }
                    guard scene == .active, !link.touching else { continue }
                    if hole == .wind { coaching = true }
                    replay += 1
                }
            }
    }
}
