import Foundation

/// Rich deterministic fixtures for SwiftUI previews, UI development, tests, and `--demo` mode.
public enum PreviewFixtures {
    // Stable UUIDs so previews, tests, and menu bar pinning stay deterministic.
    public static let debianServerID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    public static let ubuntuServerID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    public static let backupServerID = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!

    // MARK: - Server Configs

    public static let debianVPSConfig = ServerConfig(
        id: debianServerID,
        name: "生产 Web 节点 · Tokyo",
        group: "生产环境",
        host: "203.0.113.42",
        port: 22,
        username: "deploy",
        authMethod: .sshConfig,
        proxyJump: nil,
        sshConfigAlias: "prod-tokyo-web",
        notes: "Debian 12 核心业务网关与 PostgreSQL 主库",
        isEnabled: true,
        sortOrder: 0
    )

    public static let ubuntuComputeConfig = ServerConfig(
        id: ubuntuServerID,
        name: "计算集群节点 · Frankfurt",
        group: "计算集群",
        host: "198.51.100.88",
        port: 2222,
        username: "ops",
        authMethod: .keyFile(path: "~/.ssh/id_ed25519_compute"),
        proxyJump: "bastion.internal",
        sshConfigAlias: nil,
        notes: "Ubuntu 24.04 LTS 32核数据处理节点",
        isEnabled: true,
        sortOrder: 1
    )

    public static let offlineBackupConfig = ServerConfig(
        id: backupServerID,
        name: "异地备份节点 · Singapore",
        group: "备份与归档",
        host: "192.0.2.19",
        port: 22,
        username: "backup",
        authMethod: .password,
        proxyJump: nil,
        sshConfigAlias: nil,
        notes: "每日增量同步节点（模拟弱网重连状态）",
        isEnabled: true,
        sortOrder: 2
    )

    public static let sampleConfigs: [ServerConfig] = [
        debianVPSConfig,
        ubuntuComputeConfig,
        offlineBackupConfig
    ]

    // MARK: - Static System Info

    public static let debianStaticInfo = StaticSystemInfo(
        hostname: "prod-tokyo-web-01",
        osName: "Debian GNU/Linux",
        osVersion: "12 (bookworm)",
        kernelVersion: "6.1.0-28-amd64",
        architecture: "x86_64",
        cpuModel: "AMD EPYC 7763 64-Core Processor",
        physicalCores: 4,
        logicalCores: 8,
        sshTargetHost: "203.0.113.42",
        interfaceIPs: ["203.0.113.42", "10.24.0.12", "172.17.0.1"],
        hasVnstat: true
    )

    public static let ubuntuStaticInfo = StaticSystemInfo(
        hostname: "eu-compute-04",
        osName: "Ubuntu",
        osVersion: "24.04.1 LTS",
        kernelVersion: "6.8.0-51-generic",
        architecture: "x86_64",
        cpuModel: "AMD EPYC 9354 32-Core Processor",
        physicalCores: 16,
        logicalCores: 32,
        sshTargetHost: "198.51.100.88",
        interfaceIPs: ["198.51.100.88", "10.88.1.40"],
        hasVnstat: false
    )

    public static let backupStaticInfo = StaticSystemInfo(
        hostname: "sg-backup-02",
        osName: "Debian GNU/Linux",
        osVersion: "12 (bookworm)",
        kernelVersion: "6.1.0-26-cloud-amd64",
        architecture: "aarch64",
        cpuModel: "ARM Neoverse-N1",
        physicalCores: 4,
        logicalCores: 4,
        sshTargetHost: "192.0.2.19",
        interfaceIPs: ["192.0.2.19"],
        hasVnstat: true
    )

    // MARK: - Metric Snapshots

