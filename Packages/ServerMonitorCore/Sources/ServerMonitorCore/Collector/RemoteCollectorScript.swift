import Foundation

/// Shared delimiter markers between the remote Linux shell collector script and `LinuxMetricsParser`.
public enum CollectorFrameMarkers {
    public static let staticBegin = "===SM_STATIC_START==="
    public static let staticEnd = "===SM_STATIC_END==="
    public static let frameBegin = "===SM_FRAME_START==="
    public static let frameEnd = "===SM_FRAME_END==="

    // Static header sections
    public static let hostname = "---HOSTNAME---"
    public static let osRelease = "---OS_RELEASE---"
    public static let uname = "---UNAME---"
    public static let cpuInfo = "---CPUINFO---"
    public static let ips = "---IPS---"
    public static let vnstatCheck = "---VNSTAT_CHECK---"
    public static let containerRuntime = "---CONTAINER_RT---"

    // Periodic frame sections
    public static let timestamp = "---TIMESTAMP---"
    public static let uptime = "---UPTIME---"
    public static let loadAvg = "---LOADAVG---"
    public static let stat = "---STAT---"
    public static let memInfo = "---MEMINFO---"
    public static let netDev = "---NETDEV---"
    public static let diskStats = "---DISKSTATS---"
    public static let df = "---DF---"
    public static let procs = "---PROCS---"
    public static let vnstat = "---VNSTAT---"
    public static let containers = "---CONTAINERS---"
    public static let containerStats = "---CONTAINER_STATS---"
    public static let gpu = "---GPU---"
    public static let thermal = "---THERMAL---"
}

/// Generates a POSIX `sh` streaming collector script supporting both remote Linux (`/proc`, `/sys/class/drm`)
/// and remote macOS (`Darwin`: `iostat`, `vm_stat`, `sysctl`, `netstat`, `ioreg`, `df`, `ps`, Docker/OrbStack/Podman).
///
/// The script automatically detects the remote OS via `uname -s` at startup:
/// - **Linux**: reads `/proc` telemetry directly (including zero-`ps` real-time delta process CPU from `/proc/[0-9]*/stat`),
///   throttles `df`/`vnstat`/containers/process scans, and discovers Intel/AMD/NVIDIA GPUs.
/// - **macOS (Darwin)**: uses zero-dependency built-in CLI tools (zero `sudo`) to stream CPU, load, Memory/Swap,
///   Apple/Intel/AMD GPU (`IOAccelerator`), per-NIC network counters, disk I/O (`IOBlockStorageDriver`), APFS mounts,
///   throttled self-filtered Top 20 processes, and optional Docker/OrbStack/Podman containers.
public struct RemoteCollectorScriptProvider: RemoteCollectorScriptProviding {
    public let staticBeginMarker: String = CollectorFrameMarkers.staticBegin
    public let staticEndMarker: String = CollectorFrameMarkers.staticEnd
    public let frameBeginMarker: String = CollectorFrameMarkers.frameBegin
    public let frameEndMarker: String = CollectorFrameMarkers.frameEnd

    public init() {}

