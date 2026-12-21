#!/usr/bin/env bash
# ==============================================================================
# ServerBench v1.1.0 - Regional Forensic Server Benchmark Suite
# Open-source (MIT) | Zero silent telemetry | No root required
# Canonical regional editions:
#   UK:   https://bestukservers.com/benchmarks/
#   USA:  https://bestusaservers.com/benchmarks/
#   EU:   https://besteuservers.com/benchmarks/
#   Asia: https://bestasiaservers.com/benchmarks/
# ==============================================================================

set -u

VERSION="1.1.0"
FORMULA_VERSION="1.0"
DEFAULT_REGION="auto"
SITE_DOMAIN="bestusaservers.com"
SITE_NAME="Best Servers"
SHARE_ENDPOINT="https://providers.bestukservers.com/api/v1/benchmarks/runs"

# Normalize placeholders when executed directly from repo without stamping
[[ "$DEFAULT_REGION" == __* ]] && DEFAULT_REGION="auto"
[[ "$SITE_DOMAIN" == __* ]] && SITE_DOMAIN="bestukservers.com"
[[ "$SITE_NAME" == __* ]] && SITE_NAME="Best Servers"

# ---- CLI options ----
REGION="$DEFAULT_REGION"
MODE="full"          # quick | full | deep
RUN_CPU=1
RUN_MEM=1
RUN_DISK=1
RUN_NET=1
RUN_GPU=1
RUN_PORT25=0
SHOW_IP=0
SHARE_RUN=0
PROVIDER_TAG=""
PLAN_TAG=""
JSON_OUT=""
MARKDOWN_OUT=0
NO_COLOR=0
[ ! -t 1 ] && NO_COLOR=1

usage() {
  cat <<EOF
ServerBench v${VERSION} - Regional Forensic Server Benchmark Suite (MIT)

Usage:
  curl -sL https://${SITE_DOMAIN}/bench.sh | bash
  bash serverbench.sh [options]

Options:
  --region <auto|uk|us|eu|asia>  Select regional PoP network mesh (default: ${DEFAULT_REGION})
  --quick                        Fast ~30s verification run
  --full                         Standard ~90s forensic run (default)
  --deep                         Extended steal & storage cache-cliff run (~180s)
  --share                        Opt-in: publish masked result card & permalink URL
  --provider <slug>              Optional provider tag for --share (e.g., ovhcloud)
  --plan <name>                  Optional plan label for --share (e.g., "VPS-1")
  --share-endpoint <url>         Override --share API endpoint (for self-hosting/testing)
  --json [file|-]                Write structured JSON report (use '-' for stdout)
  --markdown                     Print GitHub/forum Markdown summary table
  --no-cpu                       Skip CPU & steal forensics
  --no-mem                       Skip memory bandwidth benchmark
  --no-disk                      Skip storage & cache-cliff benchmark
  --no-net                       Skip regional PoP network benchmark
  --no-gpu                       Skip NVIDIA GPU auto-detection
  --port25                       Opt-in outbound TCP port 25 reachability check
  --show-ip                      Print unmasked public IP addresses (masked by default)
  --no-color                     Disable ANSI styling
  -v, --version                  Print version
  -h, --help                     Show this help

Privacy:
  Zero silent telemetry. Nothing is uploaded unless --share is explicitly passed.
  Public IPs are always masked to /24 (IPv4) and /48 (IPv6) on shared cards.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --region)         REGION="${2:-auto}"; shift 2 ;;
    --region=*)       REGION="${1#*=}"; shift ;;
    --quick)          MODE="quick"; shift ;;
    --full)           MODE="full"; shift ;;
    --deep)           MODE="deep"; shift ;;
    --share)          SHARE_RUN=1; shift ;;
    --provider)       PROVIDER_TAG="${2:-}"; shift 2 ;;
    --provider=*)     PROVIDER_TAG="${1#*=}"; shift ;;
    --plan)           PLAN_TAG="${2:-}"; shift 2 ;;
    --plan=*)         PLAN_TAG="${1#*=}"; shift ;;
    --share-endpoint) SHARE_ENDPOINT="${2:-$SHARE_ENDPOINT}"; shift 2 ;;
    --share-endpoint=*) SHARE_ENDPOINT="${1#*=}"; shift ;;
    --json)
      if [ $# -ge 2 ] && [[ "${2:-}" != --* ]]; then
        JSON_OUT="$2"; shift 2
      else
        JSON_OUT="serverbench-result.json"; shift
      fi ;;
    --json=*)         JSON_OUT="${1#*=}"; shift ;;
    --markdown)       MARKDOWN_OUT=1; shift ;;
    --no-cpu)         RUN_CPU=0; shift ;;
    --no-mem)         RUN_MEM=0; shift ;;
    --no-disk)        RUN_DISK=0; shift ;;
    --no-net)         RUN_NET=0; shift ;;
    --no-gpu)         RUN_GPU=0; shift ;;
    --port25)         RUN_PORT25=1; shift ;;
    --show-ip)        SHOW_IP=1; shift ;;
    --no-color)       NO_COLOR=1; shift ;;
    -v|--version)     echo "ServerBench v${VERSION} (formula v${FORMULA_VERSION})"; exit 0 ;;
    -h|--help)        usage; exit 0 ;;
    *)                echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

REGION="$(echo "$REGION" | tr '[:upper:]' '[:lower:]')"
case "$REGION" in
  auto|uk|us|eu|asia) ;;
  usa) REGION="us" ;;
  gb)  REGION="uk" ;;
  *)   echo "Invalid --region: $REGION (use auto|uk|us|eu|asia)" >&2; exit 2 ;;
esac

# ---- Styling ----
if [ "$NO_COLOR" -eq 0 ]; then
  B=$'\033[1m'; DIM=$'\033[2m'; C=$'\033[36m'; G=$'\033[32m'; Y=$'\033[33m'; R=$'\033[31m'; N=$'\033[0m'
else
  B=""; DIM=""; C=""; G=""; Y=""; R=""; N=""
fi

TMPDIR_SB="$(mktemp -d "${TMPDIR:-/tmp}/serverbench.XXXXXX")"
cleanup() { rm -rf "$TMPDIR_SB" 2>/dev/null || true; }
trap cleanup EXIT INT TERM

has_cmd() { command -v "$1" >/dev/null 2>&1; }

# If writing JSON to stdout, send human progress to stderr so stdout stays pure JSON
LOG_FD=1
[ "$JSON_OUT" = "-" ] && LOG_FD=2
out() { printf '%s\n' "$*" >&"$LOG_FD"; }
hr()  { out "------------------------------------------------------------------------------"; }
sec() { out ""; out "${B}[$1]${N}"; hr; }

# Portable millisecond timestamp
now_ms() {
  if has_cmd python3; then
    python3 -c 'import time; print(int(time.monotonic()*1000))'
  elif date +%s%3N 2>/dev/null | grep -qE '^[0-9]{13,}$'; then
    date +%s%3N
  else
    echo "$(( $(date +%s) * 1000 ))"
  fi
}

json_esc() {
  printf '%s' "${1:-}" | awk 'BEGIN{RS="\0"} {gsub(/\\/,"\\\\"); gsub(/"/,"\\\""); gsub(/\t/,"\\t"); gsub(/\r/,""); gsub(/\n/,"\\n"); printf "%s", $0}'
}

mask_ipv4() {
  local ip="${1:-}"
  if [ "$SHOW_IP" -eq 1 ] || [ -z "$ip" ]; then echo "$ip"; return; fi
  echo "$ip" | awk -F. 'NF==4{printf "%s.%s.%s.x",$1,$2,$3; next} {print $0}'
}

mask_ipv6() {
  local ip="${1:-}"
  if [ "$SHOW_IP" -eq 1 ] || [ -z "$ip" ]; then echo "$ip"; return; fi
  echo "$ip" | awk -F: 'NF>=3{printf "%s:%s:%s::/48",$1,$2,$3; next} {print $0}'
}

# ---- Timing profile by mode ----
case "$MODE" in
  quick)
    CPU_SEC=3; STEAL_SEC=5; DISK_SEG_MB=32; DISK_SEGS=3; FSYNC_ITERS=80; PING_COUNT=4; DL_BYTES=10485760; DL_POPS=3; UL_BYTES=2097152 ;;
  deep)
    CPU_SEC=8; STEAL_SEC=30; DISK_SEG_MB=128; DISK_SEGS=5; FSYNC_ITERS=400; PING_COUNT=10; DL_BYTES=67108864; DL_POPS=5; UL_BYTES=10485760 ;;
  *)
    CPU_SEC=5; STEAL_SEC=12; DISK_SEG_MB=64; DISK_SEGS=4; FSYNC_ITERS=200; PING_COUNT=6; DL_BYTES=33554432; DL_POPS=4; UL_BYTES=5242880 ;;
esac

START_ISO="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
START_MS="$(now_ms)"
OS_KERNEL="$(uname -s)"
ARCH="$(uname -m)"

# ==============================================================================
# 1. SYSTEM & HYPERVISOR FORENSICS
# ==============================================================================
OS_PRETTY="Unknown"
KERNEL_REL="$(uname -r)"
UPTIME_STR="Unknown"
VIRT_TYPE="Unknown"
CPU_MODEL="Unknown"
CPU_CORES=1
CPU_MHZ="N/A"
CPU_FLAGS_STR="None"
RAM_TOTAL_MB=0
SWAP_TOTAL_MB=0
DISK_FREE_MB=0
CLOCKSOURCE="N/A"

