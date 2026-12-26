# ServerMonitorCore API 文档与 iOS（UIKit）接入指南

本文档面向 **iOS（纯 UIKit）** 或 **macOS** 前端工程，提供 `ServerMonitorCore` 全部公开 API、数据流契约、依赖注入方式以及接入纯 Swift SSH 传输层（`Citadel` / `swift-nio-ssh`）的完整落地指南。

---

## 1. 整体分层与数据流

```text
┌────────────────────────────────────────────────────────────────────────────┐
│                      客户端 UI 层（iOS UIKit / macOS）                      │
│   读取 MonitorStore / ServerRuntimeState（@Observable）并触发用户操作        │
└───────────────────────────────────┬────────────────────────────────────────┘
                                    │ 依赖注入 MonitorServices
┌───────────────────────────────────▼────────────────────────────────────────┐
│                       ServerMonitorCore（本包，零 UI 依赖）                 │
│                                                                            │
│  MonitorStore (@MainActor @Observable)                                     │
│   ├── ServerConfigStore          (servers.json 原子持久化)                  │
│   ├── KeychainService            (iOS: 原生 Keychain / macOS: AES-GCM Vault)│
│   ├── ManagedSSHKeyService       (CryptoKit Ed25519 专属密钥生成与公钥编码)  │
│   ├── RemoteCollectorScriptProvider (无代理 POSIX sh：自动识别 Linux & macOS) │
│   ├── StreamFrameAccumulator     (增量字节流分帧器 -> static / metric block) │
│   ├── RemoteMetricsParser (actor)(有状态解析 Linux + macOS -> Snapshot/Point)│
│   ├── LocalMacMonitorSession     (#if os(macOS) 本机免 SSH 会话，同协议实现) │
│   ├── RingBuffer<TimeSeriesPoint>(固定 900 点 = 15 分钟 O(1) 环形缓存)       │
│   └── MetricFormatters           (纯 Swift 高性能格式化器)                  │
└───────────────────────────────────┬────────────────────────────────────────┘
                                    │ 唯一需要平台侧实现的协议：
                                    │ SSHSessionFactory / SSHMonitoringSession
                                    │ + HostKeyVerifying
┌───────────────────────────────────▼────────────────────────────────────────┐
│                 平台 SSH 传输层（iOS: Citadel / swift-nio-ssh）             │
│   建立 SSH 会话 -> 写入 RemoteCollectorScript -> 把 stdout 喂给分帧器与解析器 │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 2. 依赖注入容器：`MonitorServices`

`MonitorStore` 不直接硬编码任何平台 SSH 实现，所有底层能力都通过 `MonitorServices` 注入：

```swift
public struct MonitorServices: Sendable {
    public var configStore: any ServerConfigStoring
    public var keychainStore: any KeychainStoring
    public var sshConfigImporter: any SSHConfigImporting
    public var hostKeyVerifier: any HostKeyVerifying
    public var sessionFactory: any SSHSessionFactory
    public var launchAtLoginManager: any LaunchAtLoginManaging
    public var managedSSHKeyManager: any ManagedSSHKeyManaging
}
```

### iOS 端各服务哪些直接复用、哪些需要实现？

| 字段 | 协议 | iOS 端做法 |
|---|---|---|
| `configStore` | `ServerConfigStoring` | **直接复用** `ServerConfigStore()`（自动存入 iOS App 的 `Application Support/ServerMonitor/servers.json`） |
| `keychainStore` | `KeychainStoring` | **直接复用** `KeychainService()`（iOS 上自动走原生沙盒 Keychain，静默无弹窗） |
| `managedSSHKeyManager` | `ManagedSSHKeyManaging` | **直接复用** `ManagedSSHKeyService()`（纯 `CryptoKit` 生成 Ed25519，iOS 存入原生 Keychain） |
| `sshConfigImporter` | `SSHConfigImporting` | 直接传 `StubSSHConfigImporter()`（iOS 无 `~/.ssh/config`） |
| `launchAtLoginManager` | `LaunchAtLoginManaging` | 直接传 `StubLaunchAtLoginManager()`（iOS 无开机自启） |
| `hostKeyVerifier` | `HostKeyVerifying` | **iOS 需实现**：把已信任的 `host:port -> keyType + publicKey` 存入 App 私有 `known_hosts`（JSON 或文本文件），首次连接返回 `.untrusted(HostKeyChallenge)` 弹确认框 |
| `sessionFactory` | `SSHSessionFactory` | **iOS 需实现**：基于 `Citadel` / `swift-nio-ssh` 实现 `SSHMonitoringSession` |

---

## 3. 核心协议契约（iOS 传输层必读）

### 3.1 `SSHSessionFactory` 与 `SSHMonitoringSession`

```swift
public enum SSHSessionEvent: Sendable {
    case stateChanged(ServerConnectionState)
    case staticInfo(StaticSystemInfo)
    case metricFrame(ParsedMetricFrame)
    case latencyMeasured(Double)
    case diagnostic(String)
}

