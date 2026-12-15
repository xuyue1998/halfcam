import AVFoundation
import ImageIO
import Observation
import OSLog
import UIKit

struct LensStop: Hashable, Identifiable {
    var factor: CGFloat
    var zoomLabel: String
    var mmLabel: String
    var id: CGFloat { factor }
}

/// Only the wide camera's lens position indicates proximity. An actual exit
/// from ultra-wide starts a new approach, even if the subject returns at once.
struct MacroGate {
    private(set) var allowed = false
    private(set) var near = false
    private var wasUltra = false
    private var nearSince: TimeInterval?

    mutating func reset() {
        self = MacroGate()
    }

    mutating func update(now: TimeInterval, onUltra: Bool, lens: Float, hunting: Bool,
                         suppressed: Bool) -> TimeInterval? {
        if onUltra {
            wasUltra = true
            nearSince = nil
            near = true
            if suppressed { allowed = false }
            return nil
        }
        if wasUltra {
            reset()
            // Turning macro off at close range leaves a way to re-enable it.
            near = suppressed
        }
        if !lens.isFinite || (lens > 0.42 && !hunting) {
            reset()
            return nil
        }
        if !near {
            guard lens < 0.18 else { nearSince = nil; return nil }
            let start = nearSince ?? now
            nearSince = start
            let remaining = start + 0.3 - now
            guard remaining <= 0 else { return remaining }
            near = true
            nearSince = nil
        }
        allowed = !suppressed
        return nil
    }
}

/// On formats without native priority modes, use the camera's EV meter to
/// recompute the unlocked parameter. Never carry a manual long exposure into S/A.
struct PriorityExposure {
    let seconds: Double
    let iso: Float

    static func metered(seconds: Double, iso: Float, offset: Float, bias: Float, ev: Float,
                        fixedSeconds: Double?, fixedISO: Float?) -> Self? {
        guard (fixedSeconds == nil) != (fixedISO == nil),
              seconds.isFinite, seconds > 0, iso.isFinite, iso > 0 else { return nil }
        let error = ev - bias - (offset.isFinite ? offset : 0)
        let light = seconds * Double(iso) * pow(2, Double(min(12, max(-12, error))))
        if let fixedISO, fixedISO > 0 {
            return Self(seconds: min(1.0 / 24, light / Double(fixedISO)), iso: fixedISO)
        }
        guard let fixedSeconds, fixedSeconds > 0 else { return nil }
        return Self(seconds: fixedSeconds, iso: Float(light / fixedSeconds))
    }
}