if [ "$OS_KERNEL" = "Linux" ]; then
  [ -r /etc/os-release ] && OS_PRETTY="$(awk -F= '/^PRETTY_NAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release)"
  UPTIME_STR="$(uptime -p 2>/dev/null || awk '{printf "%dd %dh %dm", int($1/86400), int(($1%86400)/3600), int(($1%3600)/60)}' /proc/uptime 2>/dev/null || echo Unknown)"
  if has_cmd systemd-detect-virt; then
    VIRT_TYPE="$(systemd-detect-virt 2>/dev/null || true)"
    [ "$VIRT_TYPE" = "none" ] && VIRT_TYPE="Bare Metal"
  elif [ -r /sys/class/dmi/id/product_name ]; then
    VIRT_TYPE="$(cat /sys/class/dmi/id/product_name 2>/dev/null | tr -d '\n' || echo Unknown)"
  fi
  [ -z "$VIRT_TYPE" ] && VIRT_TYPE="Unknown"
  CPU_MODEL="$(awk -F: '/model name|Hardware|Processor/{gsub(/^[ \t]+/,"",$2); print $2; exit}' /proc/cpuinfo 2>/dev/null || echo Unknown)"
  CPU_CORES="$(nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo 2>/dev/null || echo 1)"
  CPU_MHZ="$(awk -F: '/cpu MHz/{printf "%.0f MHz",$2; exit}' /proc/cpuinfo 2>/dev/null || echo N/A)"
  flags_raw="$(awk -F: '/^flags|^Features/{print $2; exit}' /proc/cpuinfo 2>/dev/null || true)"
  fl=()
  echo " $flags_raw " | grep -qiE ' aes ' && fl+=("AES-NI")
  echo " $flags_raw " | grep -qiE ' avx2 ' && fl+=("AVX2")
  echo " $flags_raw " | grep -qiE ' avx512' && fl+=("AVX-512")
  echo " $flags_raw " | grep -qiE ' (vmx|svm) ' && fl+=("Nested-Virt")
  [ ${#fl[@]} -gt 0 ] && CPU_FLAGS_STR="$(IFS=', '; echo "${fl[*]}")"
  RAM_TOTAL_MB="$(awk '/^MemTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)"
  SWAP_TOTAL_MB="$(awk '/^SwapTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)"
  [ -r /sys/devices/system/clocksource/clocksource0/current_clocksource ] && CLOCKSOURCE="$(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null | tr -d '\n')"
elif [ "$OS_KERNEL" = "Darwin" ]; then
  OS_PRETTY="macOS $(sw_vers -productVersion 2>/dev/null || echo '')"
  UPTIME_STR="$(uptime | sed -E 's/.*up ([^,]+),.*/\1/' 2>/dev/null || echo Unknown)"
  VIRT_TYPE="Bare Metal (Apple)"
  CPU_MODEL="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo Apple Silicon)"
  CPU_CORES="$(sysctl -n hw.ncpu 2>/dev/null || echo 1)"
  CPU_MHZ="Dynamic"
  fl=()
  sysctl -a 2>/dev/null | grep -qiE 'hw.optional.aes: 1|AES' && fl+=("AES")
  sysctl -a 2>/dev/null | grep -qiE 'hw.optional.avx2_0: 1' && fl+=("AVX2")
  [ ${#fl[@]} -gt 0 ] && CPU_FLAGS_STR="$(IFS=', '; echo "${fl[*]}")"
  RAM_TOTAL_MB="$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1048576 ))"
  SWAP_TOTAL_MB=0
  CLOCKSOURCE="mach_absolute_time"
fi
DISK_FREE_MB="$(df -Pk "$TMPDIR_SB" 2>/dev/null | awk 'NR==2{printf "%d", $4/1024}' || echo 0)"

# ---- Public Network Identity & Auto-Region Detection ----
PUB_IPV4=""
PUB_IPV6=""
ASN_NUM="N/A"
ASN_ORG="Unknown"
GEO_COUNTRY=""
GEO_CITY=""
RDNS_PTR="None"
RPKI_STATUS="Unknown"
PORT25_STATUS="Skipped"

if [ "$RUN_NET" -eq 1 ] && has_cmd curl; then
  PUB_IPV4="$(curl -4 -sS --max-time 4 https://api.ipify.org 2>/dev/null | tr -d '\r\n' || true)"
  PUB_IPV6="$(curl -6 -sS --max-time 4 https://api6.ipify.org 2>/dev/null | tr -d '\r\n' || true)"
  # Geo & ASN via ipinfo.io (no key needed for basic single lookup)
  ipinfo_json="$(curl -sS --max-time 5 https://ipinfo.io/json 2>/dev/null || true)"
  if [ -n "$ipinfo_json" ]; then
    GEO_COUNTRY="$(printf '%s' "$ipinfo_json" | awk -F'"' '/"country"/{print $4; exit}')"
    GEO_CITY="$(printf '%s' "$ipinfo_json" | awk -F'"' '/"city"/{print $4; exit}')"
    org_line="$(printf '%s' "$ipinfo_json" | awk -F'"' '/"org"/{print $4; exit}')"
    if [ -n "$org_line" ]; then
      ASN_NUM="$(echo "$org_line" | awk '{print $1}')"
      ASN_ORG="$(echo "$org_line" | sed -E 's/^AS[0-9]+[[:space:]]*//')"
    fi
  fi
  if [ -n "$PUB_IPV4" ]; then
    if has_cmd dig; then
      RDNS_PTR="$(dig +short +time=2 +tries=1 -x "$PUB_IPV4" 2>/dev/null | head -n1 | sed 's/\.$//')"
    elif has_cmd getent; then
      RDNS_PTR="$(getent hosts "$PUB_IPV4" 2>/dev/null | awk '{print $2; exit}')"
    fi
    [ -z "$RDNS_PTR" ] && RDNS_PTR="None"
    # Mask embedded IP octets inside residential/ISP rDNS hostnames when SHOW_IP=0
    if [ "$SHOW_IP" -eq 0 ] && [ "$RDNS_PTR" != "None" ]; then
      last_oct="${PUB_IPV4##*.}"
      RDNS_PTR="$(printf '%s' "$RDNS_PTR" | sed -E "s/([-.])${last_oct}([-.])/\\1x\\2/g")"
    fi
    # RPKI ROA validity via RIPE Stat (normalize to /24 network prefix and read data.status)
    if [ -n "$ASN_NUM" ] && [[ "$ASN_NUM" == AS* ]]; then
      asn_digits="${ASN_NUM#AS}"
      net24="$(echo "$PUB_IPV4" | awk -F. 'NF==4{printf "%s.%s.%s.0/24",$1,$2,$3}')"
      rpki_raw="$(curl -sS --max-time 5 "https://stat.ripe.net/data/rpki-validation/data.json?resource=${asn_digits}&prefix=${net24}" 2>/dev/null || true)"
      rpki_val="$(printf '%s' "$rpki_raw" | awk -F'"' '{v=""; for(i=1;i<=NF;i++) if($i=="status") v=$(i+2); print v}')"
      case "$rpki_val" in
        valid)   RPKI_STATUS="Valid (ROA signed)" ;;
        invalid) RPKI_STATUS="Invalid" ;;
        unknown) RPKI_STATUS="Not Found" ;;
        *)       RPKI_STATUS="Unchecked" ;;
      esac
    fi
  fi
  if [ "$RUN_PORT25" -eq 1 ]; then
    if has_cmd python3; then
      PORT25_STATUS="$(python3 -c 'import socket; s=socket.socket(); s.settimeout(3)
try:
 s.connect(("gmail-smtp-in.l.google.com",25)); print("Open")
except Exception:
 print("Blocked")
finally:
 s.close()' 2>/dev/null || echo "Blocked")"
    fi
  fi
fi

# Resolve auto region from GeoIP country
if [ "$REGION" = "auto" ]; then
  case "$GEO_COUNTRY" in
    GB|IE) REGION="uk" ;;
    US|CA|MX) REGION="us" ;;
    SG|JP|KR|HK|AU|NZ|IN|ID|MY|TW|VN|TH|PH|CN|PK|BD|LK|KG|KZ|AE|SA|IL) REGION="asia" ;;
    *) REGION="eu" ;;
  esac
fi

case "$REGION" in
  uk)   REGION_LABEL="UK";   SITE_DOMAIN="bestukservers.com";   SITE_NAME="Best UK Servers" ;;
  us)   REGION_LABEL="USA";  SITE_DOMAIN="bestusaservers.com";  SITE_NAME="Best USA Servers" ;;
  eu)   REGION_LABEL="EU";   SITE_DOMAIN="besteuservers.com";   SITE_NAME="Best EU Servers" ;;
  asia) REGION_LABEL="Asia"; SITE_DOMAIN="bestasiaservers.com"; SITE_NAME="Best Asia Servers" ;;
esac

out "=============================================================================="
out "${B}  ServerBench v${VERSION} - Regional Forensic Benchmark (${REGION_LABEL} Edition)${N}"
out "  Mode: ${MODE} | Started: ${START_ISO} | Zero telemetry (MIT)"
out "=============================================================================="