public protocol SSHMonitoringSession: Sendable {
    var serverId: UUID { get }
    var events: AsyncStream<SSHSessionEvent> { get }

    func start() async
    func stop() async
    func terminateImmediately()
    func updateInterval(_ interval: RefreshInterval) async
    func setProcessCollectionEnabled(_ enabled: Bool) async
    func pause() async
    func resume() async
}

public protocol SSHSessionFactory: Sendable {
    func makeSession(
        for config: ServerConfig,
        initialInterval: RefreshInterval,
        includeProcesses: Bool
    ) -> any SSHMonitoringSession
}
```

### 3.2 iOS SSH 会话标准实现流程（配合 `Citadel` / `swift-nio-ssh`）

在你的 iOS `SSHMonitoringSession` 实现中，复用 `ServerMonitorCore` 的完整流式管线只需 6 步：

1. **认证凭证获取**：
   - `case .managedKey`：调用 `let seed = try managedKeyManager.loadRawPrivateKeySeed()`，直接构造 `try Curve25519.Signing.PrivateKey(rawRepresentation: seed)` 传给 `swift-nio-ssh` / `Citadel`（全程在内存，不写盘！）。
   - `case .password`：调用 `try keychainStore.loadPassword(for: config.id)`。
   - `case .keyFile(let rawKeyOrPath)`：iOS 上可将用户粘贴/导入的 PEM 内容或导入文件路径加载为私钥。
   - `case .sshConfig`：iOS 上可提示用户改用「专属密钥」或「密码」。
2. **主机指纹校验（TOFU）**：
   - 在 SSH 握手 `NIOSSHClientServerAuthenticationDelegate` 回调中拿到服务端公钥，计算 SHA-256 指纹并与本地 `known_hosts` 对比：
     - 匹配 -> 放行；
     - 首次未知 -> 通过 `continuation.yield(.stateChanged(.awaitingHostKey(challenge)))` 挂起，用户点信任后调用 `store.approveHostKey(challenge)`，会自动触发 `hostKeyVerifier.trustHostKey(challenge)` 并自动重连；
     - 指纹变更 -> 拒绝连接并上报 `.failed("主机密钥已变更...")`。
3. **生成并发送远端采集脚本（自动兼容 Linux 与 macOS）**：
   ```swift
   let provider = RemoteCollectorScriptProvider()
   let script = provider.makeCollectorScript(
       intervalSeconds: interval.rawValue,
       includeProcesses: includeProcesses
   )
   ```
   在 SSH Exec 通道执行 `sh -s`，把 `Data(script.utf8)` 写入通道 stdin（并关闭 stdin EOF 或保持流式执行），即可持续在 stdout 收到结构化采集帧。
   - **自动跨平台分流**：脚本开头通过 `uname -s` 自动识别目标主机是 **Linux**（`/proc` + `/sys/class/drm`）还是 **macOS / Darwin**（`iostat`、`vm_stat`、`sysctl`、`netstat`、`ioreg`、`df`、`ps`、Docker/OrbStack/Podman），全程零 `sudo`、零第三方依赖。
   - **因此 iOS App 无需任何额外代码即可直接监控远程 Mac**：只要目标 Mac 在「系统设置 → 通用 → 共享」里开启「远程登录（SSH）」，像普通 Linux 服务器一样配置 SSH 即可监控其 CPU、负载、内存/Swap、Apple/Intel/AMD GPU、网卡速率、磁盘 I/O 与 APFS 空间、Top 20 进程及容器状态（注：macOS 远程模式仅不含单核分核热力图）。
   - **macOS 本机免 SSH**：在 macOS 端，`LocalMacMonitorSession`（同样位于 `ServerMonitorCore`，`#if os(macOS)`）实现与远程 SSH 会话完全一致的 `SSHMonitoringSession` 协议，业务层一视同仁。
