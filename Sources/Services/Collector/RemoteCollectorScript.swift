import Foundation

/// Shared delimiter markers between the remote Linux shell collector script and `LinuxMetricsParser`.
enum CollectorFrameMarkers {
    static let staticBegin = "===SM_STATIC_START==="
    static let staticEnd = "===SM_STATIC_END==="
    static let frameBegin = "===SM_FRAME_START==="
    static let frameEnd = "===SM_FRAME_END==="

    // Static header sections
    static let hostname = "---HOSTNAME---"
    static let osRelease = "---OS_RELEASE---"
    static let uname = "---UNAME---"
    static let cpuInfo = "---CPUINFO---"
    static let ips = "---IPS---"
    static let vnstatCheck = "---VNSTAT_CHECK---"
    static let containerRuntime = "---CONTAINER_RT---"

    // Periodic frame sections
    static let timestamp = "---TIMESTAMP---"
    static let uptime = "---UPTIME---"
    static let loadAvg = "---LOADAVG---"
    static let stat = "---STAT---"
    static let memInfo = "---MEMINFO---"
    static let netDev = "---NETDEV---"
    static let diskStats = "---DISKSTATS---"
    static let df = "---DF---"
    static let procs = "---PROCS---"
    static let vnstat = "---VNSTAT---"
    static let containers = "---CONTAINERS---"
    static let containerStats = "---CONTAINER_STATS---"
}

/// Generates a POSIX `sh` streaming collector script for remote Debian/Ubuntu Linux servers.
///
/// Performance-optimized design:
/// - Reads all 6 `/proc` files (`/proc/uptime`, `/proc/loadavg`, `/proc/stat`, `/proc/meminfo`,
///   `/proc/net/dev`, `/proc/diskstats`) in a **single `awk` invocation** per tick instead of 7 forks.
/// - Runs `df -P -T -B1` every ~10 seconds (first tick immediate; cached by parser in between) to avoid
///   stalling spinning HDDs or FUSE mounts every 1–2s.
/// - Collapses process/thread totals + Top 20 listing into a **single `ps | awk` scan** when enabled.
/// - Runs as any standard non-root user (zero `sudo`, zero external network or public-IP calls).
struct RemoteCollectorScriptProvider: RemoteCollectorScriptProviding {
    let staticBeginMarker: String = CollectorFrameMarkers.staticBegin
    let staticEndMarker: String = CollectorFrameMarkers.staticEnd
    let frameBeginMarker: String = CollectorFrameMarkers.frameBegin
    let frameEndMarker: String = CollectorFrameMarkers.frameEnd

    init() {}