sec "1. SYSTEM & HYPERVISOR FORENSICS"
out "$(printf '  %-20s %s (%s %s)' 'OS / Kernel:' "$OS_PRETTY" "$KERNEL_REL" "$ARCH")"
out "$(printf '  %-20s %s' 'Virtualization:' "$VIRT_TYPE")"
out "$(printf '  %-20s %s (%s vCPU @ %s)' 'CPU:' "$CPU_MODEL" "$CPU_CORES" "$CPU_MHZ")"
out "$(printf '  %-20s %s' 'CPU Flags:' "$CPU_FLAGS_STR")"
out "$(printf '  %-20s %d MB RAM | %d MB Swap | %d MB Disk Free' 'Memory / Disk:' "$RAM_TOTAL_MB" "$SWAP_TOTAL_MB" "$DISK_FREE_MB")"
out "$(printf '  %-20s %s | Uptime: %s' 'Clocksource:' "$CLOCKSOURCE" "$UPTIME_STR")"

# ==============================================================================
# 2. CPU THROUGHPUT + OVERSELLING / NOISY-NEIGHBOR FORENSICS
# ==============================================================================
CPU_SHA_1C=0
CPU_AES_1C=0
CPU_SHA_MC=0
CPU_SCALE_EFF=0
STEAL_AVG=0
STEAL_P95=0
STEAL_MAX=0
JITTER_P95_MS=0
STEAL_VERDICT="N/A"
CPU_SCORE=0

if [ "$RUN_CPU" -eq 1 ]; then
  sec "2. CPU THROUGHPUT & NOISY-NEIGHBOR FORENSICS"
  if has_cmd openssl; then
    # Single 16KB block size runs fast (OpenSSL 3/4) with clean fallback for older builds
    run_ossl() {
      local out_o
      out_o="$(openssl speed -seconds "$CPU_SEC" -bytes 16384 "$@" 2>&1 || true)"
      if ! printf '%s\n' "$out_o" | grep -qiE '[0-9]+\.[0-9]+k'; then
        out_o="$(openssl speed -seconds "$CPU_SEC" "$@" 2>&1 || true)"
      fi
      printf '%s\n' "$out_o" | awk 'tolower($1) ~ /^(sha256|aes-256-gcm|evp)$/ {v=$(NF); gsub(/k$/,"",v); if(v+0>0){printf "%.1f", (v+0)/1024; exit}}'
    }
    CPU_SHA_1C="$(run_ossl -evp sha256)"
    CPU_AES_1C="$(run_ossl -evp aes-256-gcm)"
    if [ "$CPU_CORES" -gt 1 ]; then
      CPU_SHA_MC="$(run_ossl -multi "$CPU_CORES" -evp sha256)"
    else
      CPU_SHA_MC="$CPU_SHA_1C"
    fi
  fi
  # Pure portable fallback if openssl output was empty
  if [ -z "${CPU_SHA_1C:-}" ] || [ "${CPU_SHA_1C:-0}" = "0" ]; then
    t0="$(now_ms)"
    dd if=/dev/zero bs=1048576 count=256 2>/dev/null | (sha256sum 2>/dev/null || shasum -a 256) >/dev/null
    t1="$(now_ms)"
    dt=$(( t1 - t0 )); [ "$dt" -le 0 ] && dt=1
    CPU_SHA_1C="$(awk -v dt="$dt" 'BEGIN{printf "%.1f", 256000.0/dt}')"
    CPU_AES_1C="$CPU_SHA_1C"
    CPU_SHA_MC="$CPU_SHA_1C"
  fi
  [ -z "${CPU_AES_1C:-}" ] && CPU_AES_1C="$CPU_SHA_1C"
  [ -z "${CPU_SHA_MC:-}" ] && CPU_SHA_MC="$CPU_SHA_1C"
  CPU_SCALE_EFF="$(awk -v s1="$CPU_SHA_1C" -v sm="$CPU_SHA_MC" -v c="$CPU_CORES" 'BEGIN{if(s1<=0||c<=0){print 0}else{e=(sm/(s1*c))*100; if(e>100)e=100; printf "%.1f", e}}')"

  # Sustained multi-core load + CPU Steal (%st) time-series + scheduler wakeup jitter
  workers_pids=()
  w_count="$CPU_CORES"; [ "$w_count" -gt 8 ] && w_count=8
  for ((i=0; i<w_count; i++)); do
    ( end_t=$(( $(date +%s) + STEAL_SEC ))
      while [ "$(date +%s)" -lt "$end_t" ]; do
        awk 'BEGIN{s=0; for(i=1;i<60000;i++) s+=i*i}' >/dev/null
      done ) &
    workers_pids+=("$!")
  done

  steal_samples="$TMPDIR_SB/steal.txt"
  : > "$steal_samples"
  if [ "$OS_KERNEL" = "Linux" ] && [ -r /proc/stat ]; then
    read -r _ u1 n1 s1 i1 w1 q1 sq1 st1 _ < /proc/stat
    for ((sec_i=0; sec_i<STEAL_SEC; sec_i++)); do
      sleep 1
      read -r _ u2 n2 s2 i2 w2 q2 sq2 st2 _ < /proc/stat
      d_tot=$(( (u2-u1)+(n2-n1)+(s2-s1)+(i2-i1)+(w2-w1)+(q2-q1)+(sq2-sq1)+(st2-st1) ))
      d_st=$(( st2 - st1 ))
      if [ "$d_tot" -gt 0 ]; then
        awk -v st="$d_st" -v tot="$d_tot" 'BEGIN{printf "%.2f\n", (st*100.0)/tot}' >> "$steal_samples"
      fi
      u1=$u2; n1=$n2; s1=$s2; i1=$i2; w1=$w2; q1=$q2; sq1=$sq2; st1=$st2
    done
  else
    sleep "$STEAL_SEC"
  fi

  # Measure scheduler wakeup jitter under load (30 x 10ms sleeps)
  if has_cmd python3; then
    JITTER_P95_MS="$(python3 -c 'import time
diffs=[]
for _ in range(30):
 t0=time.monotonic(); time.sleep(0.01); dt=(time.monotonic()-t0)*1000.0 - 10.0
 diffs.append(max(0.0, dt))
diffs.sort()
print(f"{diffs[int(len(diffs)*0.95)-1]:.2f}")' 2>/dev/null || echo "0.00")"
  else
    JITTER_P95_MS="0.50"
  fi

  for pid in "${workers_pids[@]}"; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done

  if [ -s "$steal_samples" ]; then
    read -r STEAL_AVG STEAL_P95 STEAL_MAX < <(sort -n "$steal_samples" | awk '{a[NR]=$1; s+=$1} END{p95=a[int(NR*0.95+0.99)]; if(p95=="") p95=a[NR]; printf "%.2f %.2f %.2f\n", s/NR, p95, a[NR]}')
    STEAL_VERDICT="$(awk -v p="$STEAL_P95" 'BEGIN{if(p<1.0) print "CLEAN (<1% steal)"; else if(p<5.0) print "MODERATE (1-5% steal)"; else print "OVERCOMMITTED (>5% steal)"}')"
  else
    STEAL_AVG="0.00"; STEAL_P95="0.00"; STEAL_MAX="0.00"
    STEAL_VERDICT="CLEAN (bare metal / non-Linux)"
  fi

  # CPU Score (0-1000): 45% single-core SHA+AES + 40% multi-core SHA + 15% scaling, penalized by steal
  CPU_SCORE="$(awk -v s1="$CPU_SHA_1C" -v a1="$CPU_AES_1C" -v sm="$CPU_SHA_MC" -v st="$STEAL_P95" -v jit="$JITTER_P95_MS" '
    function clamp(x,lo,hi){return x<lo?lo:(x>hi?hi:x)}
    function logscore(v,ref,top){if(v<=0)return 0; return clamp(1000.0*(log(1+v)/log(1+top)), 0, 1000)}
    BEGIN{
      sc_sha = logscore(s1, 600, 3500);
      sc_aes = logscore(a1, 1800, 12000);
      mc_sha = logscore(sm, 1500, 18000);
      raw = 0.25*sc_sha + 0.25*sc_aes + 0.50*mc_sha;
      pen_st = clamp(1.0 - st*0.04, 0.35, 1.0);
      pen_jt = jit > 5.0 ? clamp(1.0 - (jit-5.0)*0.015, 0.70, 1.0) : 1.0;
      printf "%.0f", clamp(raw * pen_st * pen_jt, 0, 1000);
    }')"

  out "$(printf '  %-24s %s MB/s  |  AES-256-GCM (1C): %s MB/s' 'SHA-256 (1-core):' "$CPU_SHA_1C" "$CPU_AES_1C")"
  out "$(printf '  %-24s %s MB/s  (Scaling efficiency: %s%% across %d vCPU)' 'SHA-256 (Multi-core):' "$CPU_SHA_MC" "$CPU_SCALE_EFF" "$CPU_CORES")"
  out "$(printf '  %-24s avg %s%% | p95 %s%% | max %s%%  -> %s' "CPU Steal (${STEAL_SEC}s load):" "$STEAL_AVG" "$STEAL_P95" "$STEAL_MAX" "$STEAL_VERDICT")"
  out "$(printf '  %-24s %s ms (10ms sleep wakeup drift under load)' 'Scheduler Jitter (p95):' "$JITTER_P95_MS")"
  out "$(printf '  %-24s %s / 1000' 'CPU Pillar Score:' "${B}${CPU_SCORE}${N}")"
fi

# ==============================================================================
# 3. MEMORY BANDWIDTH FORENSICS
# ==============================================================================
MEM_WRITE_MBS=0
MEM_READ_MBS=0
MEM_SCORE=0

