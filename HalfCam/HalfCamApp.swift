import SwiftUI
import UIKit
import UserNotifications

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
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .onAppear { notify.model = model }
                .onOpenURL { url in
                    if url.host == "darkbox" {
                        model.openDarkboxFromNotify()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in
                    model.setDevelopActive(false, unlocked: UIApplication.shared.isProtectedDataAvailable)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
                    model.setDevelopActive(true, unlocked: UIApplication.shared.isProtectedDataAvailable)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                    model.setDevelopActive(false, unlocked: false)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    model.setDevelopActive(scenePhase == .active, unlocked: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                    model.wakeDevelop()
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    model.setDevelopActive(phase == .active, unlocked: UIApplication.shared.isProtectedDataAvailable)
                    if phase == .active {
                        Soundboard.shared.active = true
                        UIApplication.shared.isIdleTimerDisabled = true
                        model.rolloverMonth()
                    } else {
                        Soundboard.shared.active = false
                        Haptics.shared.suspend()
                    }
                    if phase == .background {
                        UIApplication.shared.isIdleTimerDisabled = false
                        model.flushPersistence()
                    }
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    await model.resumeAfterPreview()
                }
        }
    }
}