4. **增量分帧（零拷贝字节缓冲）**：
   ```swift
   var accumulator = StreamFrameAccumulator(
       staticBeginMarker: provider.staticBeginMarker,
       staticEndMarker: provider.staticEndMarker,
       frameBeginMarker: provider.frameBeginMarker,
       frameEndMarker: provider.frameEndMarker
   )
   let parser = RemoteMetricsParser() // 亦兼容旧名 LinuxMetricsParser()
   ```
   每收到一段 stdout `Data`：
   ```swift
   for frame in accumulator.append(chunk) {
       switch frame {
       case .staticBlock(let raw):
           let info = try parser.parseStaticHeader(raw, sshTargetHost: config.effectiveSSHTarget)
           continuation.yield(.staticInfo(info))
       case .metricBlock(let raw):
           let parsed = try await parser.parseMetricFrame(
               raw,
               timestamp: Date(),
               latencyMs: measuredRTTMs,
               includeVirtualNetwork: includeVirtualNetwork()
           )
           continuation.yield(.metricFrame(parsed))
       }
   }
   ```
5. **自动重连与断线分类**：
   - 使用 `var backoff = ReconnectBackoff(initialSeconds: 2, maxSeconds: 30)`（2s → 4s → 8s → 16s → 30s 封顶，收到有效帧后调用 `backoff.reset()`）。
   - 断线原因可用 `SSHStderrClassifier.classify(stderr:exitCode:)` 得到统一中文分类（`.fatal(msg)` 停止重连；`.retryable(msg)` 触发倒计时重连并上报 `.reconnecting(attempt:nextRetrySeconds:lastError:)`）。
6. **iOS 前后台切换省电**：
   - App 进后台（`sceneDidEnterBackground`）调用 `store.handleSystemWillSleep()`（自动对所有活跃会话调用 `pause()`）。
   - App 回前台（`sceneWillEnterForeground`）调用 `store.handleSystemDidWake()`（自动 `resume()` 并恢复实时流）。

---

## 4. 核心状态机：`MonitorStore`

`MonitorStore` 标注 `@Observable @MainActor`，是 UI 层唯一需要持有的主 Store。

### 4.1 初始化与启动

```swift
let settings = AppSettings()
let services = MonitorServices(
    configStore: ServerConfigStore(),
    keychainStore: KeychainService(),
    sshConfigImporter: StubSSHConfigImporter(),
    hostKeyVerifier: IOSHostKeyVerifier(),
    sessionFactory: IOSSSHSessionFactory(...),
    launchAtLoginManager: StubLaunchAtLoginManager(),
    managedSSHKeyManager: ManagedSSHKeyService()
)
let store = MonitorStore(services: services, settings: settings)
store.bootstrap(startsHidden: false)
```

> **开发 UI 阶段（无真实服务器）**：传入 `AppSettings(launchArguments: ["App", "--demo"])` 或调用 `store.setDemoMode(true)`，立即获得带实时波动曲线、GPU、Docker 容器、Top 20 进程的演示节点。

### 4.2 核心可观察属性