    public static func makeDebianSnapshot(at timestamp: Date = Date(), tick: Int = 0) -> MetricSnapshot {
        let wave = sin(Double(tick) * 0.25)
        let ripple = cos(Double(tick) * 0.6)
        let userPct = clamp(24.5 + wave * 6.2 + ripple * 2.1, min: 4, max: 75)
        let sysPct = clamp(6.8 + ripple * 1.9, min: 1.5, max: 20)
        let iowaitPct = clamp(2.1 + max(0, wave) * 2.4, min: 0.2, max: 12)
        let totalPct = clamp(userPct + sysPct + iowaitPct, min: 5, max: 98)
        let idlePct = max(0, 100 - totalPct)

        let perCore = (0..<8).map { core in
            let phase = sin(Double(tick) * 0.35 + Double(core) * 0.85)
            let pct = clamp(totalPct + phase * 14.0, min: 3, max: 99)
            return CoreUsage(id: core, usagePercent: pct)
        }

        let totalMem: UInt64 = 16 * 1024 * 1024 * 1024
        let usedMem: UInt64 = UInt64(Double(totalMem) * clamp(0.56 + wave * 0.03, min: 0.35, max: 0.88))
        let cachedMem: UInt64 = UInt64(Double(totalMem) * 0.23)
        let buffersMem: UInt64 = UInt64(Double(totalMem) * 0.04)
        let availMem: UInt64 = totalMem &- usedMem

        let eth0Rx = max(120_000, 3_850_000 + wave * 1_450_000 + ripple * 420_000)
        let eth0Tx = max(200_000, 7_420_000 + ripple * 2_200_000 + wave * 900_000)
        let sessionOffset = UInt64(max(0, tick)) * 4_200_000

        let interfaces: [NetworkInterfaceMetrics] = [
            NetworkInterfaceMetrics(
                name: "eth0",
                isVirtual: false,
                rxBytesPerSec: eth0Rx,
                txBytesPerSec: eth0Tx,
                bootRxBytes: 482_910_234_624 &+ sessionOffset,
                bootTxBytes: 1_268_441_902_080 &+ (sessionOffset &* 2),
                sessionRxBytes: 184_500_000 &+ sessionOffset,
                sessionTxBytes: 392_100_000 &+ (sessionOffset &* 2)
            ),
            NetworkInterfaceMetrics(
                name: "docker0",
                isVirtual: true,
                rxBytesPerSec: 420_000 + max(0, wave) * 180_000,
                txBytesPerSec: 610_000 + max(0, ripple) * 210_000,
                bootRxBytes: 64_120_000_000,
                bootTxBytes: 71_880_000_000,
                sessionRxBytes: 28_400_000,
                sessionTxBytes: 34_900_000
            ),
            NetworkInterfaceMetrics(
                name: "veth3a91c0",
                isVirtual: true,
                rxBytesPerSec: 185_000,
                txBytesPerSec: 215_000,
                bootRxBytes: 19_400_000_000,
                bootTxBytes: 21_100_000_000,
                sessionRxBytes: 9_100_000,
                sessionTxBytes: 10_400_000
            ),
            NetworkInterfaceMetrics(
                name: "lo",
                isVirtual: true,
                rxBytesPerSec: 96_000,
                txBytesPerSec: 96_000,
                bootRxBytes: 8_420_000_000,
                bootTxBytes: 8_420_000_000,
                sessionRxBytes: 4_200_000,
                sessionTxBytes: 4_200_000
            )
        ]

        let vnstat = VnstatSummary(
            todayRxBytes: 19_756_849_561 &+ sessionOffset,
            todayTxBytes: 45_848_777_523 &+ (sessionOffset &* 2),
            monthRxBytes: 442_381_631_488 &+ sessionOffset,
            monthTxBytes: 1_267_015_368_704 &+ (sessionOffset &* 2),
            interfaceName: "eth0"
        )

        let mounts: [DiskMountMetrics] = [
            DiskMountMetrics(
                device: "/dev/vda2",
                mountPoint: "/",
                filesystem: "ext4",
                totalBytes: 100 * 1024 * 1024 * 1024,
                usedBytes: 58 * 1024 * 1024 * 1024,
                availableBytes: 38 * 1024 * 1024 * 1024,
                isSystemPseudo: false
            ),
            DiskMountMetrics(
                device: "/dev/vdb1",
                mountPoint: "/data",
                filesystem: "xfs",
                totalBytes: 500 * 1024 * 1024 * 1024,
                usedBytes: 342 * 1024 * 1024 * 1024,
                availableBytes: 158 * 1024 * 1024 * 1024,
                isSystemPseudo: false
            ),
            DiskMountMetrics(
                device: "/dev/vda1",
                mountPoint: "/boot/efi",
                filesystem: "vfat",
                totalBytes: 512 * 1024 * 1024,
                usedBytes: 64 * 1024 * 1024,
                availableBytes: 448 * 1024 * 1024,
                isSystemPseudo: false
            ),
            DiskMountMetrics(
                device: "tmpfs",
                mountPoint: "/run",
                filesystem: "tmpfs",
                totalBytes: 1_600 * 1024 * 1024,
                usedBytes: 42 * 1024 * 1024,
                availableBytes: 1_558 * 1024 * 1024,
                isSystemPseudo: true
            ),
            DiskMountMetrics(
                device: "udev",
                mountPoint: "/dev",
                filesystem: "devtmpfs",
                totalBytes: 8 * 1024 * 1024 * 1024,
                usedBytes: 0,
                availableBytes: 8 * 1024 * 1024 * 1024,
                isSystemPseudo: true
            )
        ]

        let diskIO = DiskIOMetrics(
            readBytesPerSec: max(120_000, 14_200_000 + wave * 6_400_000),
            writeBytesPerSec: max(250_000, 26_800_000 + ripple * 9_100_000)
        )

        let processes: [ProcessEntry] = [
            ProcessEntry(pid: 1421, command: "postgres: writer process", user: "postgres", threadCount: 18, cpuPercent: clamp(14.2 + wave * 3.1, min: 2, max: 45), memoryPercent: 18.4),
            ProcessEntry(pid: 2048, command: "node /srv/api/server.mjs", user: "deploy", threadCount: 11, cpuPercent: clamp(9.6 + ripple * 2.4, min: 1, max: 35), memoryPercent: 12.1),
            ProcessEntry(pid: 984, command: "nginx: worker process", user: "www-data", threadCount: 4, cpuPercent: clamp(4.8 + wave * 1.3, min: 0.5, max: 20), memoryPercent: 3.4),
            ProcessEntry(pid: 1102, command: "dockerd -H fd://", user: "root", threadCount: 24, cpuPercent: 3.2, memoryPercent: 4.9),
            ProcessEntry(pid: 1630, command: "redis-server 127.0.0.1:6379", user: "redis", threadCount: 5, cpuPercent: 2.7, memoryPercent: 6.8),
            ProcessEntry(pid: 1894, command: "prometheus --config.file=/etc/prometheus.yml", user: "prometheus", threadCount: 14, cpuPercent: 2.1, memoryPercent: 4.1),
            ProcessEntry(pid: 1022, command: "containerd", user: "root", threadCount: 19, cpuPercent: 1.5, memoryPercent: 2.6),
            ProcessEntry(pid: 2411, command: "caddy run --config /etc/caddy/Caddyfile", user: "caddy", threadCount: 9, cpuPercent: 1.4, memoryPercent: 1.8),
            ProcessEntry(pid: 2510, command: "node_exporter", user: "prometheus", threadCount: 7, cpuPercent: 0.8, memoryPercent: 0.4),
            ProcessEntry(pid: 2890, command: "grafana-server", user: "grafana", threadCount: 16, cpuPercent: 0.7, memoryPercent: 2.3),
            ProcessEntry(pid: 612, command: "systemd-journald", user: "root", threadCount: 1, cpuPercent: 0.4, memoryPercent: 0.9),
            ProcessEntry(pid: 744, command: "sshd: deploy@pts/0", user: "deploy", threadCount: 1, cpuPercent: 0.3, memoryPercent: 0.2),
            ProcessEntry(pid: 1425, command: "postgres: walreceiver", user: "postgres", threadCount: 1, cpuPercent: 0.3, memoryPercent: 1.4),
            ProcessEntry(pid: 1428, command: "postgres: autovacuum launcher", user: "postgres", threadCount: 1, cpuPercent: 0.2, memoryPercent: 0.7),
            ProcessEntry(pid: 3012, command: "fail2ban-server", user: "root", threadCount: 4, cpuPercent: 0.2, memoryPercent: 0.5),
            ProcessEntry(pid: 412, command: "vnstatd -n", user: "vnstat", threadCount: 1, cpuPercent: 0.1, memoryPercent: 0.1),
            ProcessEntry(pid: 1, command: "/sbin/init", user: "root", threadCount: 1, cpuPercent: 0.1, memoryPercent: 0.1),
            ProcessEntry(pid: 518, command: "systemd-udevd", user: "root", threadCount: 1, cpuPercent: 0.0, memoryPercent: 0.1),
            ProcessEntry(pid: 701, command: "chronyd", user: "_chrony", threadCount: 1, cpuPercent: 0.0, memoryPercent: 0.1),
            ProcessEntry(pid: 811, command: "cron -f", user: "root", threadCount: 1, cpuPercent: 0.0, memoryPercent: 0.1)
        ]

        let containers = ContainerSummary(
            runtime: .docker,
            availability: .ok,
            containers: [
                ContainerEntry(
                    id: "a8f12c9d0e11",
                    name: "postgres-primary",
                    image: "postgres:16-alpine",
                    state: .running,
                    statusText: "Up 14 days (healthy)",
                    ports: "127.0.0.1:5432->5432/tcp",
                    cpuPercent: clamp(6.8 + wave * 2.1, min: 0.8, max: 24),
                    memoryUsedBytes: 1_920 * 1024 * 1024,
                    memoryLimitBytes: 16 * 1024 * 1024 * 1024,
                    memoryPercent: 11.7
                ),
                ContainerEntry(
                    id: "b4c9031f2a77",
                    name: "api-gateway",
                    image: "ghcr.io/acme/api-gateway:2.14.0",
                    state: .running,
                    statusText: "Up 6 days (healthy)",
                    ports: "0.0.0.0:8080->8080/tcp, [::]:8080->8080/tcp",
                    cpuPercent: clamp(4.2 + ripple * 1.4, min: 0.4, max: 18),
                    memoryUsedBytes: 642 * 1024 * 1024,
                    memoryLimitBytes: 16 * 1024 * 1024 * 1024,
                    memoryPercent: 3.9
                ),
                ContainerEntry(
                    id: "c19d771e5b02",
                    name: "redis-cache",
                    image: "redis:7.2-alpine",
                    state: .running,
                    statusText: "Up 14 days (healthy)",
                    ports: "127.0.0.1:6379->6379/tcp",
                    cpuPercent: clamp(1.9 + wave * 0.5, min: 0.2, max: 8),
                    memoryUsedBytes: 418 * 1024 * 1024,
                    memoryLimitBytes: 16 * 1024 * 1024 * 1024,
                    memoryPercent: 2.5
                ),
                ContainerEntry(
                    id: "d8024a10f9c3",
                    name: "nginx-edge",
                    image: "nginx:1.27-alpine",
                    state: .running,
                    statusText: "Up 14 days",
                    ports: "0.0.0.0:80->80/tcp, [::]:80->80/tcp, 0.0.0.0:443->443/tcp, [::]:443->443/tcp",
                    cpuPercent: clamp(1.1 + ripple * 0.4, min: 0.1, max: 6),
                    memoryUsedBytes: 94 * 1024 * 1024,
                    memoryLimitBytes: 16 * 1024 * 1024 * 1024,
                    memoryPercent: 0.6
                ),
                ContainerEntry(
                    id: "e5120b7c4d90",
                    name: "nightly-backup",
                    image: "offen/docker-volume-backup:v2",
                    state: .exited,
                    statusText: "Exited (0) 5 hours ago",
                    ports: ""
                )
            ]
        )

        return MetricSnapshot(
            timestamp: timestamp,
            uptimeSeconds: 1_232_580 + Double(tick * 2), // ~14 days 6 hours
            latencyMs: max(12.0, 28.4 + ripple * 4.5),
            cpu: CpuMetrics(
                totalPercent: totalPct,
                userPercent: userPct,
                systemPercent: sysPct,
                iowaitPercent: iowaitPct,
                idlePercent: idlePct,
                load1: max(0.1, 1.84 + wave * 0.42),
                load5: 1.62,
                load15: 1.48,
                perCoreUsage: perCore
            ),
            memory: MemoryMetrics(
                totalBytes: totalMem,
                usedBytes: usedMem,
                availableBytes: availMem,
                cachedBytes: cachedMem,
                buffersBytes: buffersMem,
                swapTotalBytes: 4 * 1024 * 1024 * 1024,
                swapUsedBytes: 380 * 1024 * 1024
            ),
            network: NetworkMetrics(interfaces: interfaces, vnstat: vnstat),
            diskMounts: mounts,
            diskIO: diskIO,
            processSummary: ProcessThreadSummary(
                totalProcesses: 164,
                totalThreads: 492,
                runningThreads: 3 + (tick % 3),
                blockedThreads: tick % 4 == 0 ? 1 : 0
            ),
            topProcesses: processes,
            containers: containers,
            thermal: ThermalMetrics(
                cpuCelsius: clamp(47.2 + wave * 3.5, min: 35, max: 72),
                gpuCelsius: nil,
                systemCelsius: clamp(36.5 + ripple * 1.4, min: 28, max: 52),
                sensors: [
                    ThermalSensorReading(id: "cpu-pkg", name: "CPU 封装", category: .cpu, celsius: clamp(47.2 + wave * 3.5, min: 35, max: 72), criticalCelsius: 95),
                    ThermalSensorReading(id: "sys-board", name: "主板系统", category: .motherboard, celsius: clamp(36.5 + ripple * 1.4, min: 28, max: 52), criticalCelsius: 80),
                    ThermalSensorReading(id: "nvme0", name: "NVMe SSD", category: .disk, celsius: clamp(39.0 + wave * 1.8, min: 30, max: 65), criticalCelsius: 80)
                ]
            )
        )
    }

