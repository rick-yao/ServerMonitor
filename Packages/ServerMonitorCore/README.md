# ServerMonitorCore

跨平台纯 Swift 6 无 UI 监控内核包（支持 **macOS 15+** 与 **iOS 18+ / iOS 27**），为 macOS 客户端与 iOS（UIKit）客户端提供完全一致的监控数据模型、远端 **Linux + macOS (Darwin)** 双平台 SSH 采集脚本、指标解析器、macOS 本机免 SSH 采集会话、时间序列环形缓存、设备专属 Ed25519 SSH 密钥管理与核心状态机。

- **零 UI 框架依赖**：不依赖 `AppKit`、`UIKit` 或 `SwiftUI`，仅使用苹果原生 `Foundation`、`Observation`、`CryptoKit`、`Security`、`Darwin`。
- **Swift 6 严格并发安全**：所有模型、解析器、协议和事件流均满足 `Sendable` / Actor 隔离。
- **开箱即用**：内置 `PreviewFixtures` 与全套 `Stub*` 测试替身，前端 UI 开发阶段无需真实 SSH 服务器即可直接驱动实时动态数据。

---

## 📦 模块结构

```text
Sources/ServerMonitorCore/
├── Models/
│   ├── ServerConfig.swift          # 服务器配置与认证方式（含 .managedKey / 本机标识）
│   ├── ServerMetrics.swift         # 全套监控快照模型（CPU/内存/网络/磁盘/进程/容器/GPU）
│   ├── RingBuffer.swift            # 固定容量 O(1) 环形时间序列缓存（支持 O(log N) 窗口二分）
│   ├── Formatters.swift            # 零 NSString 桥接的高性能字节/网速/百分比/运行时长格式化器
│   ├── AppSettings.swift           # 持久化偏好设置（UserDefaults）
│   ├── AppVersion.swift            # 版本号读取辅助
│   ├── MonitorProtocols.swift      # 全部解耦协议与 MonitorServices 依赖注入容器
│   └── PreviewFixtures.swift       # 确定性演示/预览数据生成器
├── Collector/
│   ├── RemoteCollectorScript.swift # 无代理 POSIX sh 远端采集脚本（零 sudo、自动识别 Linux 与 macOS/Darwin）
│   └── MetricsParser.swift         # 有状态跨平台指标解析 Actor（LinuxMetricsParser / RemoteMetricsParser：Linux + macOS 远程监控、Intel/AMD/NVIDIA/Apple GPU、Docker/Podman）
├── Local/
│   └── LocalMacMonitorSession.swift # macOS 本机免 SSH 监控会话（#if os(macOS)，实现同一 SSHMonitoringSession 协议）
├── SSH/
│   ├── StreamTransportCore.swift   # 流式分帧器 StreamFrameAccumulator、指数退避与断线分类器
│   ├── ManagedSSHKeyService.swift  # 纯 CryptoKit Ed25519 密钥生成 + OpenSSH 编解码 + 一键部署命令
│   ├── KeychainService.swift       # 密码安全存储（iOS 走原生 Keychain，macOS 走 AES-GCM 安全区）
│   └── AppEncryptedVault.swift     # AES-256-GCM 本地加密安全区（0700/0600）
└── Store/
    ├── MonitorStore.swift          # @Observable @MainActor 核心业务状态机
    ├── ServerConfigStore.swift     # servers.json 原子持久化
    └── DualProcessIPC.swift        # 进程间快照传输模型（macOS 附带 DistributedNotificationCenter 封装）
```

---

## 🔗 如何在其他项目（如 iOS UIKit App）中引用

### 本地路径引用（开发期推荐）

在 `Package.swift` 中：
```swift
dependencies: [
    .package(path: "../ServerMonitorCore")
]
```

或在 XcodeGen `project.yml` 中：
```yaml
packages:
  ServerMonitorCore:
    path: ../ServerMonitorCore
```

然后在 Target 依赖中添加 `ServerMonitorCore`，代码里直接 `import ServerMonitorCore` 即可。

---

## 🧪 运行独立单元测试

```bash
swift test
```

校验 iOS 真机 SDK 编译：
```bash
xcodebuild -scheme ServerMonitorCore -destination 'generic/platform=iOS' build
```

---

## 📖 详细文档

完整 API 说明、协议契约、数据流管线以及 **iOS（纯 UIKit + Citadel / swift-nio-ssh）接入指南** 请直接阅读：

👉 **[API.md](API.md)**

---

## 📄 License

[MIT License](LICENSE)
