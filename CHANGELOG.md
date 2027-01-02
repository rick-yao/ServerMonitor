# 更新日志 (Changelog)

## v1.6.2 (2027-01-02)

### macOS
- **统一高通透液态玻璃分段切换器**：新增 `LiquidGlassSegmentedControl` 组件（磨砂胶囊轨道 + `Glass.clear.interactive()` 高通透光学玻璃滑块与平滑切换动效），统一替换主机详情页趋势窗口、全部概览顶部筛选、容器页状态筛选以及主机详情容器模块中的原生灰底分段控件。
- **修复菜单液态玻璃胶囊与端口绑定折行**：将「全部主机」、实时日志 `Tail` 与「演示模式」菜单的 `.liquidGlassCapsule` 移至 `.menuStyle(.borderlessButton)` 外层，避免 AppKit 剥离玻璃材质；容器详情页「端口绑定」由固定列宽网格改为流式单行布局（`MetadataFlowLayout`），彻底消除端口映射提前折断成两行的问题。

---

## v1.6.1 (2027-01-02)

### 核心引擎（macOS & iOS 共用）
- **彻底修复远端静默容器残留 `docker/podman logs --follow` 进程问题**：`ContainerCommandBuilder.makeLogsCommand` 改用直接 `sh -c '...'` 执行并内置基于 `fd 3` 与 POSIX shell 内建命令 `IFS= read -r _ <&3`（零额外子进程）的 `stdin EOF` 守护；无论容器是否持续产生新日志输出、正常关闭日志页或网络突然断开，远端均会在数百毫秒内自动发送 `SIGTERM`/`SIGKILL` 终止 `logs --follow` 子进程，彻底消除 `PPID=1` 孤儿进程残留。

### macOS
- **OpenSSH 日志流通道优雅关停**：`SSHStreamSession.streamContainerLogs` 改为直接执行远端守护命令并保持 `stdin` 管道打开，关闭流时主动发送换行符与 EOF 触发远端守护即时回收，随后再兜底终止本地 `ssh` 子进程。

### iOS
- **NIOSSH 子通道 `stdin` 保活与即时回收**：`NIOSSHExecChannelHandler` 新增 `directCommandKeepStdinOpen` 模式，`NIOSSHMonitoringSession.streamContainerLogs` 关闭时先向远端发送换行符与 `SSH_MSG_CHANNEL_EOF`（`.output` 半关闭），触发远端立即清理 `logs --follow` 后再关闭子通道。

---

## v1.6 (2027-01-02)

### 核心引擎（macOS & iOS 共用）
- **新增容器管理与实时日志内核**：新增 `ContainerControlModels`、`ContainerLogEngine` 与容器生命周期控制协议，支持 Docker / Podman 容器按需完整 `inspect` 详情查询、快捷启停与重启（`start` / `stop` / `restart`）及 `logs --follow` 实时日志流；引入 2,000 行 O(1) 环形缓冲区、60ms 批量合批与背压控制、ANSI 转义序列清洗、轻量流式关键词过滤与精准容器状态增量更新（`latestContainers` / `containersRevision`）。
- **多路复用零握手通道与本机直连**：macOS 远程会话基于 OpenSSH `ControlMaster` 复用主连接（避免反复 SSH 握手），iOS 基于 `NIOSSH` 复用同条 TCP 连接并发开启子 `.session` 通道，本机 Mac 支持直连本地 Docker / Podman 子进程并确保取消即自动终止远端与本地进程。
- **采集与主线程合批优化**：`LocalMacMonitorSession` 对高开销 `CacheDelete` APFS 磁盘挂载扫描实施 60 秒节流；`MonitorStore` 实现多主机快照 80ms 节流合批与双进程菜单栏 IPC 后台精简编码，并支持无重连的窗口失焦/遮挡采集降频。

### macOS
- **新增顶级「容器」导航与原生液态玻璃界面**：在左侧边栏顶部与「全部概览」并列新增「容器」入口，支持按主机分组、主机/状态筛选、实时搜索与卡片快捷操作（停止/重启二次确认）；详情页支持「详细信息」与「实时日志」双面板按需切换，工具栏、分段切换器与筛选胶囊全面采用原生 macOS Liquid Glass 材质。
- **高性能虚拟化日志与极致低占用**：实时日志采用 `NSTableView` 原生虚拟化列表；详情页与日志流严格按可见状态启停，隐藏即断开连接不渲染；配合概览卡片墙单遍布局与失焦降频优化，5 台在线主机常驻主界面 CPU 占用降至约 `1.0%`（峰值内存约 `62 MB`）。