    public static func makeUbuntuSnapshot(at timestamp: Date = Date(), tick: Int = 0) -> MetricSnapshot {
        let wave = sin(Double(tick) * 0.18 + 1.1)
        let ripple = cos(Double(tick) * 0.45 + 0.5)
        let userPct = clamp(58.4 + wave * 11.5 + ripple * 3.8, min: 15, max: 88)
        let sysPct = clamp(11.2 + ripple * 2.5, min: 2, max: 22)
        let iowaitPct = clamp(3.6 + max(0, wave) * 2.1, min: 0.4, max: 14)
        let totalPct = clamp(userPct + sysPct + iowaitPct, min: 18, max: 99)
        let idlePct = max(0, 100 - totalPct)

        let perCore = (0..<32).map { core in
            let phase = sin(Double(tick) * 0.28 + Double(core) * 0.41)
            let pct = clamp(totalPct + phase * 18.0, min: 8, max: 100)
            return CoreUsage(id: core, usagePercent: pct)
        }

        let totalMem: UInt64 = 128 * 1024 * 1024 * 1024
        let usedMem: UInt64 = UInt64(Double(totalMem) * clamp(0.74 + wave * 0.04, min: 0.50, max: 0.94))
        let cachedMem: UInt64 = UInt64(Double(totalMem) * 0.16)
        let buffersMem: UInt64 = UInt64(Double(totalMem) * 0.02)
        let availMem: UInt64 = totalMem &- usedMem

        let sessionOffset = UInt64(max(0, tick)) * 18_000_000
        let interfaces: [NetworkInterfaceMetrics] = [
            NetworkInterfaceMetrics(
                name: "ens3f0",
                isVirtual: false,
                rxBytesPerSec: max(2_000_000, 46_500_000 + wave * 15_000_000),
                txBytesPerSec: max(1_500_000, 31_200_000 + ripple * 11_000_000),
                bootRxBytes: 6_812_400_000_000 &+ sessionOffset,
                bootTxBytes: 4_190_800_000_000 &+ sessionOffset,
                sessionRxBytes: 2_450_000_000 &+ sessionOffset,
                sessionTxBytes: 1_820_000_000 &+ sessionOffset
            ),
            NetworkInterfaceMetrics(
                name: "ens3f1",
                isVirtual: false,
                rxBytesPerSec: max(400_000, 8_200_000 + ripple * 3_100_000),
                txBytesPerSec: max(300_000, 5_600_000 + wave * 2_400_000),
                bootRxBytes: 1_920_000_000_000,
                bootTxBytes: 1_110_000_000_000,
                sessionRxBytes: 412_000_000,
                sessionTxBytes: 290_000_000
            ),
            NetworkInterfaceMetrics(
                name: "docker0",
                isVirtual: true,
                rxBytesPerSec: 1_950_000,
                txBytesPerSec: 2_300_000,
                bootRxBytes: 310_000_000_000,
                bootTxBytes: 348_000_000_000,
                sessionRxBytes: 118_000_000,
                sessionTxBytes: 132_000_000
            )
        ]

        let mounts: [DiskMountMetrics] = [
            DiskMountMetrics(
                device: "/dev/nvme0n1p2",
                mountPoint: "/",
                filesystem: "ext4",
                totalBytes: 256 * 1024 * 1024 * 1024,
                usedBytes: 112 * 1024 * 1024 * 1024,
                availableBytes: 136 * 1024 * 1024 * 1024,
                isSystemPseudo: false
            ),
            DiskMountMetrics(
                device: "/dev/nvme1n1",
                mountPoint: "/mnt/datasets",
                filesystem: "xfs",
                totalBytes: 4 * 1024 * 1024 * 1024 * 1024,
                usedBytes: 3_460 * 1024 * 1024 * 1024,
                availableBytes: 636 * 1024 * 1024 * 1024,
                isSystemPseudo: false
            ),
            DiskMountMetrics(
                device: "/dev/nvme2n1",
                mountPoint: "/mnt/checkpoints",
                filesystem: "ext4",
                totalBytes: 2 * 1024 * 1024 * 1024 * 1024,
                usedBytes: 1_120 * 1024 * 1024 * 1024,
                availableBytes: 928 * 1024 * 1024 * 1024,
                isSystemPseudo: false
            ),
            DiskMountMetrics(
                device: "tmpfs",
                mountPoint: "/dev/shm",
                filesystem: "tmpfs",
                totalBytes: 64 * 1024 * 1024 * 1024,
                usedBytes: 8 * 1024 * 1024 * 1024,
                availableBytes: 56 * 1024 * 1024 * 1024,
                isSystemPseudo: true
            )
        ]

        let diskIO = DiskIOMetrics(
            readBytesPerSec: max(4_000_000, 185_000_000 + wave * 64_000_000),
            writeBytesPerSec: max(2_000_000, 92_000_000 + ripple * 28_000_000)
        )

        let processes: [ProcessEntry] = [
            ProcessEntry(pid: 8821, command: "python3 -m worker.pipeline --shards 16", user: "ops", threadCount: 96, cpuPercent: clamp(412.0 + wave * 42.0, min: 80, max: 1200), memoryPercent: 31.6),
            ProcessEntry(pid: 8904, command: "clickhouse-server --config-file=/etc/clickhouse/config.xml", user: "clickhouse", threadCount: 148, cpuPercent: clamp(198.4 + ripple * 28.0, min: 40, max: 600), memoryPercent: 24.8),
            ProcessEntry(pid: 9012, command: "raylet --node-ip-address=10.88.1.40", user: "ops", threadCount: 64, cpuPercent: 74.2, memoryPercent: 8.4),
            ProcessEntry(pid: 4120, command: "kafka-server-start /etc/kafka/server.properties", user: "kafka", threadCount: 112, cpuPercent: 48.6, memoryPercent: 6.2),
            ProcessEntry(pid: 2210, command: "containerd", user: "root", threadCount: 38, cpuPercent: 12.1, memoryPercent: 1.9),
            ProcessEntry(pid: 2305, command: "dockerd", user: "root", threadCount: 44, cpuPercent: 9.8, memoryPercent: 2.1),
            ProcessEntry(pid: 3102, command: "vector --config /etc/vector/vector.toml", user: "vector", threadCount: 22, cpuPercent: 8.4, memoryPercent: 1.3),
            ProcessEntry(pid: 3440, command: "node_exporter", user: "prometheus", threadCount: 12, cpuPercent: 2.1, memoryPercent: 0.2),
            ProcessEntry(pid: 1120, command: "systemd-journald", user: "root", threadCount: 1, cpuPercent: 1.1, memoryPercent: 0.3),
            ProcessEntry(pid: 1511, command: "sshd: ops@pts/2", user: "ops", threadCount: 1, cpuPercent: 0.6, memoryPercent: 0.1),
            ProcessEntry(pid: 4401, command: "redis-server *:6379", user: "redis", threadCount: 6, cpuPercent: 4.5, memoryPercent: 2.2),
            ProcessEntry(pid: 4480, command: "minio server /mnt/datasets", user: "minio", threadCount: 41, cpuPercent: 14.3, memoryPercent: 3.1),
            ProcessEntry(pid: 5112, command: "envoy -c /etc/envoy/envoy.yaml", user: "envoy", threadCount: 34, cpuPercent: 7.2, memoryPercent: 1.1),
            ProcessEntry(pid: 5300, command: "consul agent -config-dir=/etc/consul.d", user: "consul", threadCount: 19, cpuPercent: 1.9, memoryPercent: 0.6),
            ProcessEntry(pid: 5890, command: "telegraf --config /etc/telegraf/telegraf.conf", user: "telegraf", threadCount: 15, cpuPercent: 1.4, memoryPercent: 0.4),
            ProcessEntry(pid: 6012, command: "nginx: worker process", user: "www-data", threadCount: 8, cpuPercent: 2.6, memoryPercent: 0.5),
            ProcessEntry(pid: 6140, command: "chronyd", user: "_chrony", threadCount: 1, cpuPercent: 0.1, memoryPercent: 0.1),
            ProcessEntry(pid: 6220, command: "irqbalance --foreground", user: "root", threadCount: 1, cpuPercent: 0.2, memoryPercent: 0.1),
            ProcessEntry(pid: 1, command: "/sbin/init", user: "root", threadCount: 1, cpuPercent: 0.1, memoryPercent: 0.1),
            ProcessEntry(pid: 422, command: "systemd-udevd", user: "root", threadCount: 1, cpuPercent: 0.0, memoryPercent: 0.1)
        ]

        let containers = ContainerSummary(
            runtime: .docker,
            availability: .ok,
            containers: [
                ContainerEntry(
                    id: "f1a23980c112",
                    name: "clickhouse-node",
                    image: "clickhouse/clickhouse-server:24.8",
                    state: .running,
                    statusText: "Up 45 days (healthy)",
                    ports: "0.0.0.0:8123->8123/tcp, 0.0.0.0:9000->9000/tcp",
                    cpuPercent: clamp(184.5 + ripple * 24.0, min: 35, max: 420),
                    memoryUsedBytes: 31_740 * 1024 * 1024,
                    memoryLimitBytes: 128 * 1024 * 1024 * 1024,
                    memoryPercent: 24.2
                ),
                ContainerEntry(
                    id: "f2b88142d409",
                    name: "minio-object-store",
                    image: "quay.io/minio/minio:latest",
                    state: .running,
                    statusText: "Up 45 days",
                    ports: "0.0.0.0:9001->9001/tcp, 0.0.0.0:9002->9000/tcp",
                    cpuPercent: clamp(14.3 + wave * 3.2, min: 1.5, max: 40),
                    memoryUsedBytes: 4_020 * 1024 * 1024,
                    memoryLimitBytes: 128 * 1024 * 1024 * 1024,
                    memoryPercent: 3.1
                ),
                ContainerEntry(
                    id: "f3c71009e231",
                    name: "vector-ingest",
                    image: "timberio/vector:0.41.1-debian",
                    state: .running,
                    statusText: "Up 19 days (healthy)",
                    ports: "8686/tcp",
                    cpuPercent: clamp(8.4 + ripple * 1.9, min: 1.0, max: 20),
                    memoryUsedBytes: 1_660 * 1024 * 1024,
                    memoryLimitBytes: 128 * 1024 * 1024 * 1024,
                    memoryPercent: 1.3
                ),
                ContainerEntry(
                    id: "f4d62311a884",
                    name: "schema-migrator",
                    image: "ghcr.io/acme/migrator:1.9",
                    state: .exited,
                    statusText: "Exited (0) 3 days ago",
                    ports: ""
                )
            ]
        )

        return MetricSnapshot(
            timestamp: timestamp,
            uptimeSeconds: 3_918_240 + Double(tick * 2), // ~45 days
            latencyMs: max(18.0, 142.6 + wave * 11.0),
            cpu: CpuMetrics(
                totalPercent: totalPct,
                userPercent: userPct,
                systemPercent: sysPct,
                iowaitPercent: iowaitPct,
                idlePercent: idlePct,
                load1: max(1.0, 21.4 + wave * 3.8),
                load5: 19.8,
                load15: 18.2,
                perCoreUsage: perCore
            ),
            memory: MemoryMetrics(
                totalBytes: totalMem,
                usedBytes: usedMem,
                availableBytes: availMem,
                cachedBytes: cachedMem,
                buffersBytes: buffersMem,
                swapTotalBytes: 16 * 1024 * 1024 * 1024,
                swapUsedBytes: 2_147_483_648
            ),
            network: NetworkMetrics(interfaces: interfaces, vnstat: nil),
            diskMounts: mounts,
            diskIO: diskIO,
            processSummary: ProcessThreadSummary(
                totalProcesses: 318,
                totalThreads: 1_842,
                runningThreads: 19 + (tick % 6),
                blockedThreads: 2 + (tick % 2)
            ),
            topProcesses: processes,
            containers: containers,
            gpus: GPUSummary(devices: [
                GPUDeviceMetrics(
                    id: "0000:00:02.0",
                    cardName: "card0",
                    name: "Intel UHD Graphics 730",
                    vendor: .intel,
                    kind: .integrated,
                    driver: "i915",
                    sriovVFCount: 7,
                    utilizationPercent: clamp(34.0 + wave * 22.0 + ripple * 8.0, min: 4, max: 88),
                    engines: [
                        GPUEngineMetric(id: "rcs", name: "3D / Render", utilizationPercent: clamp(24.0 + wave * 18.0, min: 2, max: 78)),
                        GPUEngineMetric(id: "vcs", name: "视频编解码", utilizationPercent: clamp(34.0 + wave * 22.0 + ripple * 8.0, min: 4, max: 88))
                    ],
                    memoryUsedBytes: UInt64(384 * 1024 * 1024),
                    memoryTotalBytes: nil,
                    memoryIsShared: true,
                    temperatureCelsius: clamp(54.0 + wave * 4.5, min: 38, max: 78),
                    powerWatts: clamp(2.1 + wave * 1.4, min: 0.4, max: 6.5),
                    clockMHz: clamp(950 + wave * 350, min: 300, max: 1450),
                    maxClockMHz: 1450,
                    telemetrySource: .intelGpuTop
                )
            ]),
            thermal: ThermalMetrics(
                cpuCelsius: clamp(68.4 + wave * 5.2, min: 48, max: 88),
                gpuCelsius: clamp(54.0 + wave * 4.5, min: 38, max: 78),
                systemCelsius: clamp(42.8 + ripple * 1.8, min: 32, max: 60),
                sensors: [
                    ThermalSensorReading(id: "cpu-tctl", name: "CPU Tctl", category: .cpu, celsius: clamp(68.4 + wave * 5.2, min: 48, max: 88), criticalCelsius: 95),
                    ThermalSensorReading(id: "gpu-0", name: "Intel UHD 730", category: .gpu, celsius: clamp(54.0 + wave * 4.5, min: 38, max: 78), criticalCelsius: 95),
                    ThermalSensorReading(id: "sys-acpi", name: "主板 ACPI", category: .motherboard, celsius: clamp(42.8 + ripple * 1.8, min: 32, max: 60), criticalCelsius: 85),
                    ThermalSensorReading(id: "nvme0", name: "NVMe 0", category: .disk, celsius: clamp(44.5 + wave * 2.0, min: 34, max: 70), criticalCelsius: 82)
                ]
            )
        )
    }