| 属性 | 类型 | 说明 |
|---|---|---|
| `servers` | `[ServerRuntimeState]` | 所有受监控服务器运行态列表（若开启本机监控，本机位于首位） |
| `remoteServers` | `[ServerRuntimeState]` | 仅远程 SSH 服务器列表 |
| `groupedServers` | `[(group: String, servers: [ServerRuntimeState])]` | 按 `displayGroup` 分组且按 `sortOrder` 排序的远程服务器 |
| `selectedServer` | `ServerRuntimeState?` | 当前选中的服务器 |
| `onlineCount` / `reconnectingCount` / `offlineCount` | `Int` | 全局状态统计 |
| `pendingHostKeyChallenge` | `HostKeyChallenge?` | 待用户确认的未知主机指纹（非 nil 时应弹出确认 Sheet/Alert） |
| `managedSSHKeyInfo` | `ManagedSSHKeyInfo?` | 本机专属 Ed25519 密钥元数据（未生成时为 `nil`） |
| `managedSSHKeyError` | `String?` | 密钥操作错误信息 |
| `lastErrorMessage` | `String?` | 最近一次持久化/全局错误提示 |
| `settings` | `AppSettings` | 用户偏好设置（刷新频率、网速单位、图表时间窗口、虚拟网卡/系统挂载点开关、演示模式等） |

### 4.3 核心操作方法

```swift
// 服务器增删改查与拖拽排序
store.addServer(_ config: ServerConfig, password: String? = nil)
store.updateServer(_ config: ServerConfig, password: String? = nil)
store.deleteServer(id: UUID)
store.reorderServer(draggedID: UUID, toPositionOf targetID: UUID)
store.loadPassword(for serverId: UUID) -> String?

// 连接控制
store.connectServer(id: UUID)
store.disconnectServer(id: UUID)
store.reconnectServer(id: UUID)
store.connectAllEnabled()
store.reconnectAllServers()
store.disconnectAll()
store.terminateAllSessionsImmediately()

// 主机指纹确认
store.approveHostKey(_ challenge: HostKeyChallenge)
store.rejectHostKey(_ challenge: HostKeyChallenge)

// 设置与生命周期
store.setRefreshInterval(_ interval: RefreshInterval)
store.setDemoMode(_ enabled: Bool)
store.handleSystemWillSleep()   // iOS 进后台调用
store.handleSystemDidWake()     // iOS 回前台调用

// 本机专属 Ed25519 SSH 密钥管理
store.refreshManagedSSHKey()
store.ensureManagedSSHKey(comment: String? = nil) -> ManagedSSHKeyInfo?
store.regenerateManagedSSHKey(comment: String? = nil) -> ManagedSSHKeyInfo?
store.deleteManagedSSHKey()
```

### 4.4 在纯 UIKit 中监听 `@Observable`（iOS 26/27 零开销方案）

iOS 26+ UIKit 原生支持 `Observation` 自动追踪！在 `UIViewController` / `UIView` 中有两种推荐方式：
1. **iOS 26/27 原生自动追踪（最推荐）**：在 `UIViewController.updateProperties()` 或 `layoutSubviews()` 中读取 `store.servers` / `runtime.latestSnapshot`，UIKit 会自动建立依赖并在属性变更时精确触发 `setNeedsUpdateProperties()`，无需手动 KVO 或 Notification！
2. **通用 `withObservationTracking` 循环**：在需要细粒度刷新单张 Cell 或单个图表时，使用 `withObservationTracking { ... } onChange: { Task { @MainActor in self?.refresh() } }`，只监听你真正用到的字段（例如某台服务器的 `runtime.lastUpdated`），彻底避免全页重排。

---

## 5. 数据模型速查

### 5.1 `ServerConfig` 与 `SSHAuthMethod`

```swift
public enum SSHAuthMethod: Codable, Hashable, Sendable {
    case sshConfig           // macOS ~/.ssh/config / ssh-agent
    case keyFile(path: String) // 自定义私钥路径/标识
    case password            // 密码（存 Keychain）
    case managedKey          // 本机专属 Ed25519 密钥（推荐 iOS 默认方式）
}
```

关键便捷属性：
- `config.displayGroup`：空分组自动回退 `"默认分组"`
- `config.displayAddress`：`"user@host"` 或 `"user@host:2222"`
- `config.effectiveSSHTarget`：优先 `sshConfigAlias`，否则 `host`
- `config.isLocalHost`：标识内置 macOS 本机项（iOS 无需开启）

### 5.2 `ServerRuntimeState`（单台服务器实时状态）

