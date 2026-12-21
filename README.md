# ServerBench v1.1

**Open-source, region-aware forensic server benchmark suite for VPS, dedicated servers, and AI GPU nodes.**

MIT licensed · Zero silent telemetry · No root required · Auto-masked IP & rDNS for safe forum pasting.

## Quick Start

Audit first (`| less` recommended), then run with your target region's PoP mesh:

```bash
# Auto-detect region from IP geolocation
curl -sL https://raw.githubusercontent.com/ListedServers/serverbench/main/serverbench.sh | bash

# Or use pre-pinned regional vanity endpoints (same MIT script + SHA-256 verified):
curl -sL https://bestasiaservers.com/bench.sh | bash   # Asia PoP mesh (SG, Tokyo, HK, Seoul, Sydney, Mumbai, Bangalore)
curl -sL https://bestukservers.com/bench.sh   | bash   # UK PoP mesh (London, Erith, Manchester, Dublin, AMS-IX, DE-CIX)
curl -sL https://bestusaservers.com/bench.sh  | bash   # USA PoP mesh (Ashburn, NY, Chicago, Dallas, Atlanta, Miami, LA, SJ, Seattle)
curl -sL https://besteuservers.com/bench.sh   | bash   # EU PoP mesh (Frankfurt, Falkenstein, Amsterdam, Paris, Vienna, Milan, Madrid, Stockholm, Helsinki, Warsaw)
```

### Fast 30-second run + JSON & Markdown scorecard

```bash
curl -sL https://bestasiaservers.com/bench.sh | bash -s -- --quick --markdown --json result.json
```

## Why ServerBench? (Forensics Beyond YABS)

1. **Overselling & Noisy-Neighbor Detector:** Runs sustained multi-core saturation while sampling `/proc/stat` CPU steal (`avg / p95 / max %st`) and 10ms scheduler wakeup jitter, catching overcommitted hypervisors that hide behind short burst tests.
2. **Sustained NVMe Cache-Cliff + `fsync()` Database Latency:** Combines YABS-style `fio` 4K/64K/512K/1M random R/W tests (with calibrated POSIX fallback when `fio` is absent), 4KB `fsync()` p50/p95 commit latency, and consecutive direct-I/O write segments to measure early-vs-late sustained write retention %.
3. **4 Verified Dual-Stack Regional PoP Meshes (`--region uk|us|eu|asia`):** Measures IPv4 + IPv6 latency, p95 jitter, packet loss, sustained HTTPS Range-GET throughput (no "iperf3 server busy" errors), Cloudflare anycast upload/download, under-load bufferbloat (`+ms`), ASN, rDNS, and live RPKI ROA validity via RIPE Stat.
4. **Auto-Detected GPU / AI Cloud Module:** Automatically profiles NVIDIA GPUs (`nvidia-smi` VRAM, driver, PCIe Gen & lane width, power limit, thermals) when present.
5. **Open, Auditable 0-1000 Heuristic Scoring (`Formula v1.0`):**

| Pillar | Weight | What It Scores |
| :--- | :---: | :--- |
| **CPU** | 30% | Single-core SHA-256 + AES-256-GCM + multi-core scaling, penalized by p95 CPU steal & jitter |
| **Disk** | 25% | 4K random IOPS, 1M sequential throughput, `fsync()` p95 latency, sustained cache-cliff retention |
| **Network** | 20% | Regional PoP median RTT, packet loss, sustained Mbps + upload, bufferbloat, IPv6 & RPKI hygiene |
| **Memory** | 15% | Bounded sequential RAM read & write bandwidth (safe on 512 MB VPS tiers) |
| **Stability** | 10% | CPU steal ceiling, wakeup jitter, packet loss, storage retention, and hardware clocksource |

**Grade Bands:** `S` (`850-1000`) · `A` (`700-849`) · `B` (`550-699`) · `C` (`400-549`) · `D` (`<400`)

## Flags

| Flag | Description |
| :--- | :--- |
| `--region <auto\|uk\|us\|eu\|asia>` | Choose regional PoP network mesh |
| `--quick` / `--full` / `--deep` | ~30s quick / ~90s default / ~180s extended steal & cache-cliff |
| `--json [file\|-]` | Export structured JSON (use `-` for pure stdout JSON) |
| `--markdown` | Print forum/GitHub Markdown scorecard |
| `--no-cpu` / `--no-mem` / `--no-disk` / `--no-net` / `--no-gpu` | Skip individual subsystems (weights re-normalize cleanly as `PARTIAL`) |
| `--port25` | Opt-in outbound SMTP port 25 TCP check |
| `--show-ip` | Print unmasked public IPs & rDNS (masked by default) |
| `--share` | Opt-in upload of masked telemetry to the [public ServerBench Leaderboard](https://providers.bestukservers.com/benchmarks/leaderboard) and return a shareable permalink card |

## Regional Benchmark Hubs & Live Leaderboard

- [Public ServerBench Leaderboard](https://providers.bestukservers.com/benchmarks/leaderboard)
- [Best UK Servers Benchmarks](https://bestukservers.com/benchmarks/)
- [Best USA Servers Benchmarks](https://bestusaservers.com/benchmarks/)
- [Best EU Servers Benchmarks](https://besteuservers.com/benchmarks/)
- [Best Asia Servers Benchmarks](https://bestasiaservers.com/benchmarks/)

## License

MIT. Zero hidden telemetry. Contributions and additional verified PoP PRs welcome.