    // MARK: - 15-Minute History Builders

    /// Builds a 15-minute `RingBuffer<TimeSeriesPoint>` at 2-second intervals (450 samples).
    public static func makeHistory(
        endingAt endDate: Date = Date(),
        count: Int = 450,
        intervalSeconds: TimeInterval = 2,
        builder: (Date, Int) -> MetricSnapshot
    ) -> RingBuffer<TimeSeriesPoint> {
        var buffer = RingBuffer<TimeSeriesPoint>(capacity: RingBuffer<TimeSeriesPoint>.defaultCapacity)
        let startDate = endDate.addingTimeInterval(-Double(count - 1) * intervalSeconds)
        for index in 0..<count {
            let timestamp = startDate.addingTimeInterval(Double(index) * intervalSeconds)
            let snapshot = builder(timestamp, index)
            buffer.append(snapshot.toTimeSeriesPoint(includeVirtualNetwork: false))
        }
        return buffer
    }

    // MARK: - Pre-Populated Runtime States

    @MainActor
    public static func makeDemoRuntimeStates(now: Date = Date()) -> [ServerRuntimeState] {
        let debianHistory = makeHistory(endingAt: now, count: 450, intervalSeconds: 2, builder: makeDebianSnapshot)
        let debianLatest = makeDebianSnapshot(at: now, tick: 450)
        let debianState = ServerRuntimeState(
            config: debianVPSConfig,
            connectionState: .connected,
            staticInfo: debianStaticInfo,
            latestSnapshot: debianLatest,
            history: debianHistory,
            lastUpdated: now,
            isVisibleInDetail: false
        )

        let ubuntuHistory = makeHistory(endingAt: now, count: 450, intervalSeconds: 2, builder: makeUbuntuSnapshot)
        let ubuntuLatest = makeUbuntuSnapshot(at: now, tick: 450)
        let ubuntuState = ServerRuntimeState(
            config: ubuntuComputeConfig,
            connectionState: .connected,
            staticInfo: ubuntuStaticInfo,
            latestSnapshot: ubuntuLatest,
            history: ubuntuHistory,
            lastUpdated: now,
            isVisibleInDetail: false
        )

        let backupState = ServerRuntimeState(
            config: offlineBackupConfig,
            connectionState: .reconnecting(
                attempt: 3,
                nextRetrySeconds: 8,
                lastError: "SSH 连接超时（10s）：目标主机 192.0.2.19:22 无响应"
            ),
            staticInfo: backupStaticInfo,
            latestSnapshot: nil,
            history: RingBuffer(capacity: RingBuffer<TimeSeriesPoint>.defaultCapacity),
            lastUpdated: now.addingTimeInterval(-185),
            isVisibleInDetail: false
        )

        return [debianState, ubuntuState, backupState]
    }