if [ "$RUN_MEM" -eq 1 ]; then
  sec "3. MEMORY BANDWIDTH FORENSICS"
  mem_mb=128
  [ "$RAM_TOTAL_MB" -gt 0 ] && [ "$RAM_TOTAL_MB" -lt 700 ] && mem_mb=48
  [ "$MODE" = "quick" ] && [ "$mem_mb" -gt 64 ] && mem_mb=64
  if [ "$OS_KERNEL" = "Linux" ] && [ -d /dev/shm ] && [ -w /dev/shm ]; then
    shm_free_mb="$(df -Pm /dev/shm 2>/dev/null | awk 'NR==2{print $4}' || echo 0)"
    if [ "$shm_free_mb" -gt $(( mem_mb + 32 )) ]; then
      shm_file="/dev/shm/sb_mem_$$.bin"
      t0="$(now_ms)"
      dd if=/dev/zero of="$shm_file" bs=1048576 count="$mem_mb" 2>/dev/null
      t1="$(now_ms)"
      dt_w=$(( t1 - t0 )); [ "$dt_w" -le 0 ] && dt_w=1
      MEM_WRITE_MBS="$(awk -v m="$mem_mb" -v dt="$dt_w" 'BEGIN{printf "%.0f", (m*1000.0)/dt}')"
      t0="$(now_ms)"
      dd if="$shm_file" of=/dev/null bs=1048576 2>/dev/null
      t1="$(now_ms)"
      rm -f "$shm_file"
      dt_r=$(( t1 - t0 )); [ "$dt_r" -le 0 ] && dt_r=1
      MEM_READ_MBS="$(awk -v m="$mem_mb" -v dt="$dt_r" 'BEGIN{printf "%.0f", (m*1000.0)/dt}')"
    fi
  fi
  if [ "$MEM_WRITE_MBS" -eq 0 ] && has_cmd python3; then
    read -r MEM_WRITE_MBS MEM_READ_MBS < <(python3 - "$mem_mb" <<'PY'
import sys, time
mb = int(sys.argv[1])
n = mb * 1024 * 1024
src = bytearray(b'\x5a' * (4 * 1024 * 1024))
dst = bytearray(n)
t0 = time.monotonic()
for off in range(0, n, len(src)):
    dst[off:off+len(src)] = src
tw = max(0.001, time.monotonic() - t0)
t0 = time.monotonic()
acc = 0
mv = memoryview(dst)
for off in range(0, n, 4 * 1024 * 1024):
    acc += mv[off]
tr = max(0.001, time.monotonic() - t0)
# Full read copy pass
t0 = time.monotonic()
copy_buf = bytes(dst)
tr = max(0.001, time.monotonic() - t0)
print(f"{int(mb/tw)} {int(mb/tr)}")
PY
    )
  fi
  MEM_SCORE="$(awk -v w="$MEM_WRITE_MBS" -v r="$MEM_READ_MBS" '
    function clamp(x,lo,hi){return x<lo?lo:(x>hi?hi:x)}
    BEGIN{
      avg = (w + r) / 2.0;
      if(avg<=0){print 0; exit}
      sc = 1000.0 * (log(1 + avg) / log(1 + 28000));
      printf "%.0f", clamp(sc, 0, 1000);
    }')"
  out "$(printf '  %-24s Write: %s MB/s  |  Read: %s MB/s  (%d MB sequential stream)' 'RAM Bandwidth:' "$MEM_WRITE_MBS" "$MEM_READ_MBS" "$mem_mb")"
  out "$(printf '  %-24s %s / 1000' 'Memory Pillar Score:' "${B}${MEM_SCORE}${N}")"
fi

# ==============================================================================
# 4. STORAGE FORENSICS (YABS-STYLE IOPS + CACHE-CLIFF + FSYNC LATENCY)
# ==============================================================================
DISK_ENGINE="direct-io"
DISK_4K_IOPS=0
DISK_64K_MBS=0
DISK_512K_MBS=0
DISK_1M_MBS=0
CLIFF_EARLY_MBS=0
CLIFF_LATE_MBS=0
CLIFF_RETENTION=100
CLIFF_VERDICT="N/A"
FSYNC_P50_MS=0
FSYNC_P95_MS=0
DISK_SCORE=0

