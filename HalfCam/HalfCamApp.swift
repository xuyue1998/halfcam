import SwiftUI
import UIKit
import UserNotifications

/// Keep the compact camera upright. On a larger inner display the split
/// camera can also rotate into landscape, independently of the cover screen.
@available(iOS 27, *)
private final class CameraSceneDelegate: NSObject, UIWindowSceneDelegate {
    private func expanded(_ size: CGSize) -> Bool {
        min(size.width, size.height) >= 520
    }

    func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask {
        if windowScene.traitCollection.userInterfaceIdiom == .pad { return .all }
        return expanded(windowScene.effectiveGeometry.coordinateSpace.bounds.size) ? .allButUpsideDown : .portrait
    }

    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previous: UIWindowScene.Geometry) {
        guard windowScene.traitCollection.userInterfaceIdiom == .phone,
              expanded(previous.coordinateSpace.bounds.size) != expanded(windowScene.effectiveGeometry.coordinateSpace.bounds.size)
        else { return }
        windowScene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}

@MainActor
final class NotifyAdaptor: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var model: AppModel? {
        didSet {
            if pendingDarkboxOpen, let model {
                pendingDarkboxOpen = false
                model.openDarkboxFromNotify()
            }
        }
    }
    private var pendingDarkboxOpen = false

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // SwiftUI installs a forwarding delegate on the session. Feeding that
        // delegate back into the scene configuration can recurse during launch.
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if #available(iOS 27, *), session.role == .windowApplication {
            configuration.delegateClass = CameraSceneDelegate.self
        }
        return configuration
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        model?.developMemoryWarning()
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run {
            if let model {
                model.openDarkboxFromNotify()
            } else {
                pendingDarkboxOpen = true
            }
        }
    }
}

@main
struct HalfCamApp: App {
    @UIApplicationDelegateAdaptor(NotifyAdaptor.self) private var notify
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // A processing launch may not create a window or call onAppear.
        BackupService.shared.register(model: model)
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                if model.libraryReady {
                    RootView()
                } else {
                    Color("LaunchBackground").ignoresSafeArea()
                }
            }
                .environment(model)
                .preferredColorScheme(.dark)
                .onAppear { notify.model = model }
                .onOpenURL { url in
                    if url.host == "darkbox" {
                        model.openDarkboxFromNotify()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                    object: NSUbiquitousKeyValueStore.default).receive(on: RunLoop.main)) { note in
                    model.bodyCloudChanged(note)
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSUbiquityIdentityDidChange)
                    .receive(on: RunLoop.main)) { _ in
                    model.membership.refreshPaperCloud()
                    model.retryPaperDebits()
                    model.refreshBodyCloud()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in
                    model.setDevelopActive(false, unlocked: UIApplication.shared.isProtectedDataAvailable)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
                    model.setDevelopActive(true, unlocked: UIApplication.shared.isProtectedDataAvailable)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                    BackupService.shared.protectedDataUnavailable()
                    model.cancelLibraryMaintenance()
                    model.setDevelopActive(false, unlocked: false)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    model.setDevelopActive(scenePhase == .active, unlocked: true)
                    BackupService.shared.protectedDataAvailable()
                    if scenePhase == .active {
                        model.membership.refreshPaperCloud()
                        model.retryPaperDebits()
                        model.refreshBodyCloud()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                    model.wakeDevelop()
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    InteractionMonitor.shared.setActive(phase == .active)
                    BackupService.shared.setActive(phase == .active, model: model)
                    model.setDevelopActive(phase == .active, unlocked: UIApplication.shared.isProtectedDataAvailable)
                    if phase == .active {
                        Soundboard.shared.active = true
                        Haptics.shared.activate()
                        UIApplication.shared.isIdleTimerDisabled = true
                        if model.libraryReady { model.rolloverMonth() }
                        model.refreshBodyCloud()
                    } else {
                        model.cancelLibraryMaintenance()
                        Soundboard.shared.active = false
                        Haptics.shared.suspend()
                    }
                    if phase == .background {
                        UIApplication.shared.isIdleTimerDisabled = false
                        model.flushBodyHistory()
                        model.flushPersistence()
                    }
                }
                .task(id: scenePhase == .active && model.libraryReady) {
                    guard scenePhase == .active, model.libraryReady else { return }
                    await model.resumeAfterPreview()
                }
        }
    }
}