    // MARK: - Local Mac Demo Fixture (for `--demo` + `monitorLocalHost` & UI snapshots)

    public static let localMacStaticInfo = StaticSystemInfo(
        hostname: "MacBook-Pro",
        osName: "macOS",
        osVersion: "15.4",
        kernelVersion: "Darwin 24.4.0",
        architecture: "arm64",
        cpuModel: "Apple M1",
        physicalCores: 8,
        logicalCores: 8,
        sshTargetHost: "localhost",
        interfaceIPs: ["192.168.31.108"],
        hasVnstat: false
    )

    public static func makeLocalMacSnapshot(at timestamp: Date, tick: Int) -> MetricSnapshot {
        let phase = Double(tick) * 0.14
        let user = clamp(16.0 + 7.5 * sin(phase), min: 4, max: 60)
        let sys = clamp(6.5 + 2.5 * cos(phase * 0.7), min: 2, max: 20)
        let total = clamp(user + sys, min: 5, max: 92)
        let perCore: [CoreUsage] = (0..<8).map { i in
            CoreUsage(id: i, usagePercent: clamp(total + 9.0 * sin(phase + Double(i) * 0.6), min: 3, max: 95))
        }
        let totalMem: UInt64 = 16 * 1024 * 1024 * 1024
        let usedMem = UInt64(Double(totalMem) * clamp(0.56 + 0.03 * sin(phase * 0.3), min: 0.4, max: 0.8))
        let cachedMem = UInt64(Double(totalMem) * 0.22)
        let gpuUtil = clamp(24.0 + 12.0 * sin(phase * 0.5), min: 2, max: 85)

        let cpu = CpuMetrics(
            totalPercent: total,
            userPercent: user,
            systemPercent: sys,
            iowaitPercent: 0,
            idlePercent: max(0, 100 - total),
            load1: 2.18,
            load5: 1.94,
            load15: 1.72,
            perCoreUsage: perCore
        )
        let memory = MemoryMetrics(
            totalBytes: totalMem,
            usedBytes: usedMem,
            availableBytes: totalMem - usedMem,
            cachedBytes: cachedMem,
            buffersBytes: 0,
            swapTotalBytes: 2 * 1024 * 1024 * 1024,
            swapUsedBytes: 512 * 1024 * 1024
        )
        let en0 = NetworkInterfaceMetrics(
            name: "en0",
            isVirtual: false,
            rxBytesPerSec: 1_850_000 + 620_000 * abs(sin(phase)),
            txBytesPerSec: 420_000 + 180_000 * abs(cos(phase)),
            bootRxBytes: 42_500_000_000,
            bootTxBytes: 11_200_000_000,
            sessionRxBytes: 380_000_000,
            sessionTxBytes: 94_000_000
        )
        let network = NetworkMetrics(interfaces: [en0], vnstat: nil)
        let diskMounts = [
            DiskMountMetrics(
                device: "/dev/disk3s1s1",
                mountPoint: "/",
                filesystem: "apfs",
                totalBytes: 494_384_795_648,
                usedBytes: 268_435_456_000,
                availableBytes: 225_949_339_648,
                isSystemPseudo: false
            )
        ]
        let diskIO = DiskIOMetrics(
            readBytesPerSec: 14_500_000 + 6_000_000 * abs(sin(phase)),
            writeBytesPerSec: 4_800_000 + 2_200_000 * abs(cos(phase))
        )
        let processSummary = ProcessThreadSummary(
            totalProcesses: 412,
            totalThreads: 2_480,
            runningThreads: 9,
            blockedThreads: 0
        )
        let topProcesses = [
            ProcessEntry(pid: 649, command: "WindowServer", user: "_windowserver", threadCount: 16, cpuPercent: 18.4, memoryPercent: 2.1),
            ProcessEntry(pid: 1420, command: "Xcode", user: "rick", threadCount: 44, cpuPercent: 14.2, memoryPercent: 8.6),
            ProcessEntry(pid: 2658, command: "ServerMonitor", user: "rick", threadCount: 8, cpuPercent: 1.2, memoryPercent: 0.4)
        ]
        let localCpuTemp = clamp(46.5 + 3.2 * sin(phase), min: 34, max: 78)
        let localGpuTemp = clamp(40.8 + 2.6 * sin(phase * 0.5), min: 30, max: 74)
        let appleGPU = GPUDeviceMetrics(
            id: "iokit-gpu-0",
            cardName: "gpu0",
            name: "Apple M1",
            vendor: .apple,
            kind: .integrated,
            driver: "AGXMetal",
            utilizationPercent: gpuUtil,
            engines: [
                GPUEngineMetric(id: "rcs", name: "3D / 渲染", utilizationPercent: gpuUtil),
                GPUEngineMetric(id: "ccs", name: "Tiler / 几何", utilizationPercent: max(0, gpuUtil - 4))
            ],
            memoryUsedBytes: 420 * 1024 * 1024,
            memoryTotalBytes: nil,
            memoryIsShared: true,
            temperatureCelsius: localGpuTemp,
            telemetrySource: .iokit,
            telemetryNote: "Apple 统一内存架构"
        )

        return MetricSnapshot(
            timestamp: timestamp,
            uptimeSeconds: 3 * 86_400 + 7 * 3_600 + 24 * 60 + Double(tick * 2),
            latencyMs: nil,
            cpu: cpu,
            memory: memory,
            network: network,
            diskMounts: diskMounts,
            diskIO: diskIO,
            processSummary: processSummary,
            topProcesses: topProcesses,
            containers: .unavailable,
            gpus: GPUSummary(devices: [appleGPU]),
            thermal: ThermalMetrics(
                cpuCelsius: localCpuTemp,
                gpuCelsius: localGpuTemp,
                systemCelsius: clamp(42.2 + 1.8 * cos(phase * 0.4), min: 32, max: 68),
                sensors: [
                    ThermalSensorReading(id: "mac-pacc", name: "CPU 性能核", category: .cpu, celsius: localCpuTemp),
                    ThermalSensorReading(id: "mac-eacc", name: "CPU 能效核", category: .cpu, celsius: clamp(41.2 + 1.6 * sin(phase), min: 30, max: 68)),
                    ThermalSensorReading(id: "mac-soc", name: "SoC 芯片", category: .motherboard, celsius: clamp(42.2 + 1.8 * cos(phase * 0.4), min: 32, max: 68)),
                    ThermalSensorReading(id: "mac-gpu", name: "GPU 核心", category: .gpu, celsius: localGpuTemp),
                    ThermalSensorReading(id: "mac-nand", name: "SSD 闪存", category: .disk, celsius: 37.5),
                    ThermalSensorReading(id: "mac-battery", name: "电池", category: .battery, celsius: 30.2)
                ]
            )
        )
    }

