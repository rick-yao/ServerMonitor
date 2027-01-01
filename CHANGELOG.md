# 更新日志 (Changelog)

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