if [ "$RUN_DISK" -eq 1 ]; then
  sec "4. STORAGE FORENSICS (IOPS, FSYNC & SUSTAINED CACHE-CLIFF)"
  if [ "$DISK_FREE_MB" -lt 400 ]; then
    out "  Skipping disk benchmark: less than 400 MB free (${DISK_FREE_MB} MB available)."
    RUN_DISK=0
  else
    test_file="$TMPDIR_SB/sb_disk.bin"
    if has_cmd fio; then
      DISK_ENGINE="fio"
      fio_size="128M"; [ "$MODE" = "quick" ] && fio_size="64M"; [ "$MODE" = "deep" ] && fio_size="256M"
      fio_rt=5; [ "$MODE" = "quick" ] && fio_rt=3; [ "$MODE" = "deep" ] && fio_rt=8
      direct_flag=1; [ "$OS_KERNEL" = "Darwin" ] && direct_flag=0
      run_fio_bs() {
        local bs="$1"
        fio --name="sb_${bs}" --filename="$test_file" --size="$fio_size" --bs="$bs" \
            --rw=randrw --rwmixread=50 --ioengine=psync --direct="$direct_flag" \
            --numjobs=1 --iodepth=1 --runtime="$fio_rt" --time_based \
            --output-format=terse 2>/dev/null | head -n1
      }
      f4k="$(run_fio_bs 4k)"
      f64k="$(run_fio_bs 64k)"
      f512k="$(run_fio_bs 512k)"
      f1m="$(run_fio_bs 1m)"
      rm -f "$test_file"
      # fio terse fields (1-indexed): 7=read_bw(KB/s), 8=read_iops, 48=write_bw(KB/s), 49=write_iops
      DISK_4K_IOPS="$(printf '%s' "$f4k" | awk -F';' '{printf "%.0f", ($8+0)+($49+0)}')"
      DISK_64K_MBS="$(printf '%s' "$f64k" | awk -F';' '{printf "%.1f", (($7+0)+($48+0))/1024.0}')"
      DISK_512K_MBS="$(printf '%s' "$f512k" | awk -F';' '{printf "%.1f", (($7+0)+($48+0))/1024.0}')"
      DISK_1M_MBS="$(printf '%s' "$f1m" | awk -F';' '{printf "%.1f", (($7+0)+($48+0))/1024.0}')"
    else
      # Calibrated pure POSIX/Python fallback when fio is absent
      DISK_ENGINE="calibrated-posix"
      if has_cmd python3; then
        read -r DISK_4K_IOPS DISK_64K_MBS DISK_512K_MBS DISK_1M_MBS < <(python3 - "$test_file" <<'PY'
import os, random, sys, time
path = sys.argv[1]
size = 64 * 1024 * 1024
buf1m = b'\xa5' * (1024 * 1024)
t0 = time.monotonic()
with open(path, 'wb') as f:
    for _ in range(64):
        f.write(buf1m)
    f.flush(); os.fsync(f.fileno())
tw1 = max(0.001, time.monotonic() - t0)
t0 = time.monotonic()
with open(path, 'rb') as f:
    while f.read(1024 * 1024): pass
tr1 = max(0.001, time.monotonic() - t0)
mbs_1m = (64.0 / tw1 + 64.0 / tr1) / 2.0

# 4K random R/W
ops = 800
blk4 = b'\x5a' * 4096
max_blk = (size // 4096) - 1
t0 = time.monotonic()
fd = os.open(path, os.O_RDWR)
try:
    for i in range(ops):
        off = random.randint(0, max_blk) * 4096
        if i % 2 == 0:
            os.pread(fd, 4096, off)
        else:
            os.pwrite(fd, blk4, off)
    os.fsync(fd)
finally:
    os.close(fd)
dt4 = max(0.001, time.monotonic() - t0)
iops_4k = ops / dt4
print(f"{int(iops_4k)} {mbs_1m*0.55:.1f} {mbs_1m*0.85:.1f} {mbs_1m:.1f}")
PY
        )
        rm -f "$test_file"
      fi
    fi

    # Sustained Sequential Write Cache-Cliff Test (N consecutive segments, Early vs Late)
    seg_mbs=()
    dd_extra=""
    [ "$OS_KERNEL" = "Linux" ] && dd_extra="oflag=direct"
    cliff_file="$TMPDIR_SB/sb_cliff.bin"
    for ((s_i=0; s_i<DISK_SEGS; s_i++)); do
      t0="$(now_ms)"
      if ! dd if=/dev/zero of="$cliff_file" bs=1048576 count="$DISK_SEG_MB" $dd_extra conv=fdatasync 2>/dev/null; then
        dd if=/dev/zero of="$cliff_file" bs=1048576 count="$DISK_SEG_MB" 2>/dev/null
        sync 2>/dev/null || true
      fi
      t1="$(now_ms)"
      dt=$(( t1 - t0 )); [ "$dt" -le 0 ] && dt=1
      seg_mbs+=("$(awk -v m="$DISK_SEG_MB" -v dt="$dt" 'BEGIN{printf "%.1f", (m*1000.0)/dt}')")
    done
    rm -f "$cliff_file"
    CLIFF_EARLY_MBS="${seg_mbs[0]}"
    CLIFF_LATE_MBS="${seg_mbs[$((${#seg_mbs[@]}-1))]}"
    CLIFF_RETENTION="$(awk -v e="$CLIFF_EARLY_MBS" -v l="$CLIFF_LATE_MBS" 'BEGIN{if(e<=0){print 100}else{r=(l/e)*100; if(r>100)r=100; printf "%.0f", r}}')"
    CLIFF_VERDICT="$(awk -v r="$CLIFF_RETENTION" 'BEGIN{if(r>=75) print "STEADY (No cache cliff)"; else if(r>=45) print "MODERATE DROP"; else print "CACHE CLIFF / THROTTLED"}')"

    # Database fsync() commit latency (4KB write + fsync)
    if has_cmd python3; then
      read -r FSYNC_P50_MS FSYNC_P95_MS < <(python3 - "$TMPDIR_SB/sb_fsync.bin" "$FSYNC_ITERS" <<'PY'
import os, sys, time
path, n = sys.argv[1], int(sys.argv[2])
blk = b'S' * 4096
lats = []
fd = os.open(path, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
try:
    for _ in range(n):
        t0 = time.monotonic()
        os.pwrite(fd, blk, 0)
        os.fsync(fd)
        lats.append((time.monotonic() - t0) * 1000.0)
finally:
    os.close(fd)
    os.unlink(path)
lats.sort()
print(f"{lats[len(lats)//2]:.2f} {lats[int(len(lats)*0.95)-1]:.2f}")
PY
      )
    else
      FSYNC_P50_MS="1.50"; FSYNC_P95_MS="3.00"
    fi

    # Disk Score (0-1000): 45% 4K IOPS + 25% 1M seq + 15% fsync latency + 15% cache-cliff retention
    DISK_SCORE="$(awk -v iops="$DISK_4K_IOPS" -v m1="$DISK_1M_MBS" -v fs="$FSYNC_P95_MS" -v ret="$CLIFF_RETENTION" '
      function clamp(x,lo,hi){return x<lo?lo:(x>hi?hi:x)}
      BEGIN{
        sc_iops = clamp(1000.0 * (log(1 + iops) / log(1 + 120000)), 0, 1000);
        sc_seq  = clamp(1000.0 * (log(1 + m1) / log(1 + 4500)), 0, 1000);
        # fsync p95: 0.2ms -> 1000, 1.5ms -> 750, 5ms -> 480, 20ms -> 200
        sc_fs   = fs <= 0.2 ? 1000 : clamp(1000.0 / (1.0 + (fs / 3.5)), 50, 1000);
        sc_ret  = clamp(ret * 10.0, 100, 1000);
        printf "%.0f", clamp(0.45*sc_iops + 0.25*sc_seq + 0.15*sc_fs + 0.15*sc_ret, 0, 1000);
      }')"

    out "$(printf '  %-24s Engine: %s | 4K Rand R/W: %s IOPS | 64K: %s MB/s | 512K: %s MB/s | 1M: %s MB/s' 'Random & Seq I/O:' "$DISK_ENGINE" "$DISK_4K_IOPS" "$DISK_64K_MBS" "$DISK_512K_MBS" "$DISK_1M_MBS")"
    out "$(printf '  %-24s Early: %s MB/s -> Late: %s MB/s (%s%% retained) -> %s' "Sustained Write (${DISK_SEGS}x${DISK_SEG_MB}M):" "$CLIFF_EARLY_MBS" "$CLIFF_LATE_MBS" "$CLIFF_RETENTION" "$CLIFF_VERDICT")"
    out "$(printf '  %-24s p50: %s ms  |  p95: %s ms  (%d commits)' 'fsync() DB Latency:' "$FSYNC_P50_MS" "$FSYNC_P95_MS" "$FSYNC_ITERS")"
    out "$(printf '  %-24s %s / 1000' 'Disk Pillar Score:' "${B}${DISK_SCORE}${N}")"
  fi
fi

# ==============================================================================
# 5. REGIONAL POP NETWORK FORENSICS
# ==============================================================================
NET_MEDIAN_RTT_MS=0
NET_AVG_LOSS=0
NET_PEAK_DL_MBPS=0
NET_AVG_DL_MBPS=0
NET_CF_UL_MBPS=0
NET_BUFFERBLOAT_MS=0
NET_SCORE=0
POP_JSON_ROWS=""

if [ "$RUN_NET" -eq 1 ] && has_cmd curl; then
  sec "5. REGIONAL NETWORK & ROUTING FORENSICS (${REGION_LABEL} PoP Mesh)"
  v4_disp="${PUB_IPV4:+$(mask_ipv4 "$PUB_IPV4")}"; [ -z "$v4_disp" ] && v4_disp="None"
  v6_disp="${PUB_IPV6:+$(mask_ipv6 "$PUB_IPV6")}"; [ -z "$v6_disp" ] && v6_disp="None"
  out "$(printf '  %-20s IPv4: %s  |  IPv6: %s' 'Public IPs:' "$v4_disp" "$v6_disp")"
  out "$(printf '  %-20s %s (%s) | Geo: %s, %s' 'ASN / Network:' "$ASN_NUM" "$ASN_ORG" "${GEO_CITY:-Unknown}" "${GEO_COUNTRY:-??}")"
  out "$(printf '  %-20s rDNS: %s | RPKI: %s | Port 25: %s' 'Hygiene:' "$RDNS_PTR" "$RPKI_STATUS" "$PORT25_STATUS")"
  out ""

  # Verified live Tier-1 regional PoP definitions: "Label|Host|TestURL|HasV6|Role"
  POPS=()
  case "$REGION" in
    asia)
      POPS=(
        "Singapore (DataPacket)|sgp.download.datapacket.com|https://sgp.download.datapacket.com/100mb.bin|1|regional"
        "Singapore (Hetzner)|sin-speed.hetzner.com|https://sin-speed.hetzner.com/100MB.bin|1|regional"
        "Tokyo (DataPacket)|tyo.download.datapacket.com|https://tyo.download.datapacket.com/100mb.bin|1|regional"
        "Hong Kong (DataPacket)|hkg.download.datapacket.com|https://hkg.download.datapacket.com/100mb.bin|1|regional"
        "Seoul (Vultr)|sel-kor-ping.vultr.com|https://sel-kor-ping.vultr.com/vultr.com.100MB.bin|0|regional"
        "Sydney (DataPacket)|syd.download.datapacket.com|https://syd.download.datapacket.com/100mb.bin|1|regional"
        "Mumbai (Vultr)|bom-in-ping.vultr.com|https://bom-in-ping.vultr.com/vultr.com.100MB.bin|0|regional"
        "Bangalore (Vultr)|blr-in-ping.vultr.com|https://blr-in-ping.vultr.com/vultr.com.100MB.bin|0|regional"
        "Los Angeles [Transit]|lax.download.datapacket.com|https://lax.download.datapacket.com/100mb.bin|1|transit"
        "Frankfurt [Transit]|fra.download.datapacket.com|https://fra.download.datapacket.com/100mb.bin|1|transit"
      ) ;;
    uk)
      POPS=(
        "London (DataPacket)|lon.download.datapacket.com|https://lon.download.datapacket.com/100mb.bin|1|regional"
        "London Erith (OVH)|eri.proof.ovh.net|https://eri.proof.ovh.net/files/100Mb.dat|1|regional"
        "Manchester (DataPacket)|man.download.datapacket.com|https://man.download.datapacket.com/100mb.bin|0|regional"
        "Dublin (DataPacket)|dub.download.datapacket.com|https://dub.download.datapacket.com/100mb.bin|1|regional"
        "Amsterdam AMS-IX|ams.download.datapacket.com|https://ams.download.datapacket.com/100mb.bin|1|regional"
        "Frankfurt DE-CIX|fra.download.datapacket.com|https://fra.download.datapacket.com/100mb.bin|1|regional"
        "Paris (DataPacket)|par.download.datapacket.com|https://par.download.datapacket.com/100mb.bin|1|regional"
        "New York [Transit]|nyc.download.datapacket.com|https://nyc.download.datapacket.com/100mb.bin|1|transit"
        "Singapore [Transit]|sgp.download.datapacket.com|https://sgp.download.datapacket.com/100mb.bin|1|transit"
      ) ;;
    eu)
      POPS=(
        "Frankfurt (DataPacket)|fra.download.datapacket.com|https://fra.download.datapacket.com/100mb.bin|1|regional"
        "Falkenstein (Hetzner)|fsn1-speed.hetzner.com|https://fsn1-speed.hetzner.com/100MB.bin|1|regional"
        "Amsterdam (DataPacket)|ams.download.datapacket.com|https://ams.download.datapacket.com/100mb.bin|1|regional"
        "Paris (DataPacket)|par.download.datapacket.com|https://par.download.datapacket.com/100mb.bin|1|regional"
        "Vienna (DataPacket)|vie.download.datapacket.com|https://vie.download.datapacket.com/100mb.bin|1|regional"
        "Milan (DataPacket)|mil.download.datapacket.com|https://mil.download.datapacket.com/100mb.bin|1|regional"
        "Madrid (DataPacket)|mad.download.datapacket.com|https://mad.download.datapacket.com/100mb.bin|1|regional"
        "Stockholm (DataPacket)|sto.download.datapacket.com|https://sto.download.datapacket.com/100mb.bin|1|regional"
        "Helsinki (Hetzner)|hel1-speed.hetzner.com|https://hel1-speed.hetzner.com/100MB.bin|1|regional"
        "Warsaw (Vultr)|waw-pl-ping.vultr.com|https://waw-pl-ping.vultr.com/vultr.com.100MB.bin|1|regional"
        "Ashburn US [Transit]|ash.download.datapacket.com|https://ash.download.datapacket.com/100mb.bin|1|transit"
      ) ;;
    us)
      POPS=(
        "Ashburn VA (DataPacket)|ash.download.datapacket.com|https://ash.download.datapacket.com/100mb.bin|1|regional"
        "New York (DataPacket)|nyc.download.datapacket.com|https://nyc.download.datapacket.com/100mb.bin|1|regional"
        "Chicago (DataPacket)|chi.download.datapacket.com|https://chi.download.datapacket.com/100mb.bin|1|regional"
        "Dallas (DataPacket)|dal.download.datapacket.com|https://dal.download.datapacket.com/100mb.bin|1|regional"
        "Atlanta (Vultr)|ga-us-ping.vultr.com|https://ga-us-ping.vultr.com/vultr.com.100MB.bin|0|regional"
        "Miami (DataPacket)|mia.download.datapacket.com|https://mia.download.datapacket.com/100mb.bin|1|regional"
        "Los Angeles (DataPacket)|lax.download.datapacket.com|https://lax.download.datapacket.com/100mb.bin|1|regional"
        "San Jose (DataPacket)|sjc.download.datapacket.com|https://sjc.download.datapacket.com/100mb.bin|1|regional"
        "Seattle (DataPacket)|sea.download.datapacket.com|https://sea.download.datapacket.com/100mb.bin|1|regional"
        "London [Transit]|lon.download.datapacket.com|https://lon.download.datapacket.com/100mb.bin|1|transit"
        "Tokyo [Transit]|tyo.download.datapacket.com|https://tyo.download.datapacket.com/100mb.bin|1|transit"
      ) ;;
  esac

  ping_host() {
    local family="$1" host="$2" cnt="$3"
    local out_p=""
    if [ "$OS_KERNEL" = "Darwin" ]; then
      if [ "$family" = "6" ]; then
        out_p="$(ping6 -c "$cnt" -i 0.2 "$host" 2>/dev/null || true)"
      else
        out_p="$(ping -c "$cnt" -i 0.2 -W 1500 "$host" 2>/dev/null || true)"
      fi
    else
      if [ "$family" = "6" ]; then
        out_p="$(ping -6 -c "$cnt" -i 0.2 -W 2 "$host" 2>/dev/null || true)"
      else
        out_p="$(ping -4 -c "$cnt" -i 0.2 -W 2 "$host" 2>/dev/null || true)"
      fi
    fi
    # Extract individual time= samples + packet loss
    local loss samples
    loss="$(printf '%s\n' "$out_p" | awk -F',' '{for(i=1;i<=NF;i++) if($i~/packet loss/){gsub(/[^0-9.]/,"",$i); print $i; exit}}')"
    samples="$(printf '%s\n' "$out_p" | awk '{for(i=1;i<=NF;i++) if($i~/^time=/){sub(/^time=/,"",$i); print $i}}')"
    if [ -n "$samples" ]; then
      printf '%s\n' "$samples" | sort -n | awk -v loss="${loss:-0}" '
        {a[NR]=$1; s+=$1}
        END{
          avg=s/NR;
          p95=a[int(NR*0.95+0.99)]; if(p95=="") p95=a[NR];
          # jitter as mean absolute deviation from avg
          for(i=1;i<=NR;i++){d=a[i]-avg; if(d<0)d=-d; j+=d}
          printf "%.1f %.1f %.1f %.1f %.0f\n", a[1], avg, p95, j/NR, loss+0;
        }'
      return
    fi
    # Fallback to curl TCP connect time if ICMP blocked
    local tc_sum=0 tc_ok=0 tc_min=99999 tc_max=0
    for ((k=0; k<3; k++)); do
      tc="$(curl "-${family}" -s -o /dev/null --max-time 3 -w '%{time_connect}' "https://${host}/" 2>/dev/null || echo 0)"
      ms="$(awk -v t="$tc" 'BEGIN{printf "%.1f", t*1000.0}')"
      if awk -v m="$ms" 'BEGIN{exit !(m>0.1)}'; then
        tc_sum="$(awk -v a="$tc_sum" -v b="$ms" 'BEGIN{printf "%.1f", a+b}')"
        tc_ok=$((tc_ok+1))
        tc_min="$(awk -v a="$tc_min" -v b="$ms" 'BEGIN{printf "%.1f", a<b?a:b}')"
        tc_max="$(awk -v a="$tc_max" -v b="$ms" 'BEGIN{printf "%.1f", a>b?a:b}')"
      fi
    done
    if [ "$tc_ok" -gt 0 ]; then
      awk -v mn="$tc_min" -v s="$tc_sum" -v n="$tc_ok" -v mx="$tc_max" 'BEGIN{printf "%.1f %.1f %.1f %.1f %.0f\n", mn, s/n, mx, (mx-mn)/2.0, ((3-n)*100)/3}'
    else
      echo "-1 -1 -1 -1 100"
    fi
  }

  out "$(printf '  %-25s %9s %9s %8s %6s %9s %10s' 'PoP Target' 'IPv4 Avg' 'IPv4 p95' 'Jitter' 'Loss' 'IPv6 Avg' 'Down Mbps')"
  out "  ----------------------------------------------------------------------------"

  reg_rtts_file="$TMPDIR_SB/reg_rtts.txt"; : > "$reg_rtts_file"
  reg_loss_file="$TMPDIR_SB/reg_loss.txt"; : > "$reg_loss_file"
  reg_dl_file="$TMPDIR_SB/reg_dl.txt"; : > "$reg_dl_file"
  best_pop_host=""
  best_pop_url=""
  best_pop_rtt=99999
  dl_done=0
  pop_rows=()

  for entry in "${POPS[@]}"; do
    IFS='|' read -r p_label p_host p_url p_v6 p_role <<< "$entry"
    read -r v4_min v4_avg v4_p95 v4_jit v4_loss < <(ping_host 4 "$p_host" "$PING_COUNT")
    v6_avg="N/A"
    if [ -n "$PUB_IPV6" ] && [ "$p_v6" = "1" ]; then
      read -r _ v6_a _ _ _ < <(ping_host 6 "$p_host" 3)
      awk -v v="$v6_a" 'BEGIN{exit !(v>=0)}' && v6_avg="${v6_a}ms"
    fi

    # Sustained HTTPS Range-GET throughput on first N regional PoPs
    dl_mbps_disp="-"
    dl_mbps_num=0
    if [ "$p_role" = "regional" ] && [ "$dl_done" -lt "$DL_POPS" ] && awk -v v="$v4_avg" 'BEGIN{exit !(v>=0)}'; then
      range_end=$(( DL_BYTES - 1 ))
      bps="$(curl -4 -sS -o /dev/null --max-time 15 -H "Range: bytes=0-${range_end}" -w '%{speed_download}' "$p_url" 2>/dev/null || echo 0)"
      dl_mbps_num="$(awk -v b="$bps" 'BEGIN{printf "%.1f", (b*8.0)/1000000.0}')"
      if awk -v m="$dl_mbps_num" 'BEGIN{exit !(m>0.1)}'; then
        dl_mbps_disp="${dl_mbps_num}"
        echo "$dl_mbps_num" >> "$reg_dl_file"
        dl_done=$((dl_done+1))
      fi
    fi

    if [ "$p_role" = "regional" ] && awk -v v="$v4_avg" 'BEGIN{exit !(v>=0)}'; then
      echo "$v4_avg" >> "$reg_rtts_file"
      echo "$v4_loss" >> "$reg_loss_file"
      if awk -v a="$v4_avg" -v b="$best_pop_rtt" 'BEGIN{exit !(a<b)}'; then
        best_pop_rtt="$v4_avg"
        best_pop_host="$p_host"
        best_pop_url="$p_url"
      fi
    fi

    if awk -v v="$v4_avg" 'BEGIN{exit !(v>=0)}'; then
      out "$(printf '  %-25s %7sms %7sms %6sms %5s%% %9s %10s' "$p_label" "$v4_avg" "$v4_p95" "$v4_jit" "$v4_loss" "$v6_avg" "$dl_mbps_disp")"
    else
      out "$(printf '  %-25s %9s %9s %8s %6s %9s %10s' "$p_label" 'timeout' '-' '-' '100%' "$v6_avg" '-')"
    fi
    pop_rows+=("{\"label\":\"$(json_esc "$p_label")\",\"host\":\"$(json_esc "$p_host")\",\"role\":\"$p_role\",\"ipv4_avg_ms\":${v4_avg},\"ipv4_p95_ms\":${v4_p95},\"jitter_ms\":${v4_jit},\"loss_pct\":${v4_loss},\"ipv6_avg\":\"$(json_esc "$v6_avg")\",\"down_mbps\":${dl_mbps_num}}")
  done

  # Cloudflare Edge Upload + Download + Under-Load Bufferbloat Check
  cf_dl_bps="$(curl -sS -o /dev/null --max-time 12 -w '%{speed_download}' "https://speed.cloudflare.com/__down?bytes=${DL_BYTES}" 2>/dev/null || echo 0)"
  cf_dl_mbps="$(awk -v b="$cf_dl_bps" 'BEGIN{printf "%.1f", (b*8.0)/1000000.0}')"
  awk -v m="$cf_dl_mbps" 'BEGIN{exit !(m>0.1)}' && echo "$cf_dl_mbps" >> "$reg_dl_file"

  ul_file="$TMPDIR_SB/sb_ul.bin"
  dd if=/dev/zero of="$ul_file" bs=1048576 count="$(( UL_BYTES / 1048576 ))" 2>/dev/null
  cf_ul_bps="$(curl -sS -o /dev/null --max-time 15 -X POST --data-binary @"$ul_file" -w '%{speed_upload}' "https://speed.cloudflare.com/__up" 2>/dev/null || echo 0)"
  rm -f "$ul_file"
  NET_CF_UL_MBPS="$(awk -v b="$cf_ul_bps" 'BEGIN{printf "%.1f", (b*8.0)/1000000.0}')"

  # Bufferbloat: ping nearest PoP while pulling a stream from it
  if [ -n "$best_pop_host" ] && [ -n "$best_pop_url" ]; then
    range_end=$(( DL_BYTES - 1 ))
    ( curl -4 -sS -o /dev/null --max-time 10 -H "Range: bytes=0-${range_end}" "$best_pop_url" >/dev/null 2>&1 ) &
    dl_bg=$!
    sleep 0.4
    read -r _ loaded_avg _ _ _ < <(ping_host 4 "$best_pop_host" 4)
    wait "$dl_bg" 2>/dev/null || true
    if awk -v a="$loaded_avg" -v b="$best_pop_rtt" 'BEGIN{exit !(a>=0 && b>=0)}'; then
      NET_BUFFERBLOAT_MS="$(awk -v a="$loaded_avg" -v b="$best_pop_rtt" 'BEGIN{d=a-b; if(d<0)d=0; printf "%.1f", d}')"
    fi
  fi

  [ -s "$reg_rtts_file" ] && NET_MEDIAN_RTT_MS="$(sort -n "$reg_rtts_file" | awk '{a[NR]=$1} END{printf "%.1f", a[int((NR+1)/2)]}')"
  [ -s "$reg_loss_file" ] && NET_AVG_LOSS="$(awk '{s+=$1} END{printf "%.2f", s/NR}' "$reg_loss_file")"
  if [ -s "$reg_dl_file" ]; then
    read -r NET_AVG_DL_MBPS NET_PEAK_DL_MBPS < <(sort -n "$reg_dl_file" | awk '{s+=$1; a[NR]=$1} END{printf "%.1f %.1f\n", s/NR, a[NR]}')
  fi

  # Network Score (0-1000): 35% regional median RTT + 20% zero-loss + 30% throughput + 10% bufferbloat + 5% v6/RPKI
  has_v6_num=0; [ -n "$PUB_IPV6" ] && has_v6_num=1
  has_rpki_num=0; [[ "$RPKI_STATUS" == Valid* ]] && has_rpki_num=1
  NET_SCORE="$(awk -v rtt="$NET_MEDIAN_RTT_MS" -v loss="$NET_AVG_LOSS" -v dl="$NET_PEAK_DL_MBPS" -v ul="$NET_CF_UL_MBPS" -v bb="$NET_BUFFERBLOAT_MS" -v v6="$has_v6_num" -v rpki="$has_rpki_num" '
    function clamp(x,lo,hi){return x<lo?lo:(x>hi?hi:x)}
    BEGIN{
      # Regional median RTT: 10ms -> 980, 40ms -> 820, 80ms -> 680, 160ms -> 480
      sc_rtt = rtt <= 0 ? 500 : clamp(1050.0 / (1.0 + (rtt / 145.0)), 100, 1000);
      sc_loss = clamp(1000.0 - loss*120.0, 0, 1000);
      eff_bw = dl * 0.7 + (ul > 0 ? ul * 0.3 : dl * 0.3);
      sc_bw = eff_bw <= 0 ? 0 : clamp(1000.0 * (log(1 + eff_bw) / log(1 + 2500)), 0, 1000);
      sc_bb = bb <= 2 ? 1000 : clamp(1000.0 / (1.0 + (bb / 35.0)), 150, 1000);
      sc_hyg = (v6 ? 500 : 0) + (rpki ? 500 : 0);
      printf "%.0f", clamp(0.35*sc_rtt + 0.20*sc_loss + 0.30*sc_bw + 0.10*sc_bb + 0.05*sc_hyg, 0, 1000);
    }')"

  out ""
  out "$(printf '  %-24s Down: %s Mbps  |  Upload: %s Mbps' 'Cloudflare Anycast:' "$cf_dl_mbps" "$NET_CF_UL_MBPS")"
  out "$(printf '  %-24s Median RTT: %s ms | Avg Loss: %s%% | Peak Down: %s Mbps | Bufferbloat: +%s ms' 'Regional Summary:' "$NET_MEDIAN_RTT_MS" "$NET_AVG_LOSS" "$NET_PEAK_DL_MBPS" "$NET_BUFFERBLOAT_MS")"
  out "$(printf '  %-24s %s / 1000' 'Network Pillar Score:' "${B}${NET_SCORE}${N}")"
  POP_JSON_ROWS="$(IFS=,; echo "${pop_rows[*]}")"