    @MainActor
    public static func makeLocalMacRuntimeState(now: Date = Date()) -> ServerRuntimeState {
        var history = RingBuffer<TimeSeriesPoint>(capacity: RingBuffer<TimeSeriesPoint>.defaultCapacity)
        var latest: MetricSnapshot?
        for idx in 0..<180 {
            let t = now.addingTimeInterval(Double(idx - 179) * 2)
            let snap = makeLocalMacSnapshot(at: t, tick: idx)
            history.append(snap.toTimeSeriesPoint())
            latest = snap
        }
        return ServerRuntimeState(
            config: ServerConfig.makeLocalHostConfig(customName: "本机 Mac"),
            connectionState: .connected,
            staticInfo: localMacStaticInfo,
            latestSnapshot: latest,
            history: history,
            lastUpdated: now,
            isVisibleInDetail: false
        )
    }

    // MARK: - Sample Host Key Challenge & SSH Config Entries

    public static let sampleHostKeyChallenge = HostKeyChallenge(
        serverId: debianServerID,
        host: "203.0.113.42",
        port: 22,
        keyType: "ssh-ed25519",
        fingerprintSHA256: "SHA256:9xK4mN2pQvR8tL1wY5zB7cD3eF6gH0jK2lM4nP6qR8s",
        publicKeyLine: "203.0.113.42 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExamplePublicKeyDataForPreviewOnly"
    )