@Observable
final class CameraSession: NSObject, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "halfcam.session", qos: .userInitiated)
    @ObservationIgnored private var readiness: AVCapturePhotoOutputReadinessCoordinator?
    @ObservationIgnored private let previewLayers = NSHashTable<AVCaptureVideoPreviewLayer>.weakObjects()
    @ObservationIgnored private var device: AVCaptureDevice?
    @ObservationIgnored private var virtualDevice: AVCaptureDevice?
    @ObservationIgnored private var discoveredCamera: AVCaptureDevice?
    @ObservationIgnored private var ultraDevice: AVCaptureDevice?
    @ObservationIgnored private var wideDevice: AVCaptureDevice?
    @ObservationIgnored private var teleDevice: AVCaptureDevice?
    @ObservationIgnored private var usingPhysical = false
    struct Controls: Equatable {
        var shutter: CMTime?
        var iso: Float?
        var lens: Float?
        var ev: Float = 0
        var manualExposure: Bool { shutter != nil || iso != nil }
    }
    @ObservationIgnored private var requested = Controls()
    @ObservationIgnored private var applied: Controls?
    @ObservationIgnored private var queuedControls: Controls?
    @ObservationIgnored private var appliedZoom: CGFloat?
    @ObservationIgnored private var exposureTicket = 0
    @ObservationIgnored private var focusTicket = 0
    @ObservationIgnored private var exposurePending = false
    @ObservationIgnored private var controlsFailed = false
    @ObservationIgnored private var retriedMissingCallback = false
    @ObservationIgnored private var controlRevision = 0
    @ObservationIgnored private var slowFrames: [ObjectIdentifier: CMTime] = [:]
    @ObservationIgnored private var priorityMeter: NSKeyValueObservation?
    @ObservationIgnored private var meterUpdate: DispatchWorkItem?
    @ObservationIgnored private var zoomFactor: CGFloat = 1
    @ObservationIgnored private var lastFocusPoint: CGPoint?
    @ObservationIgnored private var focusIndicatorID = 0
    @ObservationIgnored private var lensLockInFlight = false
    private struct CaptureCallbacks {
        let trace: OSSignpostID
        let requestHostTime: CMTime
        let captureClock: CMClock?
        var exposureBegan: (@MainActor @Sendable () -> Void)?
        var exposureEnded: (@MainActor @Sendable () -> Void)?
        let completion: @MainActor @Sendable (Data?) -> Void
    }
    @ObservationIgnored private var captureCallbacks: CaptureCallbacks?
    @ObservationIgnored private var wantsRunning = false
    @ObservationIgnored private var activeCaptureID: Int64?
    private struct WaitingShutter {
        let deadline: DispatchTime
        let submit: @Sendable () -> Void
        let reject: @Sendable () -> Void
    }
    @ObservationIgnored private var waitingShutter: WaitingShutter?
    @ObservationIgnored private var capturedPhotoData: Data?
    @ObservationIgnored private var captureTimeout: DispatchWorkItem?
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []
    private let lock = NSLock()
    @ObservationIgnored private var proRAWEnabled = false
    @ObservationIgnored private var macroSuppressed = false
    @ObservationIgnored private var appliedMacroPermission: Bool?
    @ObservationIgnored private var macroGate = MacroGate()
    @ObservationIgnored private var macroTimer: DispatchWorkItem?
    @ObservationIgnored private var macroTimerID = 0
    @ObservationIgnored private var macroRefreshQueued = false
    @ObservationIgnored private var publishedMacro: (zoom: CGFloat, visible: Bool, locked: Bool)?
    @ObservationIgnored private var macroDeviceObs: NSKeyValueObservation?
    @ObservationIgnored private var macroLensObs: NSKeyValueObservation?
    @ObservationIgnored private var macroAdjustingObs: NSKeyValueObservation?
    var hasCamera = false
    var cameraDenied = false
    var previewing = false
    #if targetEnvironment(simulator)
    var outputReady = true
    #else
    var outputReady = false
    #endif
    var controlsReady = true
    var readyToShoot: Bool { outputReady && controlsReady }
    var proRAWSupported = false
    var macroAvailable = false
    var macroControlVisible = false
    var macroLocked = false
    // Hardware control state belongs exclusively to `queue`, not the UI.
    @ObservationIgnored private var flashOn = false
    private var exposureLocked: Bool { requested.manualExposure }
    private var focusLocked: Bool { requested.lens != nil }
    var lensStops: [LensStop] = []
    var apertureStops: [Float] = []
    var currentAperture: Float?
    var currentZoom: CGFloat = 1
    var focusIndicator: CGPoint?
    struct FocusRemap: Equatable {
        let from: Float
        let to: Float
    }
    var syncedFocusLens: FocusRemap?
    var currentMinFocusMeters: Double = 0.2
    @ObservationIgnored private var cameraAvailable = false
    @ObservationIgnored private var wideFactor: CGFloat = 1
    @ObservationIgnored private var teleNative: CGFloat = 3
    struct Meter {
        var iso: Float
        var shutter: Double
        var lens: Float
    }
    @ObservationIgnored private var meterSnapshot = Meter(iso: 400, shutter: 1.0 / 125.0, lens: 1)
    var lastMeter: Meter { lock.withLock { meterSnapshot } }

    override init() {
        super.init()
        #if !targetEnvironment(simulator)
        readiness = AVCapturePhotoOutputReadinessCoordinator(photoOutput: photoOutput)
        readiness?.delegate = self
        #endif
        let center = NotificationCenter.default
        sessionObservers.append(center.addObserver(
            forName: .AVCaptureSessionRuntimeError, object: session, queue: nil
        ) { [weak self] note in
            let reset = (note.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.cancelWaitingShutter()
                if let id = self.activeCaptureID { self.finishCapture(nil, id: id) }
                if reset, self.wantsRunning {
                    self.invalidateControls()
                    self.requestAndRun()
                }
            }
        })
        sessionObservers.append(center.addObserver(
            forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.cancelWaitingShutter()
                if let id = self.activeCaptureID { self.finishCapture(nil, id: id) }
                self.invalidateControls()
            }
        })
        sessionObservers.append(center.addObserver(
            forName: .AVCaptureSessionInterruptionEnded, object: session, queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.wantsRunning else { return }
                self.requestAndRun()
            }
        })
    }

    deinit {
        captureTimeout?.cancel()
        for observer in sessionObservers { NotificationCenter.default.removeObserver(observer) }
    }

    func attachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        queue.async { [weak self] in
            guard let self else { return }
            // Setting a preview layer's session implicitly reconfigures the session.
            // It must not overlap startRunning or our explicit configuration blocks.
            self.previewLayers.add(layer)
            layer.session = self.session
            self.orientPreviewLayers()
            if self.wantsRunning { self.requestAndRun() }
        }
    }

    func detachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        queue.async { [weak self] in
            guard let self else { return }
            self.previewLayers.remove(layer)
            if layer.session === self.session {
                layer.session = nil
            }
        }
    }

    private func orientPreviewLayers() {
        dispatchPrecondition(condition: .onQueue(queue))
        for layer in previewLayers.allObjects {
            if let connection = layer.connection,
               connection.isVideoRotationAngleSupported(90),
               connection.videoRotationAngle != 90 {
                connection.videoRotationAngle = 90
            }
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsRunning = true
            self.requestAndRun()
        }
    }

    func discoverForLaunch() {
        queue.async { [weak self] in
            guard let self, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
            self.discoveredCamera = PerformanceTrace.measure("CameraDiscovery") { self.pickCamera() }
        }
    }

    // Prepare hardware in parallel with SwiftUI layout. Never request permission
    // here, and never start the stream before its preview layer is connected.
    func prepareForPreview() {
        queue.async { [weak self] in
            guard let self, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
            self.configureIfNeeded()
        }
    }

    private func requestAndRun() {
        dispatchPrecondition(condition: .onQueue(queue))
        let run = { [weak self] in
            guard let self, self.wantsRunning else { return }
            guard self.previewLayers.allObjects.first != nil else { return }
            self.configureIfNeeded()
            if self.cameraAvailable, !self.session.isRunning {
                PerformanceTrace.measure("CameraStart") { self.session.startRunning() }
                self.orientPreviewLayers()
                self.watchMacroSignals()
                self.refreshMacroControl()
                if self.applied != nil { self.prepareCapture() }
            }
            if self.session.isRunning { self.applyControls() }
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { self.hasCameraDenied(false) }
            run()
        case .notDetermined:
            // Only ask after the user explicitly chooses to load film.
            return
        default:
            DispatchQueue.main.async { self.hasCameraDenied(true) }
        }
    }

    func refreshPermission() {
        start()
    }

    func ensureAuthorized() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            let ok = await AVCaptureDevice.requestAccess(for: .video)
            await MainActor.run { hasCameraDenied(!ok) }
            if ok {
                queue.async { self.requestAndRun() }
            }
            return ok
        default:
            await MainActor.run { hasCameraDenied(true) }
            return false
        }
    }

    private func hasCameraDenied(_ denied: Bool) {
        cameraDenied = denied
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsRunning = false
            self.cancelWaitingShutter()
            if let id = self.activeCaptureID {
                self.finishCapture(self.capturedPhotoData, id: id)
            }
            if self.session.isRunning { self.session.stopRunning() }
            self.invalidateControls()
            self.stopMacroSignals()
        }
    }

    func setProRAW(_ on: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.proRAWEnabled != on else { return }
            self.proRAWEnabled = on
            guard self.cameraAvailable, self.activeCaptureID == nil else { return }
            self.applyPhotoConfiguration()
        }
    }

    private func applyPhotoConfiguration() {
        dispatchPrecondition(condition: .onQueue(queue))
        let rawEnabled = proRAWEnabled && photoOutput.isAppleProRAWSupported
        let rawChanged = photoOutput.isAppleProRAWEnabled != rawEnabled
        if photoOutput.isAppleProRAWSupported, rawChanged {
            photoOutput.isAppleProRAWEnabled = rawEnabled
        }
        let quality: AVCapturePhotoOutput.QualityPrioritization = rawEnabled ? .balanced : .speed
        let qualityChanged = photoOutput.maxPhotoQualityPrioritization != quality
        if qualityChanged { photoOutput.maxPhotoQualityPrioritization = quality }
        if (rawChanged || qualityChanged), cameraAvailable, session.isRunning {
            prepareCapture()
        }
    }

    func setAutoMacro(_ on: Bool) {
        queue.async { [weak self] in
            guard let self, self.macroSuppressed == on else { return }
            self.macroSuppressed = !on
            self.refreshMacroControl()
        }
    }

    func capture(
        trace: OSSignpostID,
        onRejected: @escaping @MainActor @Sendable () -> Void,
        onExposureBegan: @escaping @MainActor @Sendable () -> Void,
        onExposureEnded: @escaping @MainActor @Sendable () -> Void,
        completion: @escaping @MainActor @Sendable (Data?) -> Void
    ) {
        // A tap held up by session work must not unexpectedly take a later photo.
        // The deadline only applies before submission, never to an actual exposure.
        let requestHostTime = CMClockGetTime(CMClockGetHostTimeClock())
        let submitBy = DispatchTime.now() + .milliseconds(250)
        @Sendable func submit() {
            let reject: @Sendable () -> Void = {
                PerformanceTrace.event("ShutterRejected", id: trace)
                DispatchQueue.main.async { onRejected() }
            }
            guard self.cameraAvailable else {
                #if targetEnvironment(simulator)
                let data = Self.mockJPEG()
                DispatchQueue.main.async {
                    onExposureBegan()
                    onExposureEnded()
                    completion(data)
                }
                #else
                reject()
                #endif
                return
            }
            guard self.wantsRunning, self.session.isRunning, !self.session.isInterrupted,
                  self.activeCaptureID == nil, DispatchTime.now() <= submitBy else {
                reject()
                return
            }
            // Only a readiness or hardware completion may resume a waiting
            // gesture. The deadline callback can reject, but never take a photo.
            if self.controlsFailed || self.exposurePending || self.lensLockInFlight ||
                self.photoOutput.captureReadiness != .ready {
                guard self.waitingShutter == nil else { reject(); return }
                self.waitingShutter = WaitingShutter(deadline: submitBy, submit: submit, reject: reject)
                self.queue.asyncAfter(deadline: submitBy) { [weak self] in
                    guard let self, self.waitingShutter?.deadline == submitBy else { return }
                    self.cancelWaitingShutter()
                }
                return
            }
            let settings = self.makeSettings()
            let id = settings.uniqueID
            self.activeCaptureID = id
            self.capturedPhotoData = nil
            self.captureCallbacks = CaptureCallbacks(
                trace: trace,
                requestHostTime: requestHostTime,
                captureClock: self.session.synchronizationClock,
                exposureBegan: onExposureBegan,
                exposureEnded: onExposureEnded,
                completion: completion
            )
            if let device = self.device {
                let meter = Meter(
                    iso: device.iso,
                    shutter: CMTimeGetSeconds(device.exposureDuration),
                    lens: device.lensPosition
                )
                self.lock.withLock { self.meterSnapshot = meter }
            }
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.activeCaptureID == id else { return }
                self.finishCapture(nil, id: id)
                self.resumeControls()
            }
            self.captureTimeout = timeout
            self.queue.asyncAfter(deadline: .now() + 60, execute: timeout)
            PerformanceTrace.event("ShutterSubmitted", id: trace)
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
        queue.async {
            if self.controlsFailed { self.applyControls() }
            submit()
        }
    }

    private func cancelWaitingShutter() {
        let waiting = waitingShutter
        waitingShutter = nil
        waiting?.reject()
    }

    private func submitIfReady() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let waiting = waitingShutter, !controlsFailed, !exposurePending, !lensLockInFlight,
              photoOutput.captureReadiness == .ready else { return }
        waitingShutter = nil
        waiting.submit()
    }

    func setFlash(_ on: Bool) {
        queue.async { [weak self] in self?.flashOn = on }
    }

    /// A complete request, not a chain of dependent per-control queue jobs.
    /// Only the mailbox is shared; hardware state never leaves `queue`.
    func setControls(_ value: Controls) {
        guard value.ev.isFinite else { return }
        if let iso = value.iso, !iso.isFinite || iso <= 0 { return }
        if let time = value.shutter, !time.isNumeric || time.seconds <= 0 { return }
        let enqueue = lock.withLock {
            let empty = queuedControls == nil
            queuedControls = value
            return empty
        }
        guard enqueue else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let next = self.lock.withLock {
                defer { self.queuedControls = nil }
                return self.queuedControls
            }
            guard let next else { return }
            if self.requested != next { self.retriedMissingCallback = false }
            self.requested = next
            self.applyControls()
        }
    }

    func focus(at point: CGPoint, indicator: CGPoint) {
        queue.async { [weak self] in
            guard let self, let device = self.device, !self.focusLocked, self.activeCaptureID == nil else { return }
            self.lastFocusPoint = indicator
            self.showFocus(indicator)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point
                }
                self.applyContinuousFocus(device)
                if device.isExposurePointOfInterestSupported, !self.exposureLocked {
                    device.exposurePointOfInterest = point
                    self.applyContinuousExposure(device)
                }
            } catch {}
        }
    }

    func setZoom(_ factor: CGFloat) {
        guard factor.isFinite, factor > 0 else { return }
        queue.async { [weak self] in
            guard let self, self.zoomFactor != factor else { return }
            self.zoomFactor = factor
            self.macroGate.reset()
            self.applyControls()
        }
    }

    private func configureIfNeeded() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard session.inputs.isEmpty else { return }
        let trace = PerformanceTrace.begin("CameraConfigure")
        defer { PerformanceTrace.end("CameraConfigure", trace) }
        session.beginConfiguration()
        session.sessionPreset = .photo
        if let cam = discoveredCamera ?? pickCamera(),
           let input = try? AVCaptureDeviceInput(device: cam),
           session.canAddInput(input) {
            session.addInput(input)
            device = cam
            virtualDevice = cam
            discoverPhysical()
            cameraAvailable = true
            let stops = Self.makeStops(cam)
            let wide = stops.first(where: { $0.zoomLabel == "1×" || $0.zoomLabel == "1" })?.factor ?? max(1, cam.minAvailableVideoZoomFactor)
            wideFactor = wide
            zoomFactor = wide
            self.publishMinFocus()
            let switchOvers = cam.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
            if let last = switchOvers.filter({ $0 > wide + 0.05 }).max() {
                teleNative = max(2, last / max(wide, 0.01))
            } else if teleDevice != nil {
                teleNative = 3
            }
            let macroOK = cam.supportedFallbackPrimaryConstituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
            DispatchQueue.main.async {
                self.hasCamera = true
                self.lensStops = stops
                self.currentZoom = wide
                self.macroAvailable = macroOK
            }
            do {
                try cam.lockForConfiguration()
                defer { cam.unlockForConfiguration() }
                applyContinuousFocus(cam)
                applyContinuousExposure(cam)
                let z = min(max(wide, cam.minAvailableVideoZoomFactor), cam.maxAvailableVideoZoomFactor)
                cam.videoZoomFactor = z
                applyDistortion(cam, zoom: z)
                appliedZoom = zoomFactor
                applied = Controls()
            } catch {
                // Keep the device's defaults if exclusive configuration is unavailable.
            }
        }
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        if let conn = photoOutput.connection(with: .video) {
            if conn.isVideoRotationAngleSupported(90) {
                conn.videoRotationAngle = 90
            }
            conn.isVideoMirrored = false
        }
        photoOutput.maxPhotoQualityPrioritization = proRAWEnabled ? .balanced : .speed
        if let device {
            probeAperture(device)
        }
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = proRAWEnabled
        }
        configureCaptureSpeed()
        let proRAWOK = photoOutput.isAppleProRAWSupported
        DispatchQueue.main.async {
            self.proRAWSupported = proRAWOK
        }
        session.commitConfiguration()
        orientPreviewLayers()
        applyPhotoConfiguration()
        applyLensSwitching(allowUltra: false)
    }

    private func configureCaptureSpeed() {
        if photoOutput.isZeroShutterLagSupported && !photoOutput.isZeroShutterLagEnabled {
            photoOutput.isZeroShutterLagEnabled = true
        }
        if photoOutput.isResponsiveCaptureSupported && !photoOutput.isResponsiveCaptureEnabled {
            photoOutput.isResponsiveCaptureEnabled = true
        }
        if photoOutput.isFastCapturePrioritizationSupported && !photoOutput.isFastCapturePrioritizationEnabled {
            photoOutput.isFastCapturePrioritizationEnabled = true
        }
    }

    private func prepareCapture() {
        photoOutput.setPreparedPhotoSettingsArray([makeSettings()], completionHandler: nil)
    }

    private func pickCamera() -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInDualCamera,
            .builtInWideAngleCamera
        ]
        let found = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .back
        ).devices
        for type in types {
            if let cam = found.first(where: { $0.deviceType == type }) { return cam }
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private func discoverPhysical() {
        let parts = virtualDevice?.constituentDevices ?? []
        ultraDevice = parts.first { $0.deviceType == .builtInUltraWideCamera }
        wideDevice = parts.first { $0.deviceType == .builtInWideAngleCamera } ?? virtualDevice
        teleDevice = parts.first { $0.deviceType == .builtInTelephotoCamera }
    }

    private func physicalForZoom(_ factor: CGFloat? = nil) -> AVCaptureDevice? {
        let z = factor ?? zoomFactor
        let display = z / max(wideFactor, 0.01)
        if display < 0.75 { return ultraDevice ?? wideDevice ?? virtualDevice }
        if display + 0.01 >= teleNative, let teleDevice { return teleDevice }
        return wideDevice ?? virtualDevice
    }

    @discardableResult
    private func switchTo(_ target: AVCaptureDevice?, physical: Bool) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let target else { return false }
        if device === target { return false }
        let trace = PerformanceTrace.begin("CameraSwitchInput")
        defer { PerformanceTrace.end("CameraSwitchInput", trace) }
        let old = device
        let oldInputs = session.inputs
        session.beginConfiguration()
        for input in oldInputs {
            session.removeInput(input)
        }
        guard let input = try? AVCaptureDeviceInput(device: target), session.canAddInput(input) else {
            for input in oldInputs where session.canAddInput(input) {
                session.addInput(input)
            }
            session.commitConfiguration()
            orientPreviewLayers()
            return false
        }
        if physical, usingPhysical, let old, let lens = requested.lens, old !== target {
            let remapped = Self.remapLens(lens, from: old, to: target)
            requested.lens = remapped
            DispatchQueue.main.async { self.syncedFocusLens = FocusRemap(from: lens, to: remapped) }
        }
        session.addInput(input)
        device = target
        usingPhysical = physical
        invalidateControls()
        if let conn = photoOutput.connection(with: .video), conn.isVideoRotationAngleSupported(90) {
            conn.videoRotationAngle = 90
            conn.isVideoMirrored = false
        }
        if photoOutput.isAppleProRAWSupported, photoOutput.isAppleProRAWEnabled != proRAWEnabled {
            photoOutput.isAppleProRAWEnabled = proRAWEnabled
        }
        configureCaptureSpeed()
        session.commitConfiguration()
        orientPreviewLayers()
        watchMacroSignals()
        return true
    }

    private func applyLensSwitching(allowUltra: Bool) {
        guard appliedMacroPermission != allowUltra,
              let device = virtualDevice, !usingPhysical, device.isVirtualDevice else { return }
        let supported = device.supportedFallbackPrimaryConstituentDevices
        guard supported.contains(where: { $0.deviceType == .builtInUltraWideCamera }) else { return }
        let desired = allowUltra ? supported : supported.filter { $0.deviceType != .builtInUltraWideCamera }
        guard device.fallbackPrimaryConstituentDevices != desired else {
            appliedMacroPermission = allowUltra
            return
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            // An empty subset is intentional on dual-wide cameras. Explicit
            // zoom changes still select the requested constituent.
            device.fallbackPrimaryConstituentDevices = desired
            appliedMacroPermission = allowUltra
        } catch {}
    }

    private func stopMacroSignals() {
        appliedMacroPermission = nil
        macroTimerID &+= 1
        macroTimer?.cancel()
        macroTimer = nil
        macroDeviceObs = nil
        macroLensObs = nil
        macroAdjustingObs = nil
        macroGate.reset()
    }

    private func watchMacroSignals() {
        stopMacroSignals()
        guard !usingPhysical, let virtual = virtualDevice,
              virtual.supportedFallbackPrimaryConstituentDevices.contains(where: { $0.deviceType == .builtInUltraWideCamera }) else { return }
        macroDeviceObs = virtual.observe(\.activePrimaryConstituent, options: [.new]) { [weak self] _, _ in
            self?.scheduleMacroRefresh()
        }
        macroLensObs = virtual.observe(\.lensPosition, options: [.new]) { [weak self] _, _ in
            self?.scheduleMacroRefresh()
        }
        macroAdjustingObs = virtual.observe(\.isAdjustingFocus, options: [.new]) { [weak self] _, _ in
            self?.scheduleMacroRefresh()
        }
    }

    private func scheduleMacroRefresh() {
        guard lock.withLock({
            if macroRefreshQueued { return false }
            macroRefreshQueued = true
            return true
        }) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.macroRefreshQueued = false }
            self.refreshMacroControl()
        }
    }

    private func refreshMacroControl() {
        let display = zoomFactor / max(wideFactor, 0.01)
        let eligible = display >= 0.75 && macroDeviceObs != nil && !focusLocked
        let primary = virtualDevice?.activePrimaryConstituent
        let onUltra = primary?.deviceType == .builtInUltraWideCamera
        var remaining: TimeInterval?
        if eligible, let device, onUltra || primary?.deviceType == .builtInWideAngleCamera {
            remaining = macroGate.update(now: CACurrentMediaTime(), onUltra: onUltra,
                                         lens: device.lensPosition, hunting: device.isAdjustingFocus,
                                         suppressed: macroSuppressed)
        } else {
            macroGate.reset()
        }
        let visible = eligible && (macroSuppressed ? macroGate.near : onUltra)
        publishMacroControl(visible: visible, locked: visible && macroSuppressed)
        if let remaining {
            if macroTimer == nil {
                macroTimerID &+= 1
                let ticket = macroTimerID
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.macroTimerID == ticket else { return }
                    self.macroTimer = nil
                    self.refreshMacroControl()
                }
                macroTimer = work
                queue.asyncAfter(deadline: .now() + remaining, execute: work)
            }
        } else if macroTimer != nil {
            macroTimerID &+= 1
            macroTimer?.cancel()
            macroTimer = nil
        }
        // Track distance during captures too; defer only the hardware change.
        if activeCaptureID == nil {
            applyLensSwitching(allowUltra: eligible && macroGate.allowed && !macroSuppressed)
        }
    }

    private func publishMacroControl(visible: Bool, locked: Bool) {
        let zoom = zoomFactor
        if let previous = publishedMacro, previous.zoom == zoom,
           previous.visible == visible, previous.locked == locked { return }
        publishedMacro = (zoom, visible, locked)
        // Called only from the serial session queue; main-queue publications stay FIFO.
        DispatchQueue.main.async {
            if self.currentZoom != zoom {
                self.currentZoom = zoom
            }
            if self.macroControlVisible != visible {
                self.macroControlVisible = visible
            }
            if self.macroLocked != locked {
                self.macroLocked = locked
            }
        }
    }

    private func invalidateControls() {
        controlRevision &+= 1
        exposureTicket &+= 1
        focusTicket &+= 1
        applied = nil
        appliedZoom = nil
        stopPriorityMeter()
        exposurePending = false
        lensLockInFlight = false
        controlsFailed = false
    }

    private func resumeControls() {
        guard wantsRunning, activeCaptureID == nil else { return }
        applyPhotoConfiguration()
        applyControls()
        scheduleMeterUpdate()
        refreshMacroControl()
    }

    private func publishControlReadiness() {
        let ready = !exposurePending && !lensLockInFlight && !controlsFailed
        if ready {
            retriedMissingCallback = false
            submitIfReady()
        }
        DispatchQueue.main.async {
            if self.controlsReady != ready { self.controlsReady = ready }
        }
    }

    private func applyControls(attempt: Int = 0) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard activeCaptureID == nil, wantsRunning, session.isRunning, let virtualDevice else { return }
        guard applied != requested || appliedZoom != zoomFactor || controlsFailed else { return }
        controlRevision &+= 1
        let physical = (exposureLocked && !virtualDevice.isExposureModeSupported(.custom))
            || (focusLocked && !virtualDevice.isLockingFocusWithCustomLensPositionSupported)
        let target = physical ? physicalForZoom() : virtualDevice
        if device !== target, !switchTo(target, physical: physical) {
            retryControls(attempt)
            return
        }
        guard let device else { return }
        let changeZoom = appliedZoom != zoomFactor
        let changeExposure = applied == nil || applied?.shutter != requested.shutter
            || applied?.iso != requested.iso || applied?.ev != requested.ev
        let changeFocus = applied == nil || applied?.lens != requested.lens
        if lensLockInFlight, focusLocked, !changeExposure, !changeZoom, !controlsFailed {
            // The in-flight completion submits the newest focus position.
            return
        }
        let previous = applied
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if changeZoom { applyZoomOnCurrentDevice(device) }
            if changeExposure, !applyExposure(device) {
                retryControls(attempt)
                return
            }
            if changeFocus {
                if let lens = requested.lens {
                    guard lockLens(device, lens) else {
                        retryControls(attempt)
                        return
                    }
                } else {
                    focusTicket &+= 1
                    lensLockInFlight = false
                    applyContinuousFocus(device)
                    if previous?.lens != nil { showFocus(nil) }
                }
            }
        } catch {
            retryControls(attempt)
            return
        }
        applied = requested
        appliedZoom = zoomFactor
        controlsFailed = false
        if changeZoom { publishMinFocus() }
        if changeZoom || (previous?.lens == nil) != (requested.lens == nil) { refreshMacroControl() }
        publishControlReadiness()
        if previous == nil, activeCaptureID == nil { prepareCapture() }
    }

    private func retryControls(_ attempt: Int) {
        controlsFailed = true
        publishControlReadiness()
        guard attempt < 3 else { return }
        let revision = controlRevision
        queue.asyncAfter(deadline: .now() + .milliseconds(25 << attempt)) { [weak self] in
            guard let self, self.controlRevision == revision else { return }
            self.applyControls(attempt: attempt + 1)
        }
    }

    private enum PendingControl {
        case focus(Float)
        case bias(Float)
        case custom(seconds: Double?, iso: Float?)
    }

    /// Some interrupted device changes never deliver their completion. Verify
    /// readback before unblocking the shutter; never treat elapsed time as success.
    private func watchControl(_ control: PendingControl, ticket: Int, device: AVCaptureDevice) {
        let current = device.exposureDuration.seconds
        var longest = current.isFinite ? current : 0
        if case .custom(let seconds, _) = control { longest = max(longest, seconds ?? 0) }
        let timeout = max(0.8, 0.4 + 3 * longest)
        let deviceID = ObjectIdentifier(device)
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, let device = self.device, ObjectIdentifier(device) == deviceID,
                  self.wantsRunning, self.activeCaptureID == nil else { return }
            switch control {
            case .focus(let position):
                guard self.focusTicket == ticket, self.lensLockInFlight else { return }
                if device.focusMode == .locked, abs(device.lensPosition - position) <= 0.01 {
                    self.completeFocus(ticket: ticket, position: position)
                    return
                }
            case .bias(let ev):
                guard self.exposureTicket == ticket, self.exposurePending else { return }
                if abs(device.exposureTargetBias - ev) <= 0.02 {
                    self.completeExposure(ticket: ticket)
                    return
                }
            case .custom(let seconds, let iso):
                guard self.exposureTicket == ticket, self.exposurePending else { return }
                let timeMatches = seconds.map { abs(device.exposureDuration.seconds / $0 - 1) <= 0.05 } ?? true
                let isoMatches = iso.map { abs(device.iso / $0 - 1) <= 0.05 } ?? true
                if device.exposureMode == .custom, timeMatches, isoMatches {
                    self.completeExposure(ticket: ticket)
                    return
                }
            }
            PerformanceTrace.event("CameraControlTimeout", id: PerformanceTrace.makeID())
            self.cancelWaitingShutter()
            self.invalidateControls()
            self.controlsFailed = true
            self.publishControlReadiness()
            // One automatic retry. A subsequent tap or new dial value can
            // still retry, without a permanent background reconfiguration loop.
            guard !self.retriedMissingCallback, !self.session.isInterrupted else { return }
            self.retriedMissingCallback = true
            self.applyControls()
        }
    }

    private func stopPriorityMeter() {
        priorityMeter = nil
        meterUpdate?.cancel()
        meterUpdate = nil
    }

    private func followPriorityMeter(_ device: AVCaptureDevice) {
        guard priorityMeter == nil else { return }
        priorityMeter = device.observe(\.exposureTargetOffset, options: [.new]) { [weak self] _, _ in
            self?.queue.async { [weak self] in self?.scheduleMeterUpdate() }
        }
    }

    private func scheduleMeterUpdate() {
        guard priorityMeter != nil, meterUpdate == nil, !exposurePending,
              activeCaptureID == nil, waitingShutter == nil, !controlsFailed else { return }
        let ticket = exposureTicket
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.meterUpdate = nil
            guard self.priorityMeter != nil, self.exposureTicket == ticket,
                  let device = self.device, self.wantsRunning, self.session.isRunning,
                  !self.session.isInterrupted, self.activeCaptureID == nil, self.waitingShutter == nil,
                  !self.controlsFailed, !self.exposurePending else { return }
            let error = self.requested.ev - device.exposureTargetBias - device.exposureTargetOffset
            guard error.isFinite, abs(error) >= 0.2 else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                _ = self.applyExposure(device, meteringOnly: true)
            } catch { return }
            if self.exposurePending { self.publishControlReadiness() }
        }
        meterUpdate = work
        queue.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private func completeExposure(ticket: Int) {
        guard exposureTicket == ticket, exposurePending else { return }
        exposurePending = false
        publishControlReadiness()
        scheduleMeterUpdate()
    }

    // Called with the current device locked. Only exposure changes can replace
    // the pending exposure callback; zoom and focus updates leave it intact.
    private func applyExposure(_ device: AVCaptureDevice, meteringOnly: Bool = false) -> Bool {
        if !meteringOnly { stopPriorityMeter() }
        let ev = min(max(requested.ev, device.minExposureTargetBias), device.maxExposureTargetBias)
        exposureTicket &+= 1
        let ticket = exposureTicket
        let previousPending = exposurePending
        exposurePending = false
        let trace = PerformanceTrace.makeID()
        let deviceID = ObjectIdentifier(device)
        let complete: @Sendable (CMTime) -> Void = { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.exposureTicket == ticket, self.exposurePending,
                      let current = self.device, ObjectIdentifier(current) == deviceID else { return }
                PerformanceTrace.event("ExposureApplied", id: trace)
                self.completeExposure(ticket: ticket)
            }
        }
        if !exposureLocked {
            if applied?.manualExposure != false {
                restorePreviewFrameRate(device)
                applyContinuousExposure(device)
            }
            if device.exposureTargetBias != ev || previousPending {
                exposurePending = true
                PerformanceTrace.event("ExposureRequested", id: trace)
                device.setExposureTargetBias(ev, completionHandler: complete)
                watchControl(.bias(ev), ticket: ticket, device: device)
            }
            return true
        }
        guard device.isExposureModeSupported(.custom) else { return false }
        let format = device.activeFormat
        let fixedTime = requested.shutter.map { min(max($0, format.minExposureDuration), format.maxExposureDuration) }
        let fixedISO = requested.iso.map { min(max($0, format.minISO), format.maxISO) }
        var duration = fixedTime ?? device.exposureDuration
        var iso = fixedISO ?? device.iso
        if requested.iso != nil && requested.shutter != nil { iso *= powf(2, ev) }
        iso = min(max(iso, format.minISO), format.maxISO)
        var priority = false
        if #available(iOS 27, *), requested.shutter == nil || requested.iso == nil {
            let time = requested.shutter == nil ? AVCaptureDevice.autoExposureDuration : duration
            let gain = requested.iso == nil ? AVCaptureDevice.autoISO : iso
            if format.supportsExposureModeCustom(lensAperture: AVCaptureDevice.currentLensAperture,
                                                  duration: time, iso: gain) {
                priority = true
                duration = time
                iso = gain
                if device.exposureTargetBias != ev { device.setExposureTargetBias(ev) }
            }
        }
        let useMeter = !priority && (fixedTime == nil || fixedISO == nil)
        if useMeter {
            guard let pair = PriorityExposure.metered(
                seconds: device.exposureDuration.seconds, iso: device.iso,
                offset: device.exposureTargetOffset, bias: device.exposureTargetBias, ev: ev,
                fixedSeconds: fixedTime?.seconds, fixedISO: fixedISO
            ) else { return false }
            let time = fixedTime ?? CMTime(seconds: pair.seconds, preferredTimescale: 1_000_000_000)
            duration = min(max(time, format.minExposureDuration), format.maxExposureDuration)
            iso = min(max(pair.iso, format.minISO), format.maxISO)
            if meteringOnly, abs(log2(duration.seconds / device.exposureDuration.seconds)) < 0.1,
               abs(log2(iso / device.iso)) < 0.1 { return true }
        }
        if !priority {
            guard iso.isFinite, duration.isNumeric else { return false }
            if #available(iOS 27, *),
               !format.supportsExposureModeCustom(lensAperture: AVCaptureDevice.currentLensAperture,
                                                  duration: duration, iso: iso) { return false }
        }
        if priority || fixedTime == nil {
            restorePreviewFrameRate(device)
        } else {
            syncPreviewFrameRate(device, duration: duration)
        }
        exposurePending = true
        PerformanceTrace.event("ExposureRequested", id: trace)
        guard device.hc_setExposure(duration: duration, iso: iso, completionHandler: complete) else {
            exposurePending = false
            return false
        }
        if useMeter { followPriorityMeter(device) }
        watchControl(.custom(seconds: priority && fixedTime == nil ? nil : duration.seconds,
                             iso: priority && fixedISO == nil ? nil : iso), ticket: ticket, device: device)
        return true
    }

    static func clampLens(_ pos: Float) -> Float {
        guard pos.isFinite else { return 1 }
        return min(max(pos, 0), 1)
    }

    private func isCurrentSessionDevice(_ device: AVCaptureDevice) -> Bool {
        device === self.device && session.inputs.contains {
            ($0 as? AVCaptureDeviceInput)?.device === device
        }
    }

    private func completeFocus(ticket: Int, position: Float) {
        guard focusTicket == ticket, lensLockInFlight else { return }
        lensLockInFlight = false
        if let latest = requested.lens, abs(latest - position) > 0.001 {
            applied?.lens = position
            applyControls()
        } else {
            publishControlReadiness()
        }
    }

    private func lockLens(_ device: AVCaptureDevice, _ pos: Float) -> Bool {
        guard focusLocked, isCurrentSessionDevice(device) else { return false }
        let clamped = Self.clampLens(pos)
        if lensLockInFlight { return true }
        guard device.isFocusModeSupported(.locked) else {
            // Fixed-focus constituents have no focus motor to wait for.
            return !device.isFocusModeSupported(.autoFocus) && !device.isFocusModeSupported(.continuousAutoFocus)
        }
        if device.isSmoothAutoFocusSupported && device.isSmoothAutoFocusEnabled {
            device.isSmoothAutoFocusEnabled = false
        }
        guard device.isLockingFocusWithCustomLensPositionSupported else {
            device.focusMode = .locked
            return true
        }
        focusTicket &+= 1
        let ticket = focusTicket
        lensLockInFlight = true
        let ok = device.hc_setFocusModeLocked(withLensPosition: clamped) { [weak self] _ in
            self?.queue.async { [weak self] in
                self?.completeFocus(ticket: ticket, position: clamped)
            }
        }
        if !ok { lensLockInFlight = false; return false }
        watchControl(.focus(clamped), ticket: ticket, device: device)
        showFocus(lastFocusPoint ?? CGPoint(x: 0.5, y: 0.5))
        return true
    }

    private func showFocus(_ point: CGPoint?) {
        focusIndicatorID &+= 1
        let id = focusIndicatorID
        DispatchQueue.main.async {
            self.focusIndicator = point
        }
        guard point != nil else { return }
        queue.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.focusIndicatorID == id else { return }
            DispatchQueue.main.async {
                self.focusIndicator = nil
            }
        }
    }

    private func applyZoomOnCurrentDevice(_ device: AVCaptureDevice) {
        let display = zoomFactor / max(wideFactor, 0.01)
        let z: CGFloat
        if usingPhysical {
            switch device.deviceType {
            case .builtInUltraWideCamera:
                z = device.minAvailableVideoZoomFactor
            case .builtInTelephotoCamera:
                let extra = display / max(teleNative, 0.01)
                z = extra <= 1.12
                    ? device.minAvailableVideoZoomFactor
                    : min(max(extra, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            default:
                z = min(max(display, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            }
        } else {
            z = min(max(zoomFactor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        }
        device.videoZoomFactor = z
        applyDistortion(device, zoom: usingPhysical ? zoomFactor : z)
    }

    private static func makeStops(_ device: AVCaptureDevice) -> [LensStop] {
        let minZ = device.minAvailableVideoZoomFactor
        let maxZ = device.maxAvailableVideoZoomFactor
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors
            .map { CGFloat(truncating: $0) }
            .filter { $0 <= maxZ + 0.01 }
        let hasUltra = minZ < 0.99 || device.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        let wide: CGFloat
        if hasUltra, minZ < 0.99 {
            wide = 1
        } else if hasUltra, let first = switchOvers.first, first > minZ + 0.05 {
            wide = first
        } else {
            wide = minZ
        }
        var factors: [CGFloat] = [minZ]
        if abs(wide - minZ) > 0.05 { factors.append(wide) }
        for stop in switchOvers where stop > wide + 0.05 {
            factors.append(stop)
        }
        for display in [1.5, 2.0] {
            let factor = wide * display
            guard factor <= maxZ + 0.01 else { continue }
            if factors.contains(where: { abs($0 - factor) < 0.08 }) { continue }
            factors.append(factor)
        }
        factors.sort()
        var seen = Set<CGFloat>()
        return factors.compactMap { factor in
            let rounded = (factor * 100).rounded() / 100
            guard seen.insert(rounded).inserted else { return nil }
            let display = factor / max(wide, 0.01)
            return LensStop(factor: factor, zoomLabel: zoomLabel(display), mmLabel: mmLabel(display))
        }
    }

    private static func zoomLabel(_ display: CGFloat) -> String {
        if abs(display - display.rounded()) < 0.05 {
            return "\(Int(display.rounded()))×"
        }
        return String(format: "%.1f×", display)
    }

    private static func mmLabel(_ display: CGFloat) -> String {
        "\(Int((24 * display).rounded()))mm"
    }

    static func focusDistance(slider: Float, minFocus: Double = 0.2) -> Double {
        let t = Double(min(max(slider, 0), 1))
        if t >= 0.97 { return .infinity }
        return minFocus / max(1 - t, 0.02)
    }

    static func slider(distance meters: Double, minFocus: Double = 0.2) -> Float {
        guard meters.isFinite, meters > 0 else { return 1 }
        if meters <= minFocus { return 0 }
        return Float(min(max(1 - minFocus / meters, 0), 1))
    }

    static func formatFocus(_ meters: Double) -> String {
        if !meters.isFinite { return "∞" }
        if meters >= 9.5 { return String(format: "%.0f", meters) }
        if abs(meters - meters.rounded()) < 0.05 {
            return "\(Int(meters.rounded()))"
        }
        return String(format: "%.1f", meters)
    }

    static func focusTicks(minFocus: Double) -> [(CGFloat, String)] {
        let near = max(minFocus, 0.05)
        var ticks: [(CGFloat, String)] = [(0, formatFocus(near))]
        var lastT: CGFloat = 0
        for meters in [0.5, 1.0, 2.0, 5.0, 10.0] {
            guard meters > near * 1.15 else { continue }
            let t = CGFloat(slider(distance: meters, minFocus: near))
            guard t > lastT + 0.12, t < 0.90 else { continue }
            ticks.append((t, formatFocus(meters)))
            lastT = t
            if ticks.count >= 3 { break }
        }
        ticks.append((1, "∞"))
        return ticks
    }

    private static func remapLens(_ p: Float, from old: AVCaptureDevice, to new: AVCaptureDevice) -> Float {
        let distance = focusDistance(slider: p, minFocus: minFocusMeters(old))
        return slider(distance: distance, minFocus: minFocusMeters(new))
    }

    private func publishMinFocus() {
        let source = usingPhysical ? device : physicalForZoom()
        let meters = Self.minFocusMeters(source)
        DispatchQueue.main.async { self.currentMinFocusMeters = meters }
    }

    private static func minFocusMeters(_ device: AVCaptureDevice?) -> Double {
        guard let device else { return 0.2 }
        let meters = Double(device.minimumFocusDistance) / 1000
        if meters >= 0.05, meters <= 5 { return meters }
        switch device.deviceType {
        case .builtInUltraWideCamera: return 0.12
        case .builtInTelephotoCamera: return 1.2
        default: return 0.2
        }
    }

    private func applyContinuousFocus(_ device: AVCaptureDevice) {
        if device.isSmoothAutoFocusSupported && device.isSmoothAutoFocusEnabled {
            device.isSmoothAutoFocusEnabled = false
        }
        if focusLocked { return }
        if device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        }
    }

    private func applyContinuousExposure(_ device: AVCaptureDevice) {
        if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
    }

    private func syncPreviewFrameRate(_ device: AVCaptureDevice, duration: CMTime) {
        let seconds = CMTimeGetSeconds(duration)
        guard seconds > 1.0 / 24.0 else {
            restorePreviewFrameRate(device)
            return
        }
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard let range = ranges.max(by: { $0.maxFrameDuration < $1.maxFrameDuration }) ?? ranges.first else { return }
        var frame = duration
        if CMTimeCompare(frame, range.minFrameDuration) < 0 { frame = range.minFrameDuration }
        if CMTimeCompare(frame, range.maxFrameDuration) > 0 { frame = range.maxFrameDuration }
        let key = ObjectIdentifier(device)
        guard slowFrames[key] != frame || device.activeVideoMaxFrameDuration != frame else { return }
        // Only relax the upper bound. Pinning both bounds to a slow exposure
        // prevents preview from recovering promptly as the dial moves back.
        device.activeVideoMaxFrameDuration = frame
        slowFrames[key] = frame
    }

    private func restorePreviewFrameRate(_ device: AVCaptureDevice) {
        guard slowFrames.removeValue(forKey: ObjectIdentifier(device)) != nil else { return }
        device.activeVideoMaxFrameDuration = .invalid
    }

    private func applyDistortion(_ device: AVCaptureDevice, zoom: CGFloat) {
        guard device.isGeometricDistortionCorrectionSupported else { return }
        let enabled = zoom < wideFactor * 0.98
        if device.isGeometricDistortionCorrectionEnabled != enabled {
            device.isGeometricDistortionCorrectionEnabled = enabled
        }
    }

    private func makeSettings() -> AVCapturePhotoSettings {
        let settings: AVCapturePhotoSettings
        let rawType = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
            AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
        })
        if photoOutput.isAppleProRAWEnabled, let rawType {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
        } else if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }
        settings.photoQualityPrioritization = photoOutput.isAppleProRAWEnabled ? .balanced : .speed
        if photoOutput.supportedFlashModes.contains(flashOn ? .on : .off) {
            settings.flashMode = flashOn ? .on : .off
        }
        return settings
    }

    private func finishCapture(_ data: Data?, id: Int64) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard activeCaptureID == id else { return }
        let callbacks = captureCallbacks
        captureCallbacks = nil
        activeCaptureID = nil
        capturedPhotoData = nil
        captureTimeout?.cancel()
        captureTimeout = nil
        if let callbacks {
            PerformanceTrace.event(data == nil ? "ShutterCaptureFailed" : "ShutterDelivered", id: callbacks.trace)
            let completion = callbacks.completion
            DispatchQueue.main.async { completion(data) }
        }
    }

    static func mockJPEG() -> Data? {
        let size = CGSize(width: 1512, height: 2016)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let hue = CGFloat((Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 12)) / 12)
        let image = renderer.image { ctx in
            let colors = [
                UIColor(hue: hue, saturation: 0.28, brightness: 0.78, alpha: 1).cgColor,
                UIColor(hue: hue + 0.12, saturation: 0.35, brightness: 0.42, alpha: 1).cgColor
            ]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            UIColor(white: 1, alpha: 0.18).setFill()
            UIBezierPath(ovalIn: CGRect(x: size.width * 0.18, y: size.height * 0.22, width: size.width * 0.45, height: size.width * 0.45)).fill()
        }
        return image.jpegData(compressionQuality: 0.86)
    }

    func setAperture(_ value: Float) {
        #if DEBUG
        guard value.isFinite, value > 0.4, value < 32 else { return }
        queue.async { [weak self] in
            guard let self, let device = self.device else { return }
            guard Self.applyAperture(device, value) else { return }
            DispatchQueue.main.async { self.currentAperture = value }
        }
        #endif
    }

    private func probeAperture(_ device: AVCaptureDevice) {
        #if DEBUG
        var found: [Float] = []
        let keys = ["supportedApertures", "availableApertureValues", "supportedApertureValues"]
        for key in keys {
            guard let any = Self.safeValue(device, key) else { continue }
            if let nums = any as? [NSNumber] {
                found = nums.map { $0.floatValue }
                break
            }
            if let vals = any as? [Float] {
                found = vals
                break
            }
        }
        found = found.filter { $0 > 0.4 && $0 < 32 }.sorted()
        #else
        let found: [Float] = []
        #endif
        let current = device.lensAperture
        DispatchQueue.main.async {
            self.apertureStops = found
            self.currentAperture = current > 0 ? current : found.first
        }
    }

    #if DEBUG
    private static func applyAperture(_ device: AVCaptureDevice, _ value: Float) -> Bool {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            return HCSetApertureSafely(device, value)
        } catch {
            return false
        }
    }

    private static func safeValue(_ object: NSObject, _ key: String) -> Any? {
        HCValueForKeySafely(object, key)
    }
    #endif
}