### iOS
- **新增顶级「容器」Tab（纯 UIKit）**：底部导航升级为 `服务器 | 容器 | SSH 密钥 | 设置` 四栏，支持全主机容器汇总、状态与主机筛选、搜索、左滑/菜单快捷控制（停止/重启确认），以及容器详情页（默认折叠环境变量按需展开）与实时日志页。
- **120Hz 零掉帧实时日志**：`ContainerLogViewController` 采用零 Auto Layout 手动布局单元格、等宽字体 O(1) 行高缓存与增量 `insertRows` 更新，并在应用退至后台时自动暂停/恢复流式拉取；真机实测全部性能场景均达 `0.000 ms/s` 卡顿（物理内存约 `37–46 MB`）。

---

## v1.5.3 (2027-01-01)

### 核心采集引擎（macOS & iOS 共用）
- **新增系统温度采集与智能解析**：新增 `ThermalMetrics` / `ThermalSensorReading` 模型与 `formatTemperature` 格式化工具；远程 Linux 免 `sudo` 采集 `/sys/class/hwmon` 与 `/sys/class/thermal/thermal_zone*` 并自动过滤无效读数、去重多核与合并 GPU 温度，无传感器的云服务器自动跳过零开销；远程 macOS 支持 `smctemp` / `osx-cpu-temp` 及电池温度；本机 Mac 通过 Apple Silicon `IOHIDEventSystemClient`（Intel Mac 自动回退 `AppleSMC`）原生直采 CPU / GPU / SoC / SSD 闪存 / 电池温度。

### macOS
- **多视图接入系统温度展示**：详情页新增等高网格布局的「系统温度」传感器模块，同时在详情页顶部信息条、CPU 模块（含趋势图悬停卡片）、磁盘模块（硬盘温度）、GPU 模块（含本机 Apple Silicon GPU 温度）、概览卡片墙与菜单栏弹出框中融入对应温度信息。

### iOS
- **列表与详情页温度展示**：服务器列表行新增着色温度显示；详情页在「系统信息」「CPU」「磁盘与 I/O」卡片中展示对应温度，并新增零视图抖动的「温度传感器」卡片（无传感器主机自动隐藏）。

---

## v1.5.2 (2026-12-31)

### 核心采集引擎（macOS & iOS 共用）
- **Linux 远程进程采集零 `ps` 重构**：移除每轮调用 `ps -eo ... --sort=-pcpu` 的实现，改为单次 `awk` 直接读取 `/proc/[0-9]*/stat` 并基于区间增量计算真实实时 CPU 占用率，彻底消除 `ps` 进程偶发虚报 100% CPU 占用与短命进程尖峰，同时大幅降低 `/proc` 与用户名解析开销并兼容 Alpine/BusyBox。
- **远程 macOS 采集自身过滤与节流**：在远程 macOS 进程采集中引入 `ppid` 祖先链过滤，自动排除采集脚本及 `ps`/`awk` 自身，并增加 3 秒缓存节流降低高频轮询开销。

### macOS
- **优化本机进程采集**：`LocalMacMonitorSession` 排除 `ps` 子进程自身 PID、增加 3 秒节流缓存，并修复大进程表场景下读取 stdout 管道可能阻塞的隐患。

---

## v1.5.1 (2026-12-27)

### macOS
- **菜单栏弹出框显示容器健康状态**：在顶部菜单栏弹出框的容器列表中，为带健康检查的容器新增状态胶囊徽章（**健康** / **异常** / **启动中**），同时保持右侧 CPU 与内存列固定对齐不抖动。

### iOS
- **自动信任新主机并直连**：首次添加并连接新服务器时，自动将主机指纹写入 `known_hosts.json` 并直接完成 SSH 握手连接，不再弹出「信任并连接」确认框。
- 补充 `IOSHostKeyVerifier` 自动信任首连主机单元测试。

---

## v1.5 (2026-12-26)
- 双端版本号统一对齐至 `v1.5 (Build 13)`。
- 新增 iOS 版纯 UIKit 客户端并整合至统一仓库；核心无 UI 内核（`Packages/ServerMonitorCore`）支持 Linux 与 macOS 远程 SSH 监控及 macOS 本机免 SSH 监控。