    public static let sampleSSHConfigEntries: [SSHConfigHostEntry] = [
        SSHConfigHostEntry(
            alias: "prod-tokyo-web",
            hostName: "203.0.113.42",
            user: "deploy",
            port: 22,
            identityFile: "~/.ssh/id_ed25519",
            proxyJump: nil
        ),
        SSHConfigHostEntry(
            alias: "eu-compute-04",
            hostName: "198.51.100.88",
            user: "ops",
            port: 2222,
            identityFile: "~/.ssh/id_ed25519_compute",
            proxyJump: "bastion.internal"
        ),
        SSHConfigHostEntry(
            alias: "staging-db",
            hostName: "10.20.30.40",
            user: "postgres",
            port: 22,
            identityFile: nil,
            proxyJump: "prod-tokyo-web"
        )
    ]

    private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(upper, Swift.max(lower, value))
    }

    // MARK: - Demo Container Inspect & Live Log Fixtures

    public static func makeDemoContainerInspect(
        for entry: ContainerEntry,
        runtime: ContainerRuntimeKind
    ) -> ContainerInspectInfo {
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        let ports: [ContainerPortBinding] = entry.ports
            .split(separator: ",")
            .compactMap { part -> ContainerPortBinding? in
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                if let arrow = trimmed.range(of: "->") {
                    let hostPart = String(trimmed[..<arrow.lowerBound])
                    let containerPort = String(trimmed[arrow.upperBound...])
                    if let colon = hostPart.lastIndex(of: ":") {
                        let ip = String(hostPart[..<colon])
                        let port = String(hostPart[hostPart.index(after: colon)...])
                        return ContainerPortBinding(containerPort: containerPort, hostIP: ip, hostPort: port)
                    }
                    return ContainerPortBinding(containerPort: containerPort, hostIP: "0.0.0.0", hostPort: hostPart)
                }
                return ContainerPortBinding(containerPort: trimmed)
            }

        return ContainerInspectInfo(
            id: entry.id + "9f8e7d6c5b4a3210fedcba9876543210abcdef1234567890",
            name: entry.name,
            image: entry.image,
            imageId: "sha256:6a4c2f9e8d7b103a4f5e6c7d8b9a0123456789abcdef0123456789abcdef0123",
            runtime: runtime,
            state: entry.state,
            statusText: entry.statusText,
            createdAt: iso.string(from: now.addingTimeInterval(-14 * 86_400)),
            startedAt: entry.state.isRunning ? iso.string(from: now.addingTimeInterval(-3 * 86_400)) : "",
            finishedAt: entry.state.isRunning ? "" : iso.string(from: now.addingTimeInterval(-3600)),
            pid: entry.state.isRunning ? 18422 : nil,
            exitCode: entry.state.isRunning ? 0 : 137,
            oomKilled: false,
            restartCount: entry.state == .restarting ? 4 : 0,
            restartPolicy: "unless-stopped",
            platform: "linux",
            driver: "overlay2",
            workingDir: "/app",
            entrypoint: ["/docker-entrypoint.sh"],
            command: entry.image.contains("nginx") ? ["nginx", "-g", "daemon off;"] : ["run", "--port", "8080"],
            networkMode: "app_default",
            networks: [
                ContainerNetworkEndpoint(
                    name: "app_default",
                    ipAddress: "172.20.0.14",
                    gateway: "172.20.0.1",
                    macAddress: "02:42:ac:14:00:0e",
                    aliases: [entry.name]
                )
            ],
            ports: ports,
            mounts: [
                ContainerMountInfo(type: "bind", source: "/srv/\(entry.name)/config", destination: "/etc/app/config", readOnly: true),
                ContainerMountInfo(type: "volume", source: "\(entry.name)_data", destination: "/var/lib/app/data", readOnly: false)
            ],
            environment: [
                ContainerEnvVar(key: "APP_ENV", value: "production"),
                ContainerEnvVar(key: "LOG_LEVEL", value: "info"),
                ContainerEnvVar(key: "TZ", value: "Asia/Shanghai"),
                ContainerEnvVar(key: "DATABASE_URL", value: "postgres://app:s3cr3t@postgres:5432/prod"),
                ContainerEnvVar(key: "API_TOKEN", value: "sk-demo-9876543210abcdef")
            ],
            labels: [
                ContainerLabelItem(key: "com.docker.compose.project", value: "servermonitor-stack"),
                ContainerLabelItem(key: "com.docker.compose.service", value: entry.name),
                ContainerLabelItem(key: "org.opencontainers.image.source", value: "https://github.com/example/\(entry.name)")
            ],
            healthStatus: entry.healthBadge,
            healthFailingStreak: entry.isUnhealthy ? 3 : 0,
            healthLogs: entry.healthBadge == nil ? [] : [
                ContainerHealthLog(
                    start: iso.string(from: now.addingTimeInterval(-30)),
                    end: iso.string(from: now.addingTimeInterval(-29)),
                    exitCode: entry.isUnhealthy ? 1 : 0,
                    output: entry.isUnhealthy ? "HTTP 503 Service Unavailable" : "OK"
                )
            ]
        )
    }

    public static func makeDemoLogStream(
        containerName: String,
        tailLines: Int,
        timestamps: Bool
    ) -> AsyncThrowingStream<Data, Error> {
        let initialCount = max(12, min(tailLines, 40))
        return AsyncThrowingStream { continuation in
            let task = Task {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

                let templates = [
                    "INFO  [\(containerName)] HTTP GET /api/v1/health 200 1.4ms",
                    "INFO  [\(containerName)] Worker pool active=4 queued=0 p99=6.2ms",
                    "DEBUG [\(containerName)] Cache hit ratio 98.4% (keys=14209)",
                    "INFO  [\(containerName)] HTTP POST /api/v1/metrics/ingest 202 3.8ms",
                    "WARN  [\(containerName)] Slow upstream query took 142ms (table=events)",
                    "INFO  [\(containerName)] Connection pool stats idle=8 in_use=3",
                    "ERROR [\(containerName)] Upstream dial timeout retrying attempt=1/3"
                ]

                var initialChunk = ""
                let now = Date()
                for idx in 0..<initialCount {
                    let t = now.addingTimeInterval(Double(idx - initialCount) * 1.1)
                    let msg = templates[idx % templates.count]
                    if timestamps {
                        initialChunk += "\(iso.string(from: t)) \(msg)\n"
                    } else {
                        initialChunk += "\(msg)\n"
                    }
                }
                continuation.yield(Data(initialChunk.utf8))

                var seq = initialCount
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(750))
                    guard !Task.isCancelled else { break }
                    let msg = templates[seq % templates.count] + " #\(seq)"
                    seq += 1
                    let line = timestamps ? "\(iso.string(from: Date())) \(msg)\n" : "\(msg)\n"
                    continuation.yield(Data(line.utf8))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
