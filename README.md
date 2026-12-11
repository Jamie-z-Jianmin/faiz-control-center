# Faiz Control Center (`faiz-dash`)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Python 3.12+](https://img.shields.io/badge/Python-3.12%2B-3776ab.svg)](pyproject.toml)
[![Textual TUI](https://img.shields.io/badge/Textual-8.0%2B-green.svg)](https://textual.textualize.io/)

**Ultra-fast (`<80ms`) TrueColor `statusLine`, exact 2-decimal `/usage` quota sync, zero-clutter in-session diagnostic bubbles (`/faiz-dash`), and an on-demand Textual TUI Control Center built for [Antigravity CLI](https://antigravity.google) (`agy`).**

English | [简体中文](README.zh-CN.md)

![Faiz StatusLine Themes](docs/assets/hero-statusline-themes.png)

---

## Highlights

- **Zero-Latency Native `stdin` Quota Fast-Path + PTY `/usage` Fallback (`GEMINI MODELS` + `CLAUDE AND GPT MODELS`)**: Directly consumes native `agy` `stdin.quota` (`gemini-5h`, `gemini-weekly`, `3p-5h`, `3p-weekly`, `reset_in_seconds`) with zero PTY overhead when present (extending PTY background cooldown to `600s` for global burn/account metadata), and seamlessly falls back to the `flock`-guarded isolated PTY `/usage` probe (`20s` active / `180s` idle) when absent. Includes `stdin.terminal_width` priority over stale `$COLUMNS`, `reset_at_epoch + 60s` expiry auto-reset, and `weekly == 0` coupling so exhausted pools never misreport `100%` 5h capacity.
- **Sub-80ms Pure Bash + `jq` StatusLine**: Never blocks prompt rendering. Features a unified **deep slate-blue** palette with 6 visual styles (including full-width **`outline`** `[ ... ]` and frosted **`capsule`**) plus an independent **`narrow_style`** (`auto` | `outline` | `capsule`) override. Renders Col-4 stacked `Gemini + Claude` **`2×4` full-width water-fill** across wide/ultrawide (`>=155` cols, uncapped) and medium splits (`86–154` cols, with gentle 4-level compaction preserving bars and full labels cleanly across `120–132c`), and pairs split/mobile widths (`36–85` cols, keeping `80c` half-screen in rich `4×2` outline and locking `36c` fixed dual-column width below `46` cols) cleanly as `[Context, Gemini/GCP]` / `[Speed, Claude/GCP Burn]` over `[Cache, Colab]` / `[Session, GCE]`, with `Apple_Terminal` 16-color fallback and zero-noise cloud hiding.
- **Prompt Cache Hit & Live Token Speed (`t/s`)**: Reads only the trailing tail of the active session `transcript.jsonl` (with `stdin.context_window.current_usage` fallback before transcript flush) to surface Cache Hit %, 3m/4m TTL cooldown alerts, and real-time output generation speed (`t/s`).
- **Zero-Clutter On-Demand Inspection & Quota Pace Forecast**:
  - **In-chat Diagnostic Bubble (`/faiz-dash` / `faiz-dash inspect`)**: Outputs a clean Markdown summary of all quota buckets, reset countdowns, **burn Pace & Run-Out Forecast** (`Pace / Forecast` vs elapsed 5h/weekly window timeline), 24h per-model token burn, **OpenCode 3P pool & Google Flow L2 quota telemetry**, cloud/drive backoff & `colab_source` / `colab_gpu` / `drive_backend` telemetry, mailbox items, and read-only APM telemetry without occupying terminal width.
  - **Environment Health Check (`faiz-dash doctor`)**: Verifies Python runtime/packages, `bash`/`jq`, terminal TrueColor, Nerd Font capsule glyphs (` ● `), `statusline.sh` permissions, `agy settings.json` wiring, and snapshot cache ages (supports `--markdown` privacy-masked output & `--json`).
  - **On-Demand Rex Sidebar (`faiz-dash side`)**: Toggles a 28% vertical Textual sidebar in Rex (`--focus=false`) on demand (`q` or `faiz-dash side` to dismiss), with compact `Pace:` indicators inside `QuotaPanel`. Defaults to no permanent dock (`faiz-dash off`).
- **Bilingual Settings Studio (`faiz-dash config`)**: Interactive `en`/`zh` Textual config editor supporting **9 modules** (`gce` enabled by default, `mailbox` opt-in), **6 visual styles** (`capsule`, `outline`, `ghost`, `powerline`, `pill`, `minimal`), **`narrow_style`** (`auto`, `outline`, `capsule`), 5 themes (`google`, `nord`, `tokyo_night`, `catppuccin`, `custom`), **per-capsule color overrides (`capsule_colors`)** (`blue`, `green`, `yellow`, `red`, `slate`, `muted`, `auto`, supporting `gce`, `claude`, and `gcp` independently), row uniform palettes, `ring`/`bar` indicators, quota precision (`exact` 2dp / `1dp` / `int`), Rex split ratios, and live preview with **isolated scenario (`p`: Live / Normal / Limits / GCP / New) & width (`w`: Auto / 58c / 91c / 168c / 40c) cycling**.
- **Dual-Plane Cloud, Standalone GCE Pill, Isolated GCP 60s Rate & Worker Swarm Extension**: Decouples the `google-colab-cli` (`colab --auth=adc`) Control Plane (active sessions, GPU hardware, `CU:` compute-unit balance badge) and the standalone **GCE Spot / VM** capsule (`○ GCE Idle` / `▲ GCE 1·Spot(2h00m)` via Compute Engine REST API) from the Drive Data Plane, backed by an auto-selected `gdrive` CLI + `rclone` Drive gateway (`FAIZ_DRIVE_BACKEND=auto|gdrive|rclone`), **mode-isolated GCP ADC telemetry** (`AGY_ADC_AUTH=1` skips Subscription PTY probes and replaces Gemini/Claude quotas in StatusLine Col 4 with multi-process 60s `GCP <TPM>·<RPM>r · <N>p` / `GCP !ADC` over channel-attributed 1h/24h GCP burn `<proj_short|GCPΣ> <1h>/<24h>`), persistent exponential rate-limit backoff, and opt-in async mailbox job verification (`modules.mailbox: true`).

---

## TUI Control Center & Settings Studio

![Control Center Dock and Rex Sidebar](docs/assets/control-center-dock-side.png)

![Faiz Config Studio](docs/assets/config-studio.png)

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
    Cache --> Inspect["faiz-dash inspect (/faiz-dash skill)"]
    Cache --> TUI["FaizControlCenterApp (faiz-dash side / --dock)"]
```

---

## Quick Start (30 Seconds)

### Prerequisites
- **macOS or Linux** with Python **3.12+**, `bash`, and `jq`
- **Antigravity CLI** (`agy` on `PATH`)
- Optional: **Rex Terminal** (`rex` on `PATH`) for `faiz-dash side` / `dock` split panes; **`colab` CLI (`google-colab-cli`), `gdrive` CLI, `rclone`, or `gcloud`** only if using Colab/GCE/Drive cloud monitoring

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
faiz-dash config          # Open interactive settings TUI with scenario (p) & width (w) live preview
```

---

## CLI & Hotkey Reference

| Command | Description |
| :--- | :--- |
| `faiz-dash inspect [--live] [--json]` | Print sanitized Markdown (or JSON) snapshot of quotas, **Pace / Forecast**, burn, cloud/backoff, mailbox, and telemetry |
| `faiz-dash doctor [--markdown] [--json]` | Run 9-point environment & installation health check (TrueColor, Nerd Font glyphs, `settings.json`, caches) |
| `faiz-dash side` | Toggle on-demand right-split Textual sidebar inside Rex (`--focus=false`), or print native Terminal hint |
| `faiz-dash dock` | Toggle on-demand bottom 3-column Dock inside Rex |
| `faiz-dash config` | Launch interactive settings TUI (`p` cycle preview scenario, `w` cycle preview width; also supports CLI flags: `--style outline\|capsule\|...`, `--narrow-style auto\|outline\|capsule`, `--indicator`, `--density`, `--secondary`, `--theme`, `--lang`, `--quota-precision`, `--row-colors`, `--capsule-color <id>=<color>`, `--enable/--disable gce\|mailbox\|...`, `--side-ratio`, `--auto-dock on\|off`, `--show`, `--reset`) |
| `faiz-dash off` / `on` / `status` | Disable/enable startup auto-dock (`~/.agents/cache/dash_disabled`) and inspect cache ages |
| `faiz-dash --once-json [--quota-only] [--no-pty]` | Run one-shot probe collection and emit combined JSON |
| `faiz-dash --preset 1 \| 2` | Open full-terminal TUI directly in horizontal Dock (`1`) or vertical Sidebar (`2`) |

### In-TUI Keybindings (`faiz-dash` / `faiz-dash side`)

- `Tab` / `Shift+Tab`: Focus next / previous panel
- `1` / `2`: Switch Horizontal Dock (`1`) / Vertical Sidebar (`2`)
- `m`: Zoom / unzoom focused panel
- `[` / `]`: Adjust panel width/height weight (`-0.1fr` / `+0.1fr`)
- `v` / `0` / `!` `@` `#`: Toggle panel visibility or restore all
- `s`: Swap focused panel position
- `u` / `r`: Force-refresh Usage (`/usage`) or Cloud/Mailbox probes
- `q`: Quit pane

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

GitHub Actions CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) verifies shell syntax, `styles.tcss` wheel packaging, and all 81 unit/integration/Textual Pilot tests across Ubuntu & macOS.

## License

[MIT](LICENSE)
