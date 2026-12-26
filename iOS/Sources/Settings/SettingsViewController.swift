import ServerMonitorCore
import UIKit

/// Tab 3: App preferences (sampling interval, speed unit, chart range, display filters,
/// Demo Mode, and secondary Known Hosts management).
final class SettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case monitoring
        case filters
        case security
        case demo
        case about
    }

    private struct SettingsStamp: Equatable {
        let refreshInterval: RefreshInterval
        let speedUnit: SpeedUnit
        let chartTimeRange: ChartTimeRange
        let showVirtual: Bool
        let showAllMounts: Bool
        let demoMode: Bool
        let keepScreenAwake: Bool
        let knownHostsCount: Int
    }

    private let container: AppContainer
    private var isViewVisible = false
    private var lastStamp: SettingsStamp?

    init(container: AppContainer) {
        self.container = container
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
        navigationItem.largeTitleDisplayMode = .automatic
        tableView.backgroundColor = Theme.pageBackground
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        setNeedsUpdateProperties()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isViewVisible = false
    }

    override func updateProperties() {
        super.updateProperties()
        guard isViewVisible else { return }
        let s = container.settings
        let stamp = SettingsStamp(
            refreshInterval: s.refreshInterval,
            speedUnit: s.speedUnit,
            chartTimeRange: s.chartTimeRange,
            showVirtual: s.showVirtualNetworkInterfaces,
            showAllMounts: s.showAllDiskMounts,
            demoMode: s.demoModeEnabled,
            keepScreenAwake: container.keepScreenAwake,
            knownHostsCount: container.hostKeyVerifier.listTrustedHosts().count
        )
        guard stamp != lastStamp else { return }
        lastStamp = stamp
        tableView.reloadData()
    }

    // MARK: - Table Data Source

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .monitoring: return 4
        case .filters: return 2
        case .security: return 1
        case .demo: return 1
        case .about: return 2
        case .none: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .monitoring: return "采集与展示"
        case .filters: return "数据过滤"
        case .security: return "安全与主机指纹"
        case .demo: return "演示模式"
        case .about: return "关于"
        case .none: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .security:
            return "采用 TOFU（首次信任）策略校验远端 SSH 主机指纹；如果服务器重装系统导致指纹变更，可在此移除旧记录。"
        case .demo:
            return "开启后使用本地模拟服务器与实时波形数据（含 GPU、Docker 容器与 Top 20 进程），不会影响已保存的真实服务器。"
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let settings = container.settings

        switch Section(rawValue: indexPath.section) {
        case .monitoring:
            if indexPath.row == 3 {
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.selectionStyle = .none
                cell.textLabel?.text = "前台保持屏幕常亮"
                let toggle = UISwitch()
                toggle.isOn = container.keepScreenAwake
                toggle.addTarget(self, action: #selector(handleKeepScreenAwakeToggle(_:)), for: .valueChanged)
                cell.accessoryView = toggle
                return cell
            }
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.accessoryType = .disclosureIndicator
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "刷新频率"
                cell.detailTextLabel?.text = settings.refreshInterval.label
            case 1:
                cell.textLabel?.text = "网速单位"
                cell.detailTextLabel?.text = settings.speedUnit.label
            default:
                cell.textLabel?.text = "图表时间窗口"
                cell.detailTextLabel?.text = settings.chartTimeRange.label
            }
            return cell

        case .filters:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let toggle = UISwitch()
            if indexPath.row == 0 {
                cell.textLabel?.text = "显示虚拟网卡（docker / veth）"
                toggle.isOn = settings.showVirtualNetworkInterfaces
                toggle.addTarget(self, action: #selector(handleVirtualNetToggle(_:)), for: .valueChanged)
            } else {
                cell.textLabel?.text = "显示系统虚拟挂载点"
                toggle.isOn = settings.showAllDiskMounts
                toggle.addTarget(self, action: #selector(handleAllMountsToggle(_:)), for: .valueChanged)
            }
            cell.accessoryView = toggle
            return cell

        case .security:
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.accessoryType = .disclosureIndicator
            cell.imageView?.image = UIImage(systemName: "checkmark.shield")
            cell.textLabel?.text = "已信任主机（Known Hosts）"
            let count = container.hostKeyVerifier.listTrustedHosts().count
            cell.detailTextLabel?.text = "\(count) 台"
            return cell

        case .demo:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.textLabel?.text = "开启演示模式"
            let toggle = UISwitch()
            toggle.isOn = settings.demoModeEnabled
            toggle.addTarget(self, action: #selector(handleDemoModeToggle(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            return cell

        case .about:
            let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.selectionStyle = .none
            if indexPath.row == 0 {
                cell.textLabel?.text = "版本"
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
                cell.detailTextLabel?.text = "v\(version) (\(build))"
            } else {
                cell.textLabel?.text = "传输引擎"
                cell.detailTextLabel?.text = "swift-nio-ssh · 纯 UIKit"
            }
            return cell

        case .none:
            return UITableViewCell()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        switch Section(rawValue: indexPath.section) {
        case .monitoring:
            switch indexPath.row {
            case 0: presentIntervalPicker()
            case 1: presentSpeedUnitPicker()
            case 2: presentChartRangePicker()
            default: break
            }

        case .security:
            let knownHostsVC = KnownHostsViewController(verifier: container.hostKeyVerifier)
            knownHostsVC.hidesBottomBarWhenPushed = true
            navigationController?.pushViewController(knownHostsVC, animated: true)

        default:
            break
        }
    }

    // MARK: - Pickers & Toggles

    private func presentIntervalPicker() {
        let sheet = UIAlertController(title: "刷新频率", message: "所有在线 SSH 会话将立即生效", preferredStyle: .actionSheet)
        for option in RefreshInterval.allCases {
            sheet.addAction(UIAlertAction(title: option.label, style: .default) { [weak self] _ in
                Haptics.light()
                self?.container.store.setRefreshInterval(option)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func presentSpeedUnitPicker() {
        let sheet = UIAlertController(title: "网速单位", message: nil, preferredStyle: .actionSheet)
        for option in SpeedUnit.allCases {
            sheet.addAction(UIAlertAction(title: option.label, style: .default) { [weak self] _ in
                Haptics.light()
                self?.container.settings.speedUnit = option
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func presentChartRangePicker() {
        let sheet = UIAlertController(title: "图表时间窗口", message: nil, preferredStyle: .actionSheet)
        for option in ChartTimeRange.allCases {
            sheet.addAction(UIAlertAction(title: option.label, style: .default) { [weak self] _ in
                Haptics.light()
                self?.container.settings.chartTimeRange = option
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    @objc private func handleKeepScreenAwakeToggle(_ sender: UISwitch) {
        Haptics.light()
        container.keepScreenAwake = sender.isOn
    }

    @objc private func handleVirtualNetToggle(_ sender: UISwitch) {
        container.settings.showVirtualNetworkInterfaces = sender.isOn
    }

    @objc private func handleAllMountsToggle(_ sender: UISwitch) {
        container.settings.showAllDiskMounts = sender.isOn
    }

    @objc private func handleDemoModeToggle(_ sender: UISwitch) {
        Haptics.light()
        container.store.setDemoMode(sender.isOn)
    }
}
