import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private var container: AppContainer? {
        (UIApplication.shared.delegate as? AppDelegate)?.container
    }

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene,
              let container else { return }

        container.bootstrapIfNeeded()

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = MainTabBarController(container: container)
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        container?.applyIdleTimerState(isActive: false)
        container?.store.handleSystemWillSleep()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        container?.applyIdleTimerState(isActive: true)
        container?.store.handleSystemDidWake()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        container?.applyIdleTimerState(isActive: true)
    }
}