    func makeCollectorScript(intervalSeconds: Int, includeProcesses: Bool) -> String {
        let clampedInterval = max(1, min(intervalSeconds, 3600))
        let includeProcsFlag = includeProcesses ? 1 : 0

        let processBlock: String
        if includeProcsFlag == 1 {
            processBlock = """
              printf '%s\\n' '\(CollectorFrameMarkers.procs)'
              ps -eo pid=,nlwp=,pcpu=,pmem=,user=,comm= --sort=-pcpu 2>/dev/null | awk '
                NF >= 6 {
                  procs++
                  threads += $2
                  if (procs <= 20) top[procs] = $0
                }
                END {
                  printf "PROCS_TOTAL=%d\\nTHREADS_TOTAL=%d\\n", procs, threads
                  for (i = 1; i <= procs && i <= 20; i++) print top[i]
                }
              ' || true
            """
        } else {
            processBlock = """
              # Process table collection disabled for background overview polling
            """
        }

        return """
        #!/bin/sh
        export LC_ALL=C
        PATH="$PATH:/usr/sbin:/sbin:/usr/local/sbin"
        export PATH

        TAB=$(printf '\\t')
        C_STATS_FILE=""
        C_STATS_PID=""
        sm_cleanup() {
          if [ -n "$C_STATS_PID" ]; then
            kill "$C_STATS_PID" 2>/dev/null || true
          fi
          if [ -n "$C_STATS_FILE" ]; then
            rm -f "$C_STATS_FILE" "${C_STATS_FILE}.tmp" 2>/dev/null || true
          fi
          exit 0
        }
        trap sm_cleanup INT TERM HUP

        INTERVAL=\(clampedInterval)
        DF_ELAPSED=10
        VNSTAT_ELAPSED=60
        C_PS_ELAPSED=6
        C_STATS_ELAPSED=10
        C_LAST_OK=0
        C_HAS_RUNNING=0

        if command -v vnstat >/dev/null 2>&1; then
          HAS_VNSTAT=1
        else
          HAS_VNSTAT=0
        fi

        if command -v docker >/dev/null 2>&1; then
          CONTAINER_RT="docker"
        elif command -v podman >/dev/null 2>&1; then
          CONTAINER_RT="podman"
        else
          CONTAINER_RT=""
        fi

        if [ -n "$CONTAINER_RT" ]; then
          C_STATS_FILE=$(mktemp /tmp/sm_cstats.XXXXXX 2>/dev/null || printf '/tmp/sm_cstats.%s' "$$")
          rm -f "$C_STATS_FILE" 2>/dev/null || true
        fi

        printf '%s\\n' '\(staticBeginMarker)'
        printf '%s\\n' '\(CollectorFrameMarkers.hostname)'
        hostname 2>/dev/null || cat /proc/sys/kernel/hostname 2>/dev/null || true

        printf '%s\\n' '\(CollectorFrameMarkers.osRelease)'
        cat /etc/os-release 2>/dev/null || true

        printf '%s\\n' '\(CollectorFrameMarkers.uname)'
        uname -r 2>/dev/null || true
        uname -m 2>/dev/null || true

        printf '%s\\n' '\(CollectorFrameMarkers.cpuInfo)'
        CPU_MODEL=$(awk -F: '/^[Mm]odel name[ \\t]*:/{gsub(/^[ \\t]+|[ \\t]+$/,"",$2); print $2; exit}' /proc/cpuinfo 2>/dev/null)
        if [ -z "$CPU_MODEL" ]; then
          CPU_MODEL=$(awk -F: '/^(Model|Hardware|Processor)[ \\t]*:/{gsub(/^[ \\t]+|[ \\t]+$/,"",$2); print $2; exit}' /proc/cpuinfo 2>/dev/null)
        fi
        if [ -z "$CPU_MODEL" ] && command -v lscpu >/dev/null 2>&1; then
          CPU_MODEL=$(lscpu 2>/dev/null | awk -F: '/^Model name[ \\t]*:/{gsub(/^[ \\t]+|[ \\t]+$/,"",$2); print $2; exit}')
        fi
        CPU_LOGICAL=$(nproc 2>/dev/null || grep -c '^processor[ \\t]*:' /proc/cpuinfo 2>/dev/null || echo 1)
        CPU_PHYSICAL=$(awk -F: '
          /^physical id[ \\t]*:/ { gsub(/^[ \\t]+|[ \\t]+$/,"",$2); pid=$2 }
          /^core id[ \\t]*:/ { gsub(/^[ \\t]+|[ \\t]+$/,"",$2); cid=$2; if (pid != "") seen[pid ":" cid]=1 }
          END { n=0; for (k in seen) n++; if (n > 0) print n }
        ' /proc/cpuinfo 2>/dev/null)
        if [ -z "$CPU_PHYSICAL" ]; then
          CPU_PHYSICAL=$(awk -F: '/^cpu cores[ \\t]*:/{gsub(/^[ \\t]+|[ \\t]+$/,"",$2); print $2; exit}' /proc/cpuinfo 2>/dev/null)
        fi
        if [ -z "$CPU_PHYSICAL" ]; then
          CPU_PHYSICAL="$CPU_LOGICAL"
        fi
        printf 'model_name=%s\\n' "$CPU_MODEL"
        printf 'physical_cores=%s\\n' "$CPU_PHYSICAL"
        printf 'logical_cores=%s\\n' "$CPU_LOGICAL"

        printf '%s\\n' '\(CollectorFrameMarkers.ips)'
        ip -o addr show scope global 2>/dev/null || hostname -I 2>/dev/null || true

        printf '%s\\n' '\(CollectorFrameMarkers.vnstatCheck)'
        printf '%s\\n' "$HAS_VNSTAT"
        printf '%s\\n' '\(CollectorFrameMarkers.containerRuntime)'
        printf '%s\\n' "$CONTAINER_RT"
        printf '%s\\n' '\(staticEndMarker)' || sm_cleanup

        while :; do
          printf '%s\\n' '\(frameBeginMarker)' || exit 0

          awk '
            FNR == 1 {
              if (FILENAME == "/proc/uptime") print "\(CollectorFrameMarkers.uptime)"
              else if (FILENAME == "/proc/loadavg") print "\(CollectorFrameMarkers.loadAvg)"
              else if (FILENAME == "/proc/stat") print "\(CollectorFrameMarkers.stat)"
              else if (FILENAME == "/proc/meminfo") print "\(CollectorFrameMarkers.memInfo)"
              else if (FILENAME == "/proc/net/dev") print "\(CollectorFrameMarkers.netDev)"
              else if (FILENAME == "/proc/diskstats") print "\(CollectorFrameMarkers.diskStats)"
            }
            FILENAME == "/proc/stat" {
              if ($1 ~ /^cpu[0-9]*$/ || $1 == "procs_running" || $1 == "procs_blocked") print
              next
            }
            FILENAME == "/proc/meminfo" {
              if ($1 ~ /^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SReclaimable|SwapTotal|SwapFree):$/) print
              next
            }
            { print }
          ' /proc/uptime /proc/loadavg /proc/stat /proc/meminfo /proc/net/dev /proc/diskstats 2>/dev/null || true

          if [ "$DF_ELAPSED" -ge 10 ]; then
            printf '%s\\n' '\(CollectorFrameMarkers.df)'
            df -P -T -B1 2>/dev/null || df -P -k 2>/dev/null || true
            DF_ELAPSED=0
          fi
          DF_ELAPSED=$((DF_ELAPSED + INTERVAL))

        \(processBlock)

          if [ "$HAS_VNSTAT" = "1" ]; then
            if [ "$VNSTAT_ELAPSED" -ge 60 ]; then
              printf '%s\\n' '\(CollectorFrameMarkers.vnstat)'
              vnstat --json 2>/dev/null || true
              VNSTAT_ELAPSED=0
            fi
            VNSTAT_ELAPSED=$((VNSTAT_ELAPSED + INTERVAL))
          fi

          if [ -n "$CONTAINER_RT" ]; then
            if [ "$C_PS_ELAPSED" -ge 6 ]; then
              printf '%s\\n' '\(CollectorFrameMarkers.containers)'
              printf 'RUNTIME=%s\\n' "$CONTAINER_RT"
              C_OUT=$("$CONTAINER_RT" ps -a --format "{{.ID}}${TAB}{{.Names}}${TAB}{{.Image}}${TAB}{{.State}}${TAB}{{.Status}}${TAB}{{.Ports}}" 2>&1)
              C_RC=$?
              if [ "$C_RC" -eq 0 ]; then
                C_LAST_OK=1
                printf 'STATUS=ok\\n'
                if [ -n "$C_OUT" ]; then
                  printf '%s\\n' "$C_OUT"
                  if printf '%s\\n' "$C_OUT" | grep -qi "${TAB}running${TAB}"; then
                    C_HAS_RUNNING=1
                  else
                    C_HAS_RUNNING=0
                  fi
                else
                  C_HAS_RUNNING=0
                fi
              else
                C_LAST_OK=0
                C_HAS_RUNNING=0
                printf 'STATUS=error\\n'
                printf 'ERR=%s\\n' "$(printf '%s' "$C_OUT" | tr '\\r\\n' '  ' | cut -c1-240)"
              fi
              C_PS_ELAPSED=0
            fi
            C_PS_ELAPSED=$((C_PS_ELAPSED + INTERVAL))

            if [ -n "$C_STATS_FILE" ] && [ -s "$C_STATS_FILE" ]; then
              printf '%s\\n' '\(CollectorFrameMarkers.containerStats)'
              cat "$C_STATS_FILE" 2>/dev/null || true
              rm -f "$C_STATS_FILE" 2>/dev/null || true
            fi

            if [ "$C_LAST_OK" = "1" ] && [ "$C_HAS_RUNNING" = "1" ] && [ "$C_STATS_ELAPSED" -ge 10 ]; then
              C_RUNNING_WORKER=0
              if [ -n "$C_STATS_PID" ] && kill -0 "$C_STATS_PID" 2>/dev/null; then
                C_RUNNING_WORKER=1
              fi
              if [ "$C_RUNNING_WORKER" = "0" ]; then
                (
                  S_OUT=$("$CONTAINER_RT" stats --no-stream --format "{{.ID}}${TAB}{{.CPUPerc}}${TAB}{{.MemUsage}}${TAB}{{.MemPerc}}" 2>/dev/null)
                  if [ "$?" -eq 0 ] && [ -n "$S_OUT" ]; then
                    printf '%s\\n' "$S_OUT" > "${C_STATS_FILE}.tmp" 2>/dev/null && mv -f "${C_STATS_FILE}.tmp" "$C_STATS_FILE" 2>/dev/null || true
                  fi
                ) &
                C_STATS_PID=$!
                C_STATS_ELAPSED=0
              fi
            fi
            C_STATS_ELAPSED=$((C_STATS_ELAPSED + INTERVAL))
          fi

          printf '%s\\n' '\(frameEndMarker)' || sm_cleanup
          sleep "$INTERVAL" || sm_cleanup
        done
        sm_cleanup
        """
    }
}