extension CameraSession: AVCapturePhotoOutputReadinessCoordinatorDelegate {
    func readinessCoordinator(_ coordinator: AVCapturePhotoOutputReadinessCoordinator,
                              captureReadinessDidChange readiness: AVCapturePhotoOutput.CaptureReadiness) {
        let ready = readiness == .ready
        if outputReady != ready {
            outputReady = ready
            if ready { PerformanceTrace.event("CameraOutputReady", id: PerformanceTrace.makeID()) }
        }
        if ready { queue.async { [weak self] in self?.submitIfReady() } }
    }
}

extension CameraSession: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        let id = resolvedSettings.uniqueID
        queue.async {
            guard self.activeCaptureID == id, let callbacks = self.captureCallbacks,
                  let began = callbacks.exposureBegan else { return }
            self.captureCallbacks?.exposureBegan = nil
            PerformanceTrace.event("ShutterExposureBegan", id: callbacks.trace)
            DispatchQueue.main.async { began() }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        let id = resolvedSettings.uniqueID
        queue.async {
            guard self.activeCaptureID == id, let callbacks = self.captureCallbacks,
                  let ended = callbacks.exposureEnded else { return }
            self.captureCallbacks?.exposureBegan = nil
            self.captureCallbacks?.exposureEnded = nil
            PerformanceTrace.event("ShutterExposureEnded", id: callbacks.trace)
            DispatchQueue.main.async { ended() }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let id = resolvedSettings.uniqueID
        let failed = error != nil
        queue.async {
            self.finishCapture(failed ? nil : self.capturedPhotoData, id: id)
            self.resumeControls()
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        let timestamp = photo.timestamp
        let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let iso = (exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.floatValue
        let shutter = (exif?[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue
        let data = error == nil ? photo.fileDataRepresentation() : nil
        queue.async {
            guard self.activeCaptureID == id else { return }
            self.lock.withLock {
                if let iso, iso.isFinite, iso > 0 { self.meterSnapshot.iso = iso }
                if let shutter, shutter.isFinite, shutter > 0 { self.meterSnapshot.shutter = shutter }
            }
            self.capturedPhotoData = data
            if timestamp.isNumeric, let callbacks = self.captureCallbacks, let clock = callbacks.captureClock {
                let sensorTime = CMSyncConvertTime(timestamp, from: clock, to: CMClockGetHostTimeClock())
                let offset = CMTimeGetSeconds(CMTimeSubtract(sensorTime, callbacks.requestHostTime)) * 1000
                if offset.isFinite { PerformanceTrace.shutterSensorOffset(offset, id: callbacks.trace) }
            }
        }
    }
}
