import ServerMonitorCore
import UIKit

/// Root 4-Tab controller: 服务器 / 容器 / SSH 密钥 / 设置.
/// Uses native iOS 26/27 `updateProperties()` Observation tracking for global TOFU host-key alerts & errors.
final class MainTabBarController: UITabBarController {
    private let container: AppContainer
    private var presentedChallengeID: UUID?
    private var lastShownErrorMessage: String?

    init(container: AppContainer) {
        self.container = container
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureTabs()
    }

    override func updateProperties() {
        super.updateProperties()
        let challenge = container.store.pendingHostKeyChallenge
        let errorMessage = container.store.lastErrorMessage

        if let challenge, presentedChallengeID != challenge.id {
            presentedChallengeID = challenge.id
            HostKeyAlertPresenter.present(
                challenge: challenge,
                from: topMostViewController(),
                onApprove: { [weak self] in
                    self?.presentedChallengeID = nil
                    self?.container.store.approveHostKey(challenge)
                },
                onReject: { [weak self] in
                    self?.presentedChallengeID = nil
                    self?.container.store.rejectHostKey(challenge)
                }
            )
        } else if challenge == nil {
            presentedChallengeID = nil
        }

        if let errorMessage, !errorMessage.isEmpty, errorMessage != lastShownErrorMessage {
            lastShownErrorMessage = errorMessage
            presentGlobalError(errorMessage)
        }
    }

    private func configureTabs() {
        let serversVC = ServerListViewController(container: container)
        let serversNav = UINavigationController(rootViewController: serversVC)
        serversNav.navigationBar.prefersLargeTitles = true
        serversNav.tabBarItem = UITabBarItem(
            title: "服务器",
            image: UIImage(systemName: "server.rack"),
            selectedImage: UIImage(systemName: "server.rack")
        )

        let containersVC = ContainerListViewController(container: container)
        let containersNav = UINavigationController(rootViewController: containersVC)
        containersNav.navigationBar.prefersLargeTitles = true
        containersNav.tabBarItem = UITabBarItem(
            title: "容器",
            image: UIImage(systemName: "shippingbox"),
            selectedImage: UIImage(systemName: "shippingbox.fill")
        )

        let sshKeyVC = SSHKeyViewController(container: container)
        let sshKeyNav = UINavigationController(rootViewController: sshKeyVC)
        sshKeyNav.navigationBar.prefersLargeTitles = true
        sshKeyNav.tabBarItem = UITabBarItem(
            title: "SSH 密钥",
            image: UIImage(systemName: "key"),
            selectedImage: UIImage(systemName: "key.fill")
        )

        let settingsVC = SettingsViewController(container: container)
        let settingsNav = UINavigationController(rootViewController: settingsVC)
        settingsNav.navigationBar.prefersLargeTitles = true
        settingsNav.tabBarItem = UITabBarItem(
            title: "设置",
            image: UIImage(systemName: "gearshape"),
            selectedImage: UIImage(systemName: "gearshape.fill")
        )

        viewControllers = [serversNav, containersNav, sshKeyNav, settingsNav]
    }

    private func presentGlobalError(_ message: String) {
        let presenter = topMostViewController()
        guard !(presenter is UIAlertController) else { return }
        let alert = UIAlertController(title: "提示", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default) { [weak self] _ in
            self?.container.store.lastErrorMessage = nil
            self?.lastShownErrorMessage = nil
        })
        presenter.present(alert, animated: true)
    }

    private func topMostViewController() -> UIViewController {
        var current: UIViewController = self
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }
}