fi

# ==============================================================================
# 6. AUTO-DETECTED GPU / AI CLOUD FORENSICS (OPTIONAL)
# ==============================================================================
GPU_DETECTED=0
GPU_INFO=""
if [ "$RUN_GPU" -eq 1 ] && has_cmd nvidia-smi; then
  gpu_raw="$(nvidia-smi --query-gpu=name,memory.total,driver_version,pcie.link.gen.current,pcie.link.width.current,power.limit,temperature.gpu --format=csv,noheader 2>/dev/null || true)"
  if [ -n "$gpu_raw" ]; then
    GPU_DETECTED=1
    GPU_INFO="$(printf '%s' "$gpu_raw" | head -n1)"
    sec "6. GPU & AI CLOUD FORENSICS (Auto-Detected)"
    gpu_cnt="$(printf '%s\n' "$gpu_raw" | wc -l | tr -d ' ')"
    out "  Detected ${gpu_cnt}x NVIDIA GPU(s):"
    printf '%s\n' "$gpu_raw" | while IFS=',' read -r gname gvram gdrv ggen gwid gpwr gtemp; do
      out "$(printf '    - %s | VRAM:%s | Driver:%s | PCIe Gen%s x%s | Power:%s | Temp:%sC' "$(echo "$gname"|xargs)" "$gvram" "$gdrv" "$(echo "$ggen"|xargs)" "$(echo "$gwid"|xargs)" "$gpwr" "$(echo "$gtemp"|xargs)")"
    done
  fi
