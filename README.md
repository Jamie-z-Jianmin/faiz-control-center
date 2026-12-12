# Faiz Control Center (`faiz-dash`)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Python 3.12+](https://img.shields.io/badge/Python-3.12%2B-3776ab.svg)](pyproject.toml)
[![Textual TUI](https://img.shields.io/badge/Textual-8.0%2B-green.svg)](https://textual.textualize.io/)

**Ultra-fast (`<80ms`) Geometry-First TrueColor `statusLine`, exact 2-decimal `/usage` quota sync, and zero-clutter CLI diagnostics (`/faiz-dash` inspect & doctor) built for [Antigravity CLI](https://antigravity.google) (`agy`).**

English | [简体中文](README.zh-CN.md)

![Faiz StatusLine Themes](docs/assets/hero-statusline-themes.png)

---

## Highlights

- **Zero-Latency Native `stdin` & `agy usage --json` Quota Fast-Path + PTY `/usage` Fallback (`GEMINI MODELS` + `CLAUDE AND GPT MODELS`)**: Directly consumes native `agy` `stdin.quota` (`gemini-5h`, `gemini-weekly`, `3p-5h`, `3p-weekly`, `reset_in_seconds`) with zero PTY overhead when present, backed by native `agy usage --json` (handling 100%-full buckets with omitted `reset_time`) and an `flock`-guarded isolated PTY `/usage` fallback (`20s` active / `180s` idle). Includes `stdin.terminal_width` priority over stale `$COLUMNS`, `reset_at_epoch + 60s` expiry auto-reset, and `weekly == 0` coupling so exhausted pools never misreport `100%` 5h capacity.
- **Sub-80ms Geometry-First Continuous Responsive Grid (`bash` + `jq`)**: Never blocks prompt rendering. Features a unified **deep slate-blue** palette with 6 visual styles (`outline`, `capsule`, `ghost`, `powerline`, `pill`, `minimal`) plus an independent **`narrow_style`** (`auto` | `outline` | `capsule`) override. Continuously adapts **1–9 capsules across `30–300+` cols** without dead-zone width locks: renders full-width `2×4` / `2×3` grids with full titles (`Context`, `Speed`, and GCP `Burn` synced bottom-right with `<N>p` & short project name) when horizontal budget permits (`cols * 20`), folds cleanly into aligned `3×2` / `4×2` / `2×2` narrow matrices (omitting the lopsided `1+2` divider on 3-row grids), and upgrades each cell individually via `fit_cell_to_budget` (`Speed` → `Spd`/`Sp`, `Cache` → `Cch`) to use every available column.
- **Prompt Cache Hit & Live Token Speed (`t/s`)**: Reads only the trailing tail of the active session `transcript.jsonl` (with `stdin.context_window.current_usage` fallback before transcript flush) to surface Cache Hit %, 3m/4m TTL cooldown alerts, and real-time output generation speed (`t/s`).
- **Zero-Clutter On-Demand Inspection & Quota Pace Forecast**:
  - **In-chat Diagnostic Bubble (`/faiz-dash` / `faiz-dash inspect`)**: Outputs a clean Markdown summary of all quota buckets, reset countdowns, **burn Pace & Run-Out Forecast** (`Pace / Forecast` vs elapsed 5h/weekly window timeline), 24h per-model token burn, **OpenCode 3P pool & Google Flow L2 quota telemetry**, cloud/drive backoff & `colab_source` / `colab_gpu` / `drive_backend` telemetry, mailbox items, and read-only APM telemetry without occupying terminal width.
  - **Environment Health Check (`faiz-dash doctor`)**: Verifies Python runtime/packages, `bash`/`jq`, terminal TrueColor, Nerd Font capsule glyphs (` ● `), `statusline.sh` permissions, `agy settings.json` wiring, and snapshot cache ages (supports `--markdown` privacy-masked output & `--json`).
  - **Legacy Textual TUI Archived**: Standalone Textual TUI panes (`side`/`dock`) were archived to [`archive/tui_v1/`](archive/tui_v1) (`git tag: pre-tui-archive-20261211`) in favor of zero-overhead CLI `inspect` / `doctor` / `config` commands.
- **Bilingual CLI Configurator (`faiz-dash config`)**: Scriptable `en`/`zh` config tool supporting **9 modules** (including `colab`/`gce`/`mailbox` zero-poll skipping when disabled), **6 visual styles** (`capsule`, `outline`, `ghost`, `powerline`, `pill`, `minimal`), **`narrow_style`** (`auto`, `outline`, `capsule`), 5 themes (`google`, `nord`, `tokyo_night`, `catppuccin`, `custom`), **per-capsule color overrides (`capsule_colors`)**, row uniform palettes, `ring`/`bar` indicators, and quota precision (`exact` 2dp / `1dp` / `int`).
- **Dual-Plane Cloud, Standalone GCE Pill & Isolated GCP 60s Rate**: Decouples the `google-colab-cli` (`colab --auth=adc`) Control Plane (active sessions, GPU hardware, `CU:` compute-unit balance badge) and standalone **GCE Spot / VM** capsule (`○ GCE Idle` / `▲ GCE 1·Spot(2h00m)` via Compute Engine REST API) from the `gdrive` CLI / `rclone` Drive Data Plane, with **mode-isolated GCP ADC telemetry** (`AGY_ADC_AUTH=1` skips Subscription PTY probes and shows `GCP <TPM>·<RPM>r · <N>p` / `GCP !ADC`, `<proj_short|GCPΣ> <1h>/<24h>`, and `Burn` bottom-right). Skips background cloud polling completely when `colab`, `gce`, and `mailbox` are all disabled.

---

## In-Session CLI Diagnostics (`inspect` & `doctor`)

![Faiz Control Center CLI Diagnostics](docs/assets/inspect-doctor-cli.png)

*(Legacy Textual TUI Dock/Sidebar source is preserved in [`archive/tui_v1/`](archive/tui_v1) under tag `pre-tui-archive-20261211`.)*

---

## Architecture

```mermaid
flowchart LR
    Agy["agy CLI Session"] -->|"statusLine JSON stdin"| SL["scripts/statusline.sh (<80ms)"]
    Transcript["transcript.jsonl (tail)"] -->|"Cache Hit %, TTL, t/s"| SL
    SL -->|"Read <1ms"| Cache["~/.agents/cache/*.json"]
    SL -.->|"Active 20s / Idle 180s (--quota-only)"| Daemon["faiz-dash --once-json"]
    Daemon -->|"PTY Within-each-group + rfind() + flock"| Usage["UsageProbe (/usage)"]
    Daemon -->|"Control Plane (colab --auth=adc)"| Colab["ColabCliGateway"]
    Daemon -->|"Data Plane (gdrive / rclone)"| Cloud["CloudProbe + MailboxProbe"]
    Usage --> Store["StateStore (Secret Redacted)"]
    Colab --> Store
    Cloud --> Store
    Store --> Cache
    Cache --> Inspect["faiz-dash inspect / doctor (/faiz-dash skill)"]
    Archive["archive/tui_v1/ (Legacy TUI, tag pre-tui-archive-20261211)"]
```

---

## Quick Start (30 Seconds)

### Prerequisites
- **macOS or Linux** with Python **3.12+**, `bash`, and `jq`
- **Antigravity CLI** (`agy` on `PATH`)
- Optional: **`colab` CLI (`google-colab-cli`), `gdrive` CLI, `rclone`, or `gcloud`** only if using Colab/GCE/Drive cloud monitoring

### Install

#### One-line installer (macOS & Linux)

```bash
curl -fsSL https://faiz-control-center.pages.dev/install.sh | bash
# Optional: automatically wire statusLine into ~/.gemini/antigravity-cli/settings.json
curl -fsSL https://faiz-control-center.pages.dev/install.sh | FAIZ_WIRE_SETTINGS=1 bash
```

*(Cloudflare Pages edge-accelerated mirror; GitHub raw fallback: `https://raw.githubusercontent.com/Jamie-z-Jianmin/faiz-control-center/main/docs/site/install.sh`)*

#### Manual / Developer install

```bash
git clone https://github.com/Jamie-z-Jianmin/faiz-control-center.git
cd faiz-control-center

# 1. Install Python package & Textual UI (use a virtualenv or pipx)
python3 -m pip install -e .

# 2. Link statusline, CLI wrapper, Rex hook, and /faiz-dash skill (add --wire-settings to auto-configure settings.json)
./install.sh --link --wire-settings   # use --copy for standalone copy without symlinks
```

Ensure `~/.local/bin` is in your `PATH`. `--wire-settings` safely backs up and merges `~/.gemini/antigravity-cli/settings.json` (preserving `stack_with_default`/`padding`, refusing corrupted JSON); or configure manually:

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.agents/scripts/statusline.sh"
  }
}
```

### Verify

```bash
faiz-dash doctor          # Check Python, bash/jq, TrueColor, Nerd Fonts, settings.json & caches
faiz-dash inspect         # Non-interactive Markdown report (with Pace / Forecast) from cache
faiz-dash inspect --live  # Run fresh probes and print Markdown report
faiz-dash config --show   # View or update ~/.agents/statusline_config.json via CLI flags
```

---

## CLI Reference

| Command | Description |
| :--- | :--- |
| `faiz-dash inspect [--live] [--json]` | Print sanitized Markdown (or JSON) snapshot of quotas, **Pace / Forecast**, burn, cloud/backoff, mailbox, and telemetry |
| `faiz-dash doctor [--markdown] [--json]` | Run 9-point environment & installation health check (TrueColor, Nerd Font glyphs, `settings.json`, caches) |
| `faiz-dash config` | Configure settings via CLI flags (`--style outline\|capsule\|...`, `--narrow-style auto\|outline\|capsule`, `--indicator`, `--density`, `--secondary`, `--theme`, `--lang`, `--quota-precision`, `--row-colors`, `--capsule-color <id>=<color>`, `--enable/--disable gce\|mailbox\|...`, `--show`, `--reset`) |
| `faiz-dash status` | Inspect snapshot cache ages and auto-launch flag status |
| `faiz-dash --once-json [--quota-only] [--no-pty]` | Run one-shot probe collection and emit combined JSON |
| `faiz-dash side \| dock` | Print archive guidance (`archive/tui_v1`) and close any lingering Rex split blocks |

---

## Configuration & Optional Cloud Extension

All settings live cleanly in `~/.agents/statusline_config.json` (zero config needed for local-only mode):

```json
{
  "language": "en",
  "style": "capsule",
  "narrow_style": "auto",
  "indicator": "ring",
  "density": "auto",
  "secondary_metric": "burn",
  "theme": "google",
  "color_mode": "row",
  "quota_precision": "exact",
  "row_colors": ["blue", "blue", "blue", "blue"],
  "modules": {
    "gce": true,
    "mailbox": false
  },
  "capsule_colors": {
    "context": "auto",
    "cache": "green",
    "claude": "yellow",
    "gcp": "blue",
    "gce": "red"
  },
  "control_center": {
    "side_ratio": 28,
    "dock_ratio": 22
  }
}
```

### Enabling GCP 60s Rate / GCE Spot / Colab / Drive Monitoring (Optional)

If your workflow runs on GCP Vertex AI (`AGY_ADC_AUTH=1`) or remote workers on Google Colab + Drive (`gdrive` CLI / `rclone`) + GCE Spot:
1. **Mode-Isolated GCP 60s Rate, Channel Burn & GCE REST Fast-Path (`AGY_ADC_AUTH=1`)**: When `AGY_ADC_AUTH=1` is active, `statusline.sh` omits Subscription Gemini/Claude quota capsules and skips `agy usage --json` probes (`--no-pty`), dedicating Col 4 to multi-process 60-second `GCP <TPM>·<RPM>r · <N>p` (or `GCP !ADC` on OAuth failure) stacked over channel-attributed 1h/24h GCP burn (`<proj_short|GCPΣ> <1h>/<24h>` via `ch_map` + `gcp_win`), while `CloudProbe` queries Compute Engine's `aggregated/instances` REST API via ADC to render the standalone `○ GCE Idle` / `▲ GCE 1·Spot(<uptime>)` capsule (even when Colab/Drive are unconfigured). Override thresholds via `FAIZ_GCP_TPM_WARN` (`1000000`), `FAIZ_GCP_TPM_ALERT` (`2000000`), `FAIZ_GCP_RPM_WARN` (`12`), `FAIZ_GCP_RPM_ALERT` (`20`), or `.cloud` in `statusline_config.json`.
2. **Control Plane (`google-colab-cli`)**: Authenticate `colab --auth=adc` (via `~/.config/gcloud/application_default_credentials.json` or `~/.config/colab-cli`) to surface live `colab_sessions_count`, `colab_gpu`, `CU:` compute-unit balance (`colab_balance_cu` / `colab_usage_rate`), and `colab_source` (`colab_cli` vs `drive` fallback) independently of Drive rate limits.
3. **Data Plane (`gdrive` CLI or `rclone`)**: Install `gdrive` CLI (auto-preferred when `FAIZ_DRIVE_BACKEND=auto`) or configure an `rclone` remote (e.g., `gdrive`) in `~/.config/rclone/rclone.conf`. Inspect output reports the active `drive_backend` (`gdrive` or `rclone`).
4. Customize `"cloud"` paths in `~/.agents/statusline_config.json` or via environment variables (`FAIZ_GCP_PROJECT`, `FAIZ_DRIVE_BACKEND=auto|gdrive|rclone`, `FAIZ_RCLONE_REMOTE`, `FAIZ_COLAB_STATUS_PATH`, `FAIZ_MAILBOX_ROOT`, `FAIZ_PROJECTS_ROOT`).
5. If neither GCP ADC, `colab` CLI, `gdrive` CLI, nor `rclone.conf` is configured, `CloudProbe` stays safely in `NOT_CONFIGURED` mode and `statusline.sh` hides cloud capsules automatically with zero error noise.

---

## Development & Tests

```bash
PYTHONPATH=src python3 -m unittest discover -s tests -v
```

GitHub Actions CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) verifies CLI packaging, shell syntax, and all 77 unit, integration, and continuous multi-width Property Sweep tests across Ubuntu & macOS.

## License

[MIT](LICENSE)