```swift
@Observable @MainActor
public final class ServerRuntimeState: Identifiable {
    public nonisolated let id: UUID
    public var config: ServerConfig
    public var connectionState: ServerConnectionState
    public var staticInfo: StaticSystemInfo?
    public var latestSnapshot: MetricSnapshot?
    public var history: RingBuffer<TimeSeriesPoint> // 默认 900 点（15 分钟）
    public var lastUpdated: Date?
    public var isVisibleInDetail: Bool
}
```

读取指定时间窗口的历史趋势点（`O(log N)` 二分，零多余拷贝）：
```swift
let points: [TimeSeriesPoint] = runtime.history.suffix(
    for: store.settings.chartTimeRange, // .oneMinute / .fiveMinutes / .fifteenMinutes
    relativeTo: runtime.lastUpdated ?? Date()
)
```

### 5.3 `MetricSnapshot` 全量字段

| 字段 | 类型 | 核心子字段 |
|---|---|---|
| `timestamp` | `Date` | 采样时间 |
| `uptimeSeconds` | `Double` | 运行时长（秒） |
| `latencyMs` | `Double?` | SSH 往返延迟（毫秒） |
| `cpu` | `CpuMetrics` | `totalPercent`, `userPercent`, `systemPercent`, `iowaitPercent`, `idlePercent`, `load1/5/15`, `perCoreUsage: [CoreUsage]` |
| `memory` | `MemoryMetrics` | `totalBytes`, `usedBytes`, `availableBytes`, `cachedBytes`, `buffersBytes`, `usedPercent`, `swapTotalBytes`, `swapUsedBytes`, `hasSwap` |
| `network` | `NetworkMetrics` | `interfaces: [NetworkInterfaceMetrics]`, `vnstat: VnstatSummary?`；聚合方法：`totalRxBytesPerSec(includeVirtual:)`, `totalTxBytesPerSec(includeVirtual:)`, `totalBootRxBytes(...)`, `totalSessionRxBytes(...)` |
| `diskMounts` | `[DiskMountMetrics]` | `device`, `mountPoint`, `filesystem`, `totalBytes`, `usedBytes`, `availableBytes`, `usedPercent`, `isSystemPseudo`；过滤方法：`snapshot.filteredDiskMounts(showAll:)` |
| `diskIO` | `DiskIOMetrics` | `readBytesPerSec`, `writeBytesPerSec` |
| `processSummary` | `ProcessThreadSummary` | `totalProcesses`, `totalThreads`, `runningThreads`, `blockedThreads` |
| `topProcesses` | `[ProcessEntry]` | Top 20：`pid`, `command`, `user`, `threadCount`, `cpuPercent`, `memoryPercent` |
| `containers` | `ContainerSummary` | `runtime` (`.docker`/`.podman`), `availability`, `containers: [ContainerEntry]`, `runningCount`, `stoppedCount`, `abnormalCount`, `totalCount` |
| `gpus` | `GPUSummary` | `devices: [GPUDeviceMetrics]`, `hasGPU`, `maxUtilizationPercent`；单卡含 `name`, `vendor`, `kind` (核显/独显), `utilizationPercent`, `engines: [GPUEngineMetric]`, `memoryUsedBytes`, `memoryTotalBytes`, `memoryIsShared`, `clockMHz`, `powerWatts`, `temperatureCelsius`, `telemetrySource` |

### 5.4 `ServerConnectionState`

```swift
public enum ServerConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case awaitingHostKey(HostKeyChallenge)
    case connected
    case reconnecting(attempt: Int, nextRetrySeconds: Int, lastError: String)
    case failed(String)
}
```
便捷属性：`isConnected`、`isConnectingOrReconnecting`、`statusLabel`（已本土化的简体中文状态文案）、`errorDetail`。

---

## 6. 设备专属 Ed25519 SSH 密钥 API

`ManagedSSHKeyService` 内部使用 `CryptoKit.Curve25519.Signing.PrivateKey`，**不依赖任何外部命令行工具**，在 iPhone 上直接生成标准 OpenSSH Ed25519 密钥对并存入 iOS Keychain：