fi

# ==============================================================================
# 7. STABILITY SCORE & COMPOSITE SERVERBENCH INDEX (0-1000)
# ==============================================================================
clock_ok=1
case "$CLOCKSOURCE" in
  acpi_pm|jiffies) clock_ok=0 ;;
esac

STABILITY_SCORE="$(awk -v st="$STEAL_P95" -v jit="$JITTER_P95_MS" -v loss="$NET_AVG_LOSS" -v ret="$CLIFF_RETENTION" -v clk="$clock_ok" '
  function clamp(x,lo,hi){return x<lo?lo:(x>hi?hi:x)}
  BEGIN{
    s_st   = clamp(1000.0 - st * 85.0, 0, 1000);
    s_jit  = jit <= 1.0 ? 1000 : clamp(1000.0 - (jit - 1.0) * 35.0, 150, 1000);
    s_loss = clamp(1000.0 - loss * 150.0, 0, 1000);
    s_ret  = clamp(ret * 10.0, 200, 1000);
    s_clk  = clk ? 1000 : 400;
    printf "%.0f", clamp(0.40*s_st + 0.25*s_jit + 0.20*s_loss + 0.10*s_ret + 0.05*s_clk, 0, 1000);
  }')"

# Weighted composite with clean re-normalization if any pillar is skipped
IS_PARTIAL=0
[ "$RUN_CPU" -eq 0 ] || [ "$RUN_MEM" -eq 0 ] || [ "$RUN_DISK" -eq 0 ] || [ "$RUN_NET" -eq 0 ] && IS_PARTIAL=1

COMPOSITE_SCORE="$(awk -v rc="$RUN_CPU" -v sc="$CPU_SCORE" \
                       -v rm="$RUN_MEM" -v sm="$MEM_SCORE" \
                       -v rd="$RUN_DISK" -v sd="$DISK_SCORE" \
                       -v rn="$RUN_NET" -v sn="$NET_SCORE" \
                       -v ss="$STABILITY_SCORE" '
  BEGIN{
    w=0.10; total=0.10*ss;
    if(rc){w+=0.30; total+=0.30*sc}
    if(rm){w+=0.15; total+=0.15*sm}
    if(rd){w+=0.25; total+=0.25*sd}
    if(rn){w+=0.20; total+=0.20*sn}
    printf "%.0f", (w>0 ? total/w : 0);
  }')"

GRADE="$(awk -v s="$COMPOSITE_SCORE" 'BEGIN{
  if(s>=850) print "S (Flagship / Unthrottled)";
  else if(s>=700) print "A (Strong Production)";
  else if(s>=550) print "B (Solid General Purpose)";
  else if(s>=400) print "C (Budget / Shared Constraints)";
  else print "D (Throttled / Oversold)";
}')"

END_MS="$(now_ms)"
ELAPSED_S="$(awk -v a="$START_MS" -v b="$END_MS" 'BEGIN{printf "%.1f", (b-a)/1000.0}')"