    public func makeCollectorScript(intervalSeconds: Int, includeProcesses: Bool) -> String {
        let clampedInterval = max(1, min(intervalSeconds, 3600))
        let includeProcsFlag = includeProcesses ? 1 : 0

        let linuxProcessBlock: String
        let darwinProcessBlock: String
        if includeProcsFlag == 1 {
            linuxProcessBlock = """
              if [ "$PROCS_ELAPSED" -ge 2 ]; then
                PROCS_CACHE=$(
                  printf '%s\\n' /proc/[0-9]* | awk \\
                    -v self_sh="$$" \\
                    -v ncpu="$CPU_LOGICAL" \\
                    -v psize="$LINUX_PAGESIZE" \\
                    -v memkb="$LINUX_MEMTOTAL_KB" \\
                    -v clktck="$LINUX_CLK_TCK" \\
                    -v state_in="$PROC_STATE_FILE" \\
                    -v state_out="${PROC_STATE_FILE:+${PROC_STATE_FILE}.tmp}" '
                    BEGIN {
                      if (ncpu < 1) ncpu = 1
                      if (psize < 1) psize = 4096
                      if (clktck < 1) clktck = 100
                      mem_bytes = memkb * 1024.0
                      while ((getline pl < "/etc/passwd") > 0) {
                        n = split(pl, pf, ":")
                        if (n >= 3 && !(pf[3] in uid2name)) uid2name[pf[3]] = pf[1]
                      }
                      close("/etc/passwd")
                      awk_pid = -1; awk_ppid = -1
                      if ((getline sl < "/proc/self/stat") > 0) {
                        if (match(sl, /\\(.*\\)/)) {
                          awk_pid = substr(sl, 1, RSTART - 2) + 0
                          split(substr(sl, RSTART + RLENGTH), sf)
                          awk_ppid = sf[2] + 0
                        }
                      }
                      close("/proc/self/stat")
                      up_sec = 0
                      if ((getline ul < "/proc/uptime") > 0) {
                        split(ul, uf)
                        up_sec = uf[1] + 0
                      }
                      close("/proc/uptime")
                      cur_tot = 0
                      if ((getline cl < "/proc/stat") > 0) {
                        n = split(cl, cf)
                        if (cf[1] == "cpu") {
                          for (i = 2; i <= n && i <= 9; i++) cur_tot += cf[i] + 0
                        }
                      }
                      close("/proc/stat")
                      prev_tot = 0; has_prev = 0
                      if (state_in != "") {
                        if ((getline hdr < state_in) > 0) {
                          split(hdr, hf)
                          if (hf[1] == "TOT") {
                            prev_tot = hf[2] + 0
                            if (prev_tot > 0 && cur_tot > prev_tot) has_prev = 1
                          }
                        }
                        if (has_prev) {
                          while ((getline pv < state_in) > 0) {
                            split(pv, pvf)
                            prev_start[pvf[1]] = pvf[2]
                            prev_ticks[pvf[1]] = pvf[3] + 0
                          }
                        }
                        close(state_in)
                      }
                      dt_tot = has_prev ? (cur_tot - prev_tot) : 0
                      if (state_out != "") {
                        printf "TOT %.0f\\n", cur_tot > state_out
                      }
                      procs = 0; threads = 0; top_n = 0
                    }
                    {
                      pid_str = $0
                      sub(/^\\/proc\\//, "", pid_str)
                      if (pid_str !~ /^[0-9]+$/) next
                      pid = pid_str + 0
                      if (pid == self_sh || pid == awk_pid || (awk_ppid > 1 && pid == awk_ppid)) next
                      sf_path = $0 "/stat"
                      if ((getline line < sf_path) <= 0) { close(sf_path); next }
                      close(sf_path)
                      if (!match(line, /\\(.*\\)/)) next
                      comm = substr(line, RSTART + 1, RLENGTH - 2)
                      after = substr(line, RSTART + RLENGTH)
                      nf = split(after, f)
                      if (nf < 22) next
                      ppid = f[2] + 0
                      if ((self_sh > 1 && ppid == self_sh) || (awk_ppid > 1 && ppid == awk_ppid)) next
                      utime = f[12] + 0
                      stime = f[13] + 0
                      nlwp = f[18] + 0
                      if (nlwp < 1) nlwp = 1
                      st = f[20]
                      rss = f[22] + 0
                      pticks = utime + stime
                      procs++
                      threads += nlwp
                      if (state_out != "") {
                        printf "%d %s %.0f\\n", pid, st, pticks > state_out
                      }
                      if (has_prev && dt_tot > 0) {
                        if ((pid in prev_start) && prev_start[pid] == st) {
                          dp = pticks - prev_ticks[pid]
                          if (dp < 0) dp = 0
                        } else {
                          dp = pticks
                          if (dp > dt_tot) dp = dt_tot
                        }
                        pcpu = (dp / dt_tot) * ncpu * 100.0
                      } else {
                        age = up_sec * clktck - (st + 0)
                        if (age < clktck) age = clktck
                        pcpu = (pticks / age) * 100.0
                      }
                      max_cpu = ncpu * 100.0
                      if (pcpu > max_cpu) pcpu = max_cpu
                      if (pcpu < 0) pcpu = 0
                      pmem = (mem_bytes > 0) ? ((rss * psize) / mem_bytes) * 100.0 : 0.0
                      if (pmem > 100.0) pmem = 100.0
                      if (pmem < 0) pmem = 0.0
                      if (top_n < 20 || pcpu > top_cpu[top_n] || (pcpu == top_cpu[top_n] && pmem > top_mem[top_n])) {
                        pos = (top_n < 20) ? ++top_n : 20
                        while (pos > 1 && (pcpu > top_cpu[pos - 1] || (pcpu == top_cpu[pos - 1] && pmem > top_mem[pos - 1]))) {
                          top_pid[pos] = top_pid[pos - 1]
                          top_nlwp[pos] = top_nlwp[pos - 1]
                          top_cpu[pos] = top_cpu[pos - 1]
                          top_mem[pos] = top_mem[pos - 1]
                          top_comm[pos] = top_comm[pos - 1]
                          pos--
                        }
                        top_pid[pos] = pid
                        top_nlwp[pos] = nlwp
                        top_cpu[pos] = pcpu
                        top_mem[pos] = pmem
                        top_comm[pos] = comm
                      }
                    }
                    END {
                      if (state_out != "") close(state_out)
                      printf "PROCS_TOTAL=%d\\nTHREADS_TOTAL=%d\\n", procs, threads
                      for (i = 1; i <= top_n; i++) {
                        usr = "?"
                        st_path = "/proc/" top_pid[i] "/status"
                        while ((getline stl < st_path) > 0) {
                          if (stl ~ /^Uid:/) {
                            split(stl, uf)
                            uid = uf[2]
                            usr = (uid in uid2name) ? uid2name[uid] : uid
                            break
                          }
                        }
                        close(st_path)
                        c = top_comm[i]
                        gsub(/[\\r\\n\\t]+/, " ", c)
                        if (c == "") c = "?"
                        printf "%d %d %.1f %.1f %s %s\\n", top_pid[i], top_nlwp[i], top_cpu[i], top_mem[i], usr, c
                      }
                    }
                  ' 2>/dev/null || true
                )
                if [ -n "$PROC_STATE_FILE" ] && [ -f "${PROC_STATE_FILE}.tmp" ]; then
                  mv -f "${PROC_STATE_FILE}.tmp" "$PROC_STATE_FILE" 2>/dev/null || true
                fi
                PROCS_ELAPSED=0
              fi
              printf '%s\\n' '\(CollectorFrameMarkers.procs)'
              if [ -n "$PROCS_CACHE" ]; then
                printf '%s\\n' "$PROCS_CACHE"
              fi
              PROCS_ELAPSED=$((PROCS_ELAPSED + INTERVAL))
            """
            darwinProcessBlock = """
              if [ "$PROCS_ELAPSED" -ge 3 ]; then
                PROCS_CACHE=$(
                  ps -Arco pid=,ppid=,pcpu=,pmem=,user=,comm= 2>/dev/null | awk -v self_sh="$$" '
                    function is_self(p,    d) {
                      d = 0
                      while (p > 1 && d < 6) {
                        if (p == self_sh) return 1
                        if (!(p in parent_of)) break
                        p = parent_of[p]
                        d++
                      }
                      return (p == self_sh) ? 1 : 0
                    }
                    NF >= 6 {
                      pid = $1 + 0; ppid = $2 + 0; pcpu = $3; pmem = $4; usr = $5
                      parent_of[pid] = ppid
                      all_n++
                      all_pid[all_n] = pid
                      if (cand_n < 30) {
                        cmd = ""
                        for (i = 6; i <= NF; i++) cmd = (i == 6 ? $i : cmd " " $i)
                        n = split(cmd, parts, "/")
                        if (n > 1 && parts[n] != "") cmd = parts[n]
                        cand_n++
                        c_pid[cand_n] = pid
                        c_row[cand_n] = pid " 1 " pcpu " " pmem " " usr " " cmd
                      }
                    }
                    END {
                      procs = 0
                      for (i = 1; i <= all_n; i++) {
                        if (!is_self(all_pid[i])) procs++
                      }
                      out_n = 0
                      for (i = 1; i <= cand_n && out_n < 20; i++) {
                        if (!is_self(c_pid[i])) {
                          out_n++
                          out[out_n] = c_row[i]
                        }
                      }
                      printf "PROCS_TOTAL=%d\\nTHREADS_TOTAL=%d\\n", procs, procs
                      for (i = 1; i <= out_n; i++) print out[i]
                    }
                  ' || true
                )
                PROCS_ELAPSED=0
              fi
              printf '%s\\n' '\(CollectorFrameMarkers.procs)'
              if [ -n "$PROCS_CACHE" ]; then
                printf '%s\\n' "$PROCS_CACHE"
              fi
              PROCS_ELAPSED=$((PROCS_ELAPSED + INTERVAL))
            """
        } else {
            linuxProcessBlock = """
              # Process table collection disabled for background overview polling
            """
            darwinProcessBlock = """
              # Process table collection disabled for background overview polling
            """
        }

        return """
        #!/bin/sh
        export LC_ALL=C
        PATH="$PATH:/usr/sbin:/sbin:/usr/local/sbin:/opt/homebrew/bin:/usr/local/bin:/Applications/OrbStack.app/Contents/MacOS/xbin"
        export PATH

        TAB=$(printf '\\t')
        C_STATS_FILE=""
        C_STATS_PID=""
        PROC_STATE_FILE=""
        PROCS_CACHE=""
        IGT_SLOT=""
        IGT_FILE=""
        IGT_PID=""
        IGT_TICKS=0
        SM_CLEANED=0
        sm_cleanup() {
          if [ "$SM_CLEANED" = "1" ]; then
            return 0
          fi
          SM_CLEANED=1
          if [ -n "$C_STATS_PID" ]; then
            kill "$C_STATS_PID" 2>/dev/null || true
          fi
          if [ -n "$C_STATS_FILE" ]; then
            rm -f "$C_STATS_FILE" "${C_STATS_FILE}.tmp" 2>/dev/null || true
          fi
          if [ -n "$PROC_STATE_FILE" ]; then
            rm -f "$PROC_STATE_FILE" "${PROC_STATE_FILE}.tmp" 2>/dev/null || true
          fi
          if [ -n "$IGT_PID" ]; then
            kill "$IGT_PID" 2>/dev/null || true
          fi
          if [ -n "$IGT_FILE" ]; then
            rm -f "$IGT_FILE" 2>/dev/null || true
          fi
          exit 0
        }
        trap sm_cleanup EXIT INT TERM HUP PIPE

        INTERVAL=\(clampedInterval)
        DF_ELAPSED=10
        PROCS_ELAPSED=3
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

        SM_OS=$(uname -s 2>/dev/null || echo Linux)

        if [ "$SM_OS" = "Darwin" ]; then
          DARWIN_MEMTOTAL=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
          DARWIN_PAGESIZE=$(sysctl -n hw.pagesize 2>/dev/null || echo 16384)
          DARWIN_BOOT_SEC=$(sysctl -n kern.boottime 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="sec"){gsub(/[^0-9]/,"",$(i+2)); print $(i+2); exit}}')
          [ -n "$DARWIN_BOOT_SEC" ] || DARWIN_BOOT_SEC=0
          DARWIN_THERM_TOOL=""
          if command -v smctemp >/dev/null 2>&1; then
            DARWIN_THERM_TOOL="smctemp"
          elif command -v osx-cpu-temp >/dev/null 2>&1; then
            DARWIN_THERM_TOOL="osx-cpu-temp"
          fi

          printf '%s\\n' '\(staticBeginMarker)'
          printf '%s\\n' '\(CollectorFrameMarkers.hostname)'
          scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null || hostname 2>/dev/null || true

          printf '%s\\n' '\(CollectorFrameMarkers.osRelease)'
          SW_NAME=$(sw_vers -productName 2>/dev/null || echo "macOS")
          SW_VER=$(sw_vers -productVersion 2>/dev/null || true)
          printf 'NAME="%s"\\n' "$SW_NAME"
          printf 'VERSION_ID="%s"\\n' "$SW_VER"

          printf '%s\\n' '\(CollectorFrameMarkers.uname)'
          printf 'Darwin %s\\n' "$(uname -r 2>/dev/null || true)"
          uname -m 2>/dev/null || true

          printf '%s\\n' '\(CollectorFrameMarkers.cpuInfo)'
          CPU_MODEL=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || sysctl -n hw.model 2>/dev/null || echo "Apple Silicon")
          CPU_PHYSICAL=$(sysctl -n hw.physicalcpu 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1)
          CPU_LOGICAL=$(sysctl -n hw.logicalcpu 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo "$CPU_PHYSICAL")
          printf 'model_name=%s\\n' "$CPU_MODEL"
          printf 'physical_cores=%s\\n' "$CPU_PHYSICAL"
          printf 'logical_cores=%s\\n' "$CPU_LOGICAL"

          printf '%s\\n' '\(CollectorFrameMarkers.ips)'
          ifconfig 2>/dev/null | awk '
            /^[a-zA-Z0-9._-]+:/ {
              iface = $1; sub(/:$/, "", iface)
              virt = (iface ~ /^(lo|utun|awdl|llw|anpi|ap[0-9]|bridge|gif|stf|XHC|ipsec|feth|vmenet|nan)/)
              next
            }
            !virt && ($1 == "inet" || $1 == "inet6") {
              ip = $2; sub(/%.*$/, "", ip)
              if (ip !~ /^(127\\.|169\\.254\\.|fe80:|::1$)/) print ip
            }
          ' || true

          printf '%s\\n' '\(CollectorFrameMarkers.vnstatCheck)'
          printf '%s\\n' "$HAS_VNSTAT"
          printf '%s\\n' '\(CollectorFrameMarkers.containerRuntime)'
          printf '%s\\n' "$CONTAINER_RT"
          printf '%s\\n' '\(staticEndMarker)' || sm_cleanup

          DARWIN_FIRST_TICK=1
          while :; do
            if [ "$DARWIN_FIRST_TICK" = "1" ]; then
              IOSTAT_LINE=$(iostat -C -n 0 -c 1 2>/dev/null | tail -n 1)
              DARWIN_FIRST_TICK=0
            else
              IOSTAT_LINE=$(iostat -C -n 0 -c 2 -w "$INTERVAL" 2>/dev/null | tail -n 1)
            fi

            NOW_SEC=$(date +%s 2>/dev/null || echo 0)
            printf '%s\\n' '\(frameBeginMarker)' || sm_cleanup

            printf '%s\\n' '\(CollectorFrameMarkers.timestamp)'
            printf '%s000\\n' "$NOW_SEC"

            printf '%s\\n' '\(CollectorFrameMarkers.uptime)'
            if [ "$DARWIN_BOOT_SEC" -gt 0 ] && [ "$NOW_SEC" -ge "$DARWIN_BOOT_SEC" ]; then
              printf '%s\\n' "$((NOW_SEC - DARWIN_BOOT_SEC))"
            else
              printf '0\\n'
            fi

            printf '%s\\n' "$IOSTAT_LINE" | awk '
              NF >= 6 {
                printf "\(CollectorFrameMarkers.loadAvg)\\n%s %s %s\\n", $4, $5, $6
                printf "\(CollectorFrameMarkers.stat)\\ncpu_pct %s %s %s\\n", $1, $2, $3
              }
            '

            printf '%s\\n' '\(CollectorFrameMarkers.memInfo)'
            SWAP_RAW=$(sysctl -n vm.swapusage 2>/dev/null || true)
            vm_stat 2>/dev/null | awk -v total="$DARWIN_MEMTOTAL" -v psize="$DARWIN_PAGESIZE" -v swap="$SWAP_RAW" '
              function clean_num(s) { gsub(/[^0-9]/, "", s); return s + 0 }
              function parse_size(tok,    val, unit) {
                unit = substr(tok, length(tok), 1)
                val = tok + 0
                if (unit == "K" || unit == "k") return val * 1024
                if (unit == "M" || unit == "m") return val * 1048576
                if (unit == "G" || unit == "g") return val * 1073741824
                if (unit == "T" || unit == "t") return val * 1099511627776
                return val
              }
              /^Pages wired down:/ { wired = clean_num($NF); next }
              /^Pages purgeable:/ { purgeable = clean_num($NF); next }
              /^Anonymous pages:/ { anon = clean_num($NF); next }
              /^File-backed pages:/ { filebacked = clean_num($NF); next }
              /^Pages occupied by compressor:/ { comp = clean_num($NF); next }
              END {
                app = (anon > purgeable) ? (anon - purgeable) : 0
                used = (app + wired + comp) * psize
                if (used > total) used = total
                cached = (filebacked + purgeable) * psize
                if (cached > total - used) cached = total - used
                avail = total - used
                sw_total = 0; sw_free = 0
                n = split(swap, s, /[ \\t]+/)
                for (i = 1; i <= n; i++) {
                  if (s[i] == "total" && i + 2 <= n) sw_total = parse_size(s[i + 2])
                  else if (s[i] == "free" && i + 2 <= n) sw_free = parse_size(s[i + 2])
                }
                printf "MemTotal: %.0f B\\n", total
                printf "MemAvailable: %.0f B\\n", avail
                printf "Cached: %.0f B\\n", cached
                printf "Buffers: 0 B\\n"
                printf "SwapTotal: %.0f B\\n", sw_total
                printf "SwapFree: %.0f B\\n", sw_free
              }
            ' || true

            printf '%s\\n' '\(CollectorFrameMarkers.netDev)'
            netstat -ibn 2>/dev/null | awk '
              NR > 1 && $3 ~ /^<Link#/ && NF >= 10 {
                name = $1
                ibytes = $(NF - 4) + 0
                obytes = $(NF - 1) + 0
                inactive = (substr(name, length(name), 1) == "*")
                if (inactive && ibytes == 0 && obytes == 0) next
                sub(/\\*$/, "", name)
                if (!(name in seen)) {
                  seen[name] = 1
                  order[++cnt] = name
                }
                rx[name] += ibytes
                tx[name] += obytes
              }
              END {
                for (i = 1; i <= cnt; i++) {
                  k = order[i]
                  printf "%s: %.0f 0 0 0 0 0 0 0 %.0f 0 0 0 0 0 0 0\\n", k, rx[k], tx[k]
                }
              }
            ' || true

            printf '%s\\n' '\(CollectorFrameMarkers.diskStats)'
            ioreg -r -c IOBlockStorageDriver -d 1 2>/dev/null | awk '
              /"Statistics"/ {
                line = $0
                if (match(line, /"Bytes \\(Read\\)"=[0-9]+/)) {
                  s = substr(line, RSTART, RLENGTH)
                  sub(/.*=/, "", s)
                  rd += s + 0
                }
                if (match(line, /"Bytes \\(Write\\)"=[0-9]+/)) {
                  s = substr(line, RSTART, RLENGTH)
                  sub(/.*=/, "", s)
                  wr += s + 0
                }
              }
              END {
                printf "0 0 macdisk 0 0 %.0f 0 0 0 %.0f 0 0 0 0\\n", int(rd / 512), int(wr / 512)
              }
            ' || true

            if [ "$DF_ELAPSED" -ge 10 ]; then
              printf '%s\\n' '\(CollectorFrameMarkers.df)'
              (mount 2>/dev/null; printf '===DF_SPLIT===\\n'; df -P -k 2>/dev/null) | awk '
                $0 == "===DF_SPLIT===" { in_df = 1; print "Filesystem Type 1024-blocks Used Available Capacity Mounted on"; next }
                !in_df {
                  if (match($0, / on .* \\([^,)]+/)) {
                    seg = substr($0, RSTART + 4, RLENGTH - 4)
                    p = index(seg, " (")
                    if (p > 0) {
                      mp = substr(seg, 1, p - 1)
                      ft = substr(seg, p + 2)
                      fstype[mp] = ft
                    }
                  }
                  next
                }
                NR > 1 && NF >= 6 && $1 != "Filesystem" {
                  dev = $1; tot = $2 + 0; used = $3 + 0; avail = $4 + 0; cap = $5
                  mp = ""
                  for (i = 6; i <= NF; i++) mp = (i == 6 ? $i : mp " " $i)
                  if (mp == "/System/Volumes/Data") next
                  ft = (mp in fstype) ? fstype[mp] : "apfs"
                  if (mp == "/" && ft == "apfs" && tot >= avail) {
                    used = tot - avail
                  }
                  printf "%s %s %.0f %.0f %.0f %s %s\\n", dev, ft, tot, used, avail, cap, mp
                }
              ' || true
              DF_ELAPSED=0
            fi
            DF_ELAPSED=$((DF_ELAPSED + INTERVAL))

        \(darwinProcessBlock)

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

            printf '%s\\n' '\(CollectorFrameMarkers.gpu)'
            printf 'TIME_MS=%s000\\n' "$NOW_SEC"
            ioreg -r -c IOAccelerator -d 1 2>/dev/null | awk -v tab="$TAB" '
              function extract_num(line, key,    pat, s) {
                pat = "\\"" key "\\"=([0-9]+)"
                if (match(line, pat)) {
                  s = substr(line, RSTART, RLENGTH)
                  sub(/.*=/, "", s)
                  return s
                }
                return ""
              }
              function flush_gpu() {
                if (in_gpu && (model != "" || has_perf)) {
                  printf "DARWIN_GPU%s%d%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s\\n", tab, idx, tab, model, tab, dev_u, tab, ren_u, tab, til_u, tab, mem_inuse, tab, mem_alloc, tab, vram_used, tab, vram_free, tab, clk
                  idx++
                }
                model = ""; dev_u = ""; ren_u = ""; til_u = ""; mem_inuse = ""; mem_alloc = ""; vram_used = ""; vram_free = ""; clk = ""; has_perf = 0
              }
              /^\\+-o / { flush_gpu(); in_gpu = 1; next }
              /"model" = "/ {
                s = $0
                sub(/.*"model" = "/, "", s)
                sub(/".*/, "", s)
                model = s
                next
              }
              /"PerformanceStatistics" = \\{/ {
                has_perf = 1
                dev_u = extract_num($0, "Device Utilization %")
                if (dev_u == "") dev_u = extract_num($0, "GPU Activity\\\\(%\\\\)")
                ren_u = extract_num($0, "Renderer Utilization %")
                til_u = extract_num($0, "Tiler Utilization %")
                mem_inuse = extract_num($0, "In use system memory")
                mem_alloc = extract_num($0, "Alloc system memory")
                vram_used = extract_num($0, "vramUsedBytes")
                vram_free = extract_num($0, "vramFreeBytes")
                clk = extract_num($0, "Core Clock\\\\(MHz\\\\)")
                next
              }
              END { flush_gpu() }
            ' || true

            DARWIN_BAT_TEMP=$(ioreg -r -c AppleSmartBattery -d 1 2>/dev/null | awk '/"Temperature" = [0-9]+/{print $NF; exit}')
            if [ -n "$DARWIN_THERM_TOOL" ] || [ -n "$DARWIN_BAT_TEMP" ]; then
              printf '%s\\n' '\(CollectorFrameMarkers.thermal)'
              if [ "$DARWIN_THERM_TOOL" = "smctemp" ]; then
                D_CTEMP=$(smctemp -c 2>/dev/null | head -n 1)
                [ -n "$D_CTEMP" ] && printf 'DARWIN%sCPU%s%s\\n' "$TAB" "$TAB" "$D_CTEMP"
                D_GTEMP=$(smctemp -g 2>/dev/null | head -n 1)
                [ -n "$D_GTEMP" ] && printf 'DARWIN%sGPU%s%s\\n' "$TAB" "$TAB" "$D_GTEMP"
              elif [ "$DARWIN_THERM_TOOL" = "osx-cpu-temp" ]; then
                D_CTEMP=$(osx-cpu-temp 2>/dev/null | head -n 1)
                [ -n "$D_CTEMP" ] && printf 'DARWIN%sCPU%s%s\\n' "$TAB" "$TAB" "$D_CTEMP"
              fi
              if [ -n "$DARWIN_BAT_TEMP" ]; then
                printf 'DARWIN_BAT%s%s\\n' "$TAB" "$DARWIN_BAT_TEMP"
              fi
            fi

            printf '%s\\n' '\(frameEndMarker)' || sm_cleanup
          done
          sm_cleanup
        fi

        # Linux process sampling constants (zero-ps /proc delta collector)
        LINUX_PAGESIZE=$(getconf PAGESIZE 2>/dev/null || getconf PAGE_SIZE 2>/dev/null || echo 4096)
        case "$LINUX_PAGESIZE" in *[!0-9]*|"") LINUX_PAGESIZE=4096 ;; esac
        LINUX_CLK_TCK=$(getconf CLK_TCK 2>/dev/null || echo 100)
        case "$LINUX_CLK_TCK" in *[!0-9]*|"") LINUX_CLK_TCK=100 ;; esac
        LINUX_MEMTOTAL_KB=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)
        case "$LINUX_MEMTOTAL_KB" in *[!0-9]*|"") LINUX_MEMTOTAL_KB=0 ;; esac
        if [ "\(includeProcsFlag)" = "1" ]; then
          PROC_STATE_FILE=$(mktemp /tmp/sm_procs.XXXXXX 2>/dev/null || printf '/tmp/sm_procs.%s' "$$")
          if ! : > "$PROC_STATE_FILE" 2>/dev/null; then
            PROC_STATE_FILE=""
          fi
        fi

        # Static GPU discovery (Intel iGPU/dGPU, AMD APU/dGPU, NVIDIA dGPU; skips virtual VGA & SR-IOV host VFs)
        if command -v nvidia-smi >/dev/null 2>&1; then
          GPU_HAS_NVIDIA=1
        else
          GPU_HAS_NVIDIA=0
        fi
        if command -v lspci >/dev/null 2>&1; then
          HAS_LSPCI=1
        else
          HAS_LSPCI=0
        fi
        GPU_DRM_LIST=""
        for c in /sys/class/drm/card[0-9]*; do
          [ -d "$c/device" ] || continue
          case "$c" in *-*) continue ;; esac
          # Skip SR-IOV virtual functions on host when physical function is present
          if [ -L "$c/device/physfn" ]; then
            continue
          fi
          gv=$(cat "$c/device/vendor" 2>/dev/null | tr 'A-Z' 'a-z')
          gd=$(cat "$c/device/device" 2>/dev/null | tr 'A-Z' 'a-z')
          case "$gv" in
            ""|0x1af4|0x1234|0x15ad|0x1013|0x1b36|0x5333|0x102b|0x1414)
              continue
              ;;
          esac
          gcard=$(basename "$c")
          gslot=$(basename "$(readlink -f "$c/device" 2>/dev/null)" 2>/dev/null)
          gdrv=$(basename "$(readlink -f "$c/device/driver" 2>/dev/null)" 2>/dev/null)
          [ -n "$gslot" ] || gslot="$gcard"
          gvf=$(cat "$c/device/sriov_numvfs" 2>/dev/null || echo 0)
          gname=""
          if [ "$HAS_LSPCI" = "1" ] && [ -n "$gslot" ]; then
            gname=$(lspci -s "$gslot" 2>/dev/null | sed 's/^[^ ]* [^:]*: //' | tr '\\r\\n\\t' '   ')
          fi
          entry="${gslot}${TAB}${gcard}${TAB}${gv}${TAB}${gd}${TAB}${gdrv}${TAB}${gvf}${TAB}${gname}"
          if [ -z "$GPU_DRM_LIST" ]; then
            GPU_DRM_LIST="$entry"
          else
            GPU_DRM_LIST="${GPU_DRM_LIST}
        ${entry}"
          fi
          # Optional intel_gpu_top enrichment when installed & PMU is available (zero dependency when absent)
          if [ "$gv" = "0x8086" ] && [ -z "$IGT_SLOT" ] && command -v intel_gpu_top >/dev/null 2>&1; then
            if [ -d /sys/bus/event_source/devices/i915 ] || [ -d /sys/bus/event_source/devices/xe ]; then
              IGT_SLOT="$gslot"
            fi
          fi
        done

        sm_start_igt() {
          if [ -n "$IGT_PID" ]; then
            kill "$IGT_PID" 2>/dev/null || true
            IGT_PID=""
          fi
          if [ -n "$IGT_SLOT" ]; then
            if [ -z "$IGT_FILE" ]; then
              IGT_FILE=$(mktemp /tmp/sm_igt.XXXXXX 2>/dev/null || printf '/tmp/sm_igt.%s' "$$")
            fi
            : > "$IGT_FILE" 2>/dev/null || true
            IGT_MS=$((INTERVAL * 1000))
            [ "$IGT_MS" -lt 1000 ] && IGT_MS=1000
            IGT_MAX_SEC=$((INTERVAL * 320))
            [ "$IGT_MAX_SEC" -lt 600 ] && IGT_MAX_SEC=600
            if command -v timeout >/dev/null 2>&1; then
              timeout "$IGT_MAX_SEC" intel_gpu_top -d "pci:slot=${IGT_SLOT}" -c -s "$IGT_MS" -o "$IGT_FILE" >/dev/null 2>&1 &
            else
              intel_gpu_top -d "pci:slot=${IGT_SLOT}" -c -s "$IGT_MS" -o "$IGT_FILE" >/dev/null 2>&1 &
            fi
            IGT_PID=$!
            IGT_TICKS=0
          fi
        }
        if [ -n "$IGT_SLOT" ]; then
          sm_start_igt
        fi

        HAS_THERMAL=0
        for _t in /sys/class/hwmon/hwmon*/temp*_input /sys/class/thermal/thermal_zone*/temp; do
          if [ -r "$_t" ]; then
            HAS_THERMAL=1
            break
          fi
        done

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
          printf '%s\\n' '\(frameBeginMarker)' || sm_cleanup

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

        \(linuxProcessBlock)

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

          if [ -n "$GPU_DRM_LIST" ] || [ "$GPU_HAS_NVIDIA" = "1" ]; then
            printf '%s\\n' '\(CollectorFrameMarkers.gpu)'
            GPU_TIME_MS=$(date +%s%3N 2>/dev/null)
            case "$GPU_TIME_MS" in
              *[!0-9]*|"") GPU_TIME_MS=$(awk '{printf "%.0f", $1 * 1000}' /proc/uptime 2>/dev/null || echo 0) ;;
            esac
            printf 'TIME_MS=%s\\n' "$GPU_TIME_MS"

            NEED_FDINFO=0
            if [ -n "$GPU_DRM_LIST" ]; then
              printf '%s\\n' "$GPU_DRM_LIST" | while IFS="$TAB" read -r gslot gcard gv gd gdrv gvf gname; do
                [ -n "$gslot" ] || continue
                printf 'DEV%s%s%s%s%s%s%s%s%s%s%s%s%s%s\\n' "$TAB" "$gslot" "$TAB" "$gcard" "$TAB" "$gv" "$TAB" "$gd" "$TAB" "$gdrv" "$TAB" "$gvf" "$TAB" "$gname"
                cpath="/sys/class/drm/$gcard"
                if [ "$gv" = "0x8086" ]; then
                  g_act=$(cat "$cpath/gt_act_freq_mhz" "$cpath/gt/gt0/rps_act_freq_mhz" "$cpath/device/tile0/gt0/freq0/act_freq" 2>/dev/null | head -n 1)
                  g_cur=$(cat "$cpath/gt_cur_freq_mhz" "$cpath/gt/gt0/rps_cur_freq_mhz" "$cpath/device/tile0/gt0/freq0/cur_freq" 2>/dev/null | head -n 1)
                  g_max=$(cat "$cpath/gt_max_freq_mhz" "$cpath/gt/gt0/rps_max_freq_mhz" "$cpath/gt_RP0_freq_mhz" "$cpath/device/tile0/gt0/freq0/max_freq" 2>/dev/null | head -n 1)
                  g_rc6=$(cat "$cpath/gt/gt0/rc6_residency_ms" "$cpath/power/rc6_residency_ms" "$cpath/device/tile0/gt0/gtidle/idle_residency_ms" 2>/dev/null | head -n 1)
                  g_temp=$(cat "$cpath/device/hwmon"/hwmon*/temp1_input 2>/dev/null | head -n 1)
                  g_pwr=$(cat "$cpath/device/hwmon"/hwmon*/power1_average 2>/dev/null | head -n 1)
                  printf 'INTEL_SYSFS%s%s%s%s%s%s%s%s%s%s%s%s%s%s\\n' "$TAB" "$gslot" "$TAB" "$g_act" "$TAB" "$g_cur" "$TAB" "$g_max" "$TAB" "$g_rc6" "$TAB" "$g_temp" "$TAB" "$g_pwr"
                elif [ "$gv" = "0x1002" ]; then
                  a_busy=$(cat "$cpath/device/gpu_busy_percent" 2>/dev/null | head -n 1)
                  a_vu=$(cat "$cpath/device/mem_info_vram_used" 2>/dev/null | head -n 1)
                  a_vt=$(cat "$cpath/device/mem_info_vram_total" 2>/dev/null | head -n 1)
                  a_gu=$(cat "$cpath/device/mem_info_gtt_used" 2>/dev/null | head -n 1)
                  a_gt=$(cat "$cpath/device/mem_info_gtt_total" 2>/dev/null | head -n 1)
                  a_temp=$(cat "$cpath/device/hwmon"/hwmon*/temp1_input 2>/dev/null | head -n 1)
                  a_pwr=$(cat "$cpath/device/hwmon"/hwmon*/power1_average 2>/dev/null | head -n 1)
                  a_sclk=$(awk '/\\*/{gsub(/[^0-9]/,"",$2); print $2; exit}' "$cpath/device/pp_dpm_sclk" 2>/dev/null)
                  printf 'AMD_SYSFS%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s\\n' "$TAB" "$gslot" "$TAB" "$a_busy" "$TAB" "$a_vu" "$TAB" "$a_vt" "$TAB" "$a_gu" "$TAB" "$a_gt" "$TAB" "$a_temp" "$TAB" "$a_pwr" "$TAB" "$a_sclk"
                fi
              done

              IGT_GOT_ROW=0
              if [ -n "$IGT_SLOT" ] && [ -n "$IGT_FILE" ] && [ -s "$IGT_FILE" ]; then
                IGT_LINES=$(wc -l < "$IGT_FILE" 2>/dev/null || echo 0)
                if [ "$IGT_LINES" -ge 2 ]; then
                  IGT_HDR_LINE=$(head -n 1 "$IGT_FILE" 2>/dev/null)
                  IGT_ROW_LINE=$(tail -n 1 "$IGT_FILE" 2>/dev/null)
                  if [ -n "$IGT_HDR_LINE" ] && [ -n "$IGT_ROW_LINE" ]; then
                    printf 'IGT_HDR%s%s%s%s\\n' "$TAB" "$IGT_SLOT" "$TAB" "$IGT_HDR_LINE"
                    printf 'IGT_ROW%s%s%s%s\\n' "$TAB" "$IGT_SLOT" "$TAB" "$IGT_ROW_LINE"
                    IGT_GOT_ROW=1
                  fi
                fi
                IGT_TICKS=$((IGT_TICKS + 1))
                if [ "$IGT_TICKS" -ge 300 ]; then
                  sm_start_igt
                fi
              fi

              if [ "$IGT_GOT_ROW" = "0" ]; then
                NEED_FDINFO=1
              fi
            fi

            if [ "$NEED_FDINFO" = "1" ]; then
              DRM_FDINFOS=$(find /proc -maxdepth 3 -path '/proc/[0-9]*/fd/*' -lname '/dev/dri/*' 2>/dev/null | sed 's|/fd/|/fdinfo/|')
              if [ -n "$DRM_FDINFOS" ]; then
                for f in $DRM_FDINFOS; do
                  [ -r "$f" ] || continue
                  printf '===FD===\\n'
                  cat "$f" 2>/dev/null || true
                done | awk -v tab="$TAB" '
                  function to_bytes(val, unit,    u) {
                    u = tolower(unit)
                    if (u == "kib") return val * 1024
                    if (u == "mib") return val * 1048576
                    if (u == "gib") return val * 1073741824
                    if (u == "kb") return val * 1000
                    if (u == "mb") return val * 1000000
                    if (u == "gb") return val * 1000000000
                    return val
                  }
                  function flush_file(    key) {
                    if (pdev != "" && cid != "") {
                      key = pdev "|" cid
                      if (!(key in seen)) {
                        seen[key] = 1
                        printf "FDINFO%s%s%s%s%s%.0f%s%.0f%s%.0f%s%.0f%s%.0f%s%.0f\\n", tab, pdev, tab, cid, tab, r, tab, v, tab, ve, tab, cp, tab, cm, tab, mem
                      }
                    }
                  }
                  $0 == "===FD===" { flush_file(); pdev=""; cid=""; r=0; v=0; ve=0; cp=0; cm=0; mem=0; next }
                  /^drm-pdev:/ { pdev=$2; next }
                  /^drm-client-id:/ { cid=$2; next }
                  /^drm-engine-(render|rcs):/ { r += $2; next }
                  /^drm-engine-(video|vcs):/ { v += $2; next }
                  /^drm-engine-(video-enhance|vecs):/ { ve += $2; next }
                  /^drm-engine-(copy|bcs):/ { cp += $2; next }
                  /^drm-engine-(compute|ccs):/ { cm += $2; next }
                  /^drm-resident-(system|local|memory|vram)/ { mem += to_bytes($2, $3); next }
                  END { flush_file() }
                ' 2>/dev/null || true
              fi
            fi

            if [ "$GPU_HAS_NVIDIA" = "1" ]; then
              nvidia-smi --query-gpu=index,pci.bus_id,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,clocks.gr,clocks.max.gr --format=csv,noheader,nounits 2>/dev/null | awk -v tab="$TAB" -F',' '
                NF >= 10 {
                  for (i = 1; i <= 10; i++) gsub(/^[ \\t]+|[ \\t]+$/, "", $i)
                  printf "NVIDIA%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s\\n", tab, $1, tab, $2, tab, $3, tab, $4, tab, $5, tab, $6, tab, $7, tab, $8, tab, $9, tab, $10
                }
              ' || true
            fi
          fi

          if [ "$HAS_THERMAL" = "1" ]; then
            printf '%s\\n' '\(CollectorFrameMarkers.thermal)'
            for h in /sys/class/hwmon/hwmon*; do
              [ -d "$h" ] || continue
              hname=$(cat "$h/name" 2>/dev/null | tr '\\r\\n\\t' '   ')
              for ti in "$h"/temp*_input; do
                [ -r "$ti" ] || continue
                tval=$(cat "$ti" 2>/dev/null)
                [ -n "$tval" ] || continue
                tbase=${ti%_input}
                tlab=$(cat "${tbase}_label" 2>/dev/null | tr '\\r\\n\\t' '   ')
                tcrit=$(cat "${tbase}_crit" 2>/dev/null)
                printf 'HWMON%s%s%s%s%s%s%s%s\\n' "$TAB" "$hname" "$TAB" "$tlab" "$TAB" "$tval" "$TAB" "$tcrit"
              done
            done
            for tz in /sys/class/thermal/thermal_zone*; do
              [ -r "$tz/temp" ] || continue
              tztype=$(cat "$tz/type" 2>/dev/null | tr '\\r\\n\\t' '   ')
              tzval=$(cat "$tz/temp" 2>/dev/null)
              [ -n "$tzval" ] || continue
              printf 'TZ%s%s%s%s\\n' "$TAB" "$tztype" "$TAB" "$tzval"
            done
          fi

          printf '%s\\n' '\(frameEndMarker)' || sm_cleanup
          sleep "$INTERVAL" || sm_cleanup
        done
        sm_cleanup
        """
    }
}
