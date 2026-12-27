import UIKit

/// Lets a screen turn itself sideways and fill the whole display, without the phone being tilted,
/// then hand control back. SnoopTV is otherwise locked to the orientations in Info.plist
/// (portrait and both landscapes, never upside down).
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock = UIInterfaceOrientationMask.allButUpsideDown

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }
}

enum Orientation {
    /// `mask` governs what the phone may settle into from here on (so a physical turn between
    /// the two landscape directions still works). `request` is a one-off nudge to flip there now.
    @MainActor
    static func set(allow mask: UIInterfaceOrientationMask, andRotateTo request: UIInterfaceOrientationMask? = nil) {
        AppDelegate.orientationLock = mask
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else { return }
        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if let request {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: request)) { _ in }
        }
    }
}