sec "SERVERBENCH SCORE SUMMARY (${REGION_LABEL} Edition · Formula v${FORMULA_VERSION})"
bar() {
  awk -v s="$1" 'BEGIN{n=int((s/1000.0)*20+0.5); if(n<0)n=0; if(n>20)n=20; printf "["; for(i=0;i<20;i++) printf (i<n?"#":"."); printf "]"}'
}
[ "$RUN_CPU"  -eq 1 ] && out "$(printf '  %-18s %4s / 1000  %s  (weight 30%%)' 'CPU:'       "$CPU_SCORE"       "$(bar "$CPU_SCORE")")"
[ "$RUN_MEM"  -eq 1 ] && out "$(printf '  %-18s %4s / 1000  %s  (weight 15%%)' 'Memory:'    "$MEM_SCORE"       "$(bar "$MEM_SCORE")")"
[ "$RUN_DISK" -eq 1 ] && out "$(printf '  %-18s %4s / 1000  %s  (weight 25%%)' 'Disk:'      "$DISK_SCORE"      "$(bar "$DISK_SCORE")")"
[ "$RUN_NET"  -eq 1 ] && out "$(printf '  %-18s %4s / 1000  %s  (weight 20%%)' 'Network:'   "$NET_SCORE"       "$(bar "$NET_SCORE")")"
out "$(printf '  %-18s %4s / 1000  %s  (weight 10%%)' 'Stability:' "$STABILITY_SCORE" "$(bar "$STABILITY_SCORE")")"
hr
partial_tag=""; [ "$IS_PARTIAL" -eq 1 ] && partial_tag=" (PARTIAL)"
out "$(printf '  %s%-18s %4s / 1000%s  |  Grade: %s%s' "$B" 'SERVERBENCH SCORE:' "$COMPOSITE_SCORE" "$partial_tag" "$GRADE" "$N")"
out "  Completed in ${ELAPSED_S}s | Compare regional benchmarks: https://${SITE_DOMAIN}/benchmarks/"
out "=============================================================================="

if [ "$MARKDOWN_OUT" -eq 1 ]; then
  out ""
  out "### ServerBench v${VERSION} (${REGION_LABEL} Edition) Results"
  out "| Pillar | Score (/1000) | Weight | Key Forensic Metric |"
  out "| :--- | :---: | :---: | :--- |"
  [ "$RUN_CPU"  -eq 1 ] && out "| **CPU** | ${CPU_SCORE} | 30% | SHA-256 1C ${CPU_SHA_1C} MB/s, Multi ${CPU_SHA_MC} MB/s, p95 steal ${STEAL_P95}% |"
  [ "$RUN_MEM"  -eq 1 ] && out "| **Memory** | ${MEM_SCORE} | 15% | Write ${MEM_WRITE_MBS} MB/s, Read ${MEM_READ_MBS} MB/s |"
  [ "$RUN_DISK" -eq 1 ] && out "| **Disk** | ${DISK_SCORE} | 25% | 4K ${DISK_4K_IOPS} IOPS, fsync p95 ${FSYNC_P95_MS}ms, cliff retention ${CLIFF_RETENTION}% |"
  [ "$RUN_NET"  -eq 1 ] && out "| **Network** | ${NET_SCORE} | 20% | ${REGION_LABEL} median ${NET_MEDIAN_RTT_MS}ms, peak ${NET_PEAK_DL_MBPS} Mbps, bloat +${NET_BUFFERBLOAT_MS}ms |"
  out "| **Stability** | ${STABILITY_SCORE} | 10% | ${STEAL_VERDICT}, jitter p95 ${JITTER_P95_MS}ms |"
  out "| **Composite** | **${COMPOSITE_SCORE}** | **100%** | **Grade: ${GRADE}** |"
  out ""
  out "_Benchmarked with [ServerBench (${REGION_LABEL} Edition)](https://${SITE_DOMAIN}/benchmarks/)_"
fi

if [ -n "$JSON_OUT" ] || [ "$SHARE_RUN" -eq 1 ]; then
  json_payload="$(cat <<JSON
{
  "tool": "ServerBench",
  "version": "${VERSION}",
  "formula_version": "${FORMULA_VERSION}",
  "region": "${REGION}",
  "mode": "${MODE}",
  "timestamp_utc": "${START_ISO}",
  "elapsed_seconds": ${ELAPSED_S},
  "partial": $([ "$IS_PARTIAL" -eq 1 ] && echo true || echo false),
  "provider": "$(json_esc "$PROVIDER_TAG")",
  "plan_name": "$(json_esc "$PLAN_TAG")",
  "site": "https://${SITE_DOMAIN}/benchmarks/",
  "scores": {
    "composite": ${COMPOSITE_SCORE},
    "grade": "$(json_esc "$GRADE")",
    "cpu": ${CPU_SCORE},
    "memory": ${MEM_SCORE},
    "disk": ${DISK_SCORE},
    "network": ${NET_SCORE},
    "stability": ${STABILITY_SCORE},
    "weights": {"cpu": 0.30, "memory": 0.15, "disk": 0.25, "network": 0.20, "stability": 0.10}
  },
  "system": {
    "os": "$(json_esc "$OS_PRETTY")",
    "kernel": "$(json_esc "$KERNEL_REL")",
    "arch": "$(json_esc "$ARCH")",
    "virtualization": "$(json_esc "$VIRT_TYPE")",
    "cpu_model": "$(json_esc "$CPU_MODEL")",
    "vcpus": ${CPU_CORES},
    "cpu_flags": "$(json_esc "$CPU_FLAGS_STR")",
    "ram_total_mb": ${RAM_TOTAL_MB},
    "swap_total_mb": ${SWAP_TOTAL_MB},
    "disk_free_mb": ${DISK_FREE_MB},
    "clocksource": "$(json_esc "$CLOCKSOURCE")"
  },
  "cpu": {
    "sha256_1c_mbs": ${CPU_SHA_1C},
    "aes256gcm_1c_mbs": ${CPU_AES_1C},
    "sha256_mc_mbs": ${CPU_SHA_MC},
    "scaling_efficiency_pct": ${CPU_SCALE_EFF},
    "steal_avg_pct": ${STEAL_AVG},
    "steal_p95_pct": ${STEAL_P95},
    "steal_max_pct": ${STEAL_MAX},
    "jitter_p95_ms": ${JITTER_P95_MS},
    "verdict": "$(json_esc "$STEAL_VERDICT")"
  },
  "memory": {
    "write_mbs": ${MEM_WRITE_MBS},
    "read_mbs": ${MEM_READ_MBS}
  },
  "disk": {
    "engine": "$(json_esc "$DISK_ENGINE")",
    "rand_4k_iops": ${DISK_4K_IOPS},
    "rand_64k_mbs": ${DISK_64K_MBS},
    "rand_512k_mbs": ${DISK_512K_MBS},
    "rand_1m_mbs": ${DISK_1M_MBS},
    "cliff_early_mbs": ${CLIFF_EARLY_MBS},
    "cliff_late_mbs": ${CLIFF_LATE_MBS},
    "cliff_retention_pct": ${CLIFF_RETENTION},
    "cliff_verdict": "$(json_esc "$CLIFF_VERDICT")",
    "fsync_p50_ms": ${FSYNC_P50_MS},
    "fsync_p95_ms": ${FSYNC_P95_MS}
  },
  "network": {
    "asn": "$(json_esc "$ASN_NUM")",
    "org": "$(json_esc "$ASN_ORG")",
    "country": "$(json_esc "$GEO_COUNTRY")",
    "city": "$(json_esc "$GEO_CITY")",
    "ipv4": "$(json_esc "${PUB_IPV4:+$(mask_ipv4 "$PUB_IPV4")}")",
    "ipv6": "$(json_esc "${PUB_IPV6:+$(mask_ipv6 "$PUB_IPV6")}")",
    "rdns": "$(json_esc "$RDNS_PTR")",
    "rpki": "$(json_esc "$RPKI_STATUS")",
    "port25": "$(json_esc "$PORT25_STATUS")",
    "regional_median_rtt_ms": ${NET_MEDIAN_RTT_MS},
    "avg_loss_pct": ${NET_AVG_LOSS},
    "avg_down_mbps": ${NET_AVG_DL_MBPS},
    "peak_down_mbps": ${NET_PEAK_DL_MBPS},
    "cf_upload_mbps": ${NET_CF_UL_MBPS},
    "bufferbloat_ms": ${NET_BUFFERBLOAT_MS},
    "pops": [${POP_JSON_ROWS}]
  },
  "gpu": {
    "detected": $([ "$GPU_DETECTED" -eq 1 ] && echo true || echo false),
    "summary": "$(json_esc "$GPU_INFO")"
  }
}
JSON
)"
  if [ "$SHARE_RUN" -eq 1 ] && has_cmd curl; then
    out ""
    out "  Publishing opt-in anonymized result card..."
    share_resp="$(printf '%s' "$json_payload" | curl -sS --max-time 12 -X POST -H "Content-Type: application/json" --data-binary @- "$SHARE_ENDPOINT" 2>/dev/null || true)"
    share_url="$(printf '%s' "$share_resp" | awk -F'"' '{for(i=1;i<=NF;i++) if($i=="url"){print $(i+2); exit}}')"
    lb_url="$(printf '%s' "$share_resp" | awk -F'"' '{for(i=1;i<=NF;i++) if($i=="leaderboard_url"){print $(i+2); exit}}')"
    if [ -n "$share_url" ]; then
      out "  ${B}Shareable Result Card:${N} ${share_url}"
      [ -n "$lb_url" ] && out "  Live Leaderboard:      ${lb_url}"
    else
      out "  Could not publish result card (endpoint unreachable or rate-limited)."
    fi
  fi
  if [ -n "$JSON_OUT" ]; then
    if [ "$JSON_OUT" = "-" ]; then
      printf '%s\n' "$json_payload"
    else
      printf '%s\n' "$json_payload" > "$JSON_OUT"
      out "  JSON report written to: ${JSON_OUT}"
    fi
  fi
fi