```swift
let keyService = ManagedSSHKeyService()

// 1. 生成或读取现有本机专属密钥
let info: ManagedSSHKeyInfo = try keyService.ensureKeyExists(comment: "servermonitor@iPhone")

// 2. 给用户展示 & 复制到剪贴板（UIPasteboard.general.string）
let publicKeyLine = info.publicKeyAuthorizedLine  // "ssh-ed25519 AAAA... servermonitor@iPhone"
let fingerprint   = info.fingerprintSHA256        // "SHA256:..."
let oneLineCmd    = info.installCommand           // "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '...' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"

// 3. 供 iOS SSH 库（Citadel / swift-nio-ssh）直接内存认证使用（32 字节原始种子）
if let seed32 = try keyService.loadRawPrivateKeySeed() {
    let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed32)
    // 传给 NIOSSHPrivateKey(ed25519Key: signingKey)
}

// 4. 如需 OpenSSH PEM 文本（-----BEGIN OPENSSH PRIVATE KEY-----）
let pem: String? = try keyService.loadOpenSSHPrivateKeyPEM()
```

---

## 7. 高性能格式化器：`MetricFormatters`

所有格式化函数均为纯 Swift 栈上 ASCII 缓冲实现，**零 `NSString` 桥接、零 `NumberFormatter`/`Locale` 分配**，适合 120Hz 滚动列表和每秒实时刷新：

```swift
formatBytes(UInt64(1_073_741_824))                       // "1.00 GB"
formatSpeed(12_500_000, unit: .bytesPerSec)              // "11.9 MB/s"
formatSpeed(12_500_000, unit: .bitsPerSec)               // "100 Mbps"
formatPercent(34.56)                                     // "34.6%"
MetricFormatters.formatPercent(180, clampTo100: true)    // "100.0%"
formatUptime(90060)                                      // "1 天 1 小时 1 分"
MetricFormatters.formatLatency(8.4)                      // "8.4 ms"
MetricFormatters.formatCount(1842)                       // "1,842"
MetricFormatters.formatLoadAverage(0.42, 0.38, 0.31)     // "0.42 / 0.38 / 0.31"
```

---

## 8. 新开 Session 构建 iOS（纯 UIKit）App 推荐蓝图

新开 session 时，只需把以下要求连同本包路径 `/Users/rick/project/ServerMonitorCore` 交给新 session 即可直接开工：

1. **项目位置与依赖**：
   - 新建独立目录（例如 `/Users/rick/project/ServerMonitoriOS`），使用 XcodeGen `project.yml`（Deployment Target `iOS 27.0` 或最新 SDK，真机 `iPhone 18 Pro Max`）。
   - SPM 依赖 2 个包：
     - 本地包 `path: ../ServerMonitorCore`
     - `https://github.com/orlandos-nl/Citadel`（基于苹果官方 `swift-nio-ssh`，原生支持 `Curve25519.Signing.PrivateKey` 与密码认证）。
2. **纯 UIKit 120Hz 高性能架构建议**：
   - **页面结构**：`UITabBarController`（Tab 1: 服务器概览 `UICollectionView` Compositional Layout + DiffableDataSource；Tab 2: SSH 密钥与设置 `UITableView(.insetGrouped)`）+ Push 进入服务器详情页（分段模块卡片 + 高性能 `UIView` / `CAShapeLayer` 折线图，零 `SwiftUI` 桥接开销）。
   - **关键性能守则**：
     - 列表 Cell 复用时仅做增量文本/进度条更新（避免 `reloadData()` 重建 Cell）。
     - 折线图用 `CAShapeLayer` + `CAGradientLayer` 或 `UIGraphicsImageRenderer` 绘制，采样点控制在 64~96 点以内。
     - 后台自动 `handleSystemWillSleep()` 断流省电，前台 `handleSystemDidWake()` 秒级恢复。
3. **本机调试与真机性能验证**：
   - 已配对真机：`Ricks-18`（iPhone 18 Pro Max），Team ID `8ZJBHVV6S7`，支持 `xcodebuild` + `xcrun devicectl` 部署及 `xcrun xctrace record --template 'Animation Hitches'` / `'Time Profiler'` / `'Allocations'` 真机 120Hz 性能实测。
