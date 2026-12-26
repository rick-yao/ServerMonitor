import ServerMonitorCore
import UIKit

@MainActor
enum HostKeyAlertPresenter {
    static func present(
        challenge: HostKeyChallenge,
        from presenter: UIViewController,
        onApprove: @escaping @MainActor () -> Void,
        onReject: @escaping @MainActor () -> Void
    ) {
        Haptics.warning()

        let endpoint = challenge.port == 22 ? challenge.host : "\(challenge.host):\(challenge.port)"
        let message = """
        首次连接主机 \(endpoint)，请核对服务器公钥指纹：

        算法：\(challenge.keyType)
        指纹：\(challenge.fingerprintSHA256)

        信任后将保存到本机已知主机列表并自动继续连接。
        """

        let alert = UIAlertController(
            title: "验证未知主机密钥",
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "拒绝连接", style: .cancel) { _ in
            onReject()
        })
        alert.addAction(UIAlertAction(title: "信任并连接", style: .default) { _ in
            Haptics.success()
            onApprove()
        })

        if presenter.presentedViewController == nil {
            presenter.present(alert, animated: true)
        } else {
            presenter.presentedViewController?.present(alert, animated: true)
        }
    }
}
