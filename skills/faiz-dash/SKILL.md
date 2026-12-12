---
name: faiz-dash
description: Use when the user invokes /faiz-dash or asks inside a session to inspect Faiz quota/reset countdowns, 24h model burn, Cloud/GCE/Drive sync status, Mailbox tasks, APM telemetry, or configure statusline diagnostics via `faiz-dash inspect`, `doctor`, or `config`.
---

# Faiz Dash In-Session Skill

Provides zero-clutter, on-demand access to the Faiz Control Center diagnostics via in-chat CLI commands (legacy Textual TUI `side`/`dock` panes were archived to `archive/tui_v1`, git tag `pre-tui-archive-20261211`):

## Command Routing

Route based on user arguments or intent:

- **`/faiz-dash` (default / inspect cached snapshots)**
  Run:
  ```bash
  faiz-dash inspect
  ```
  Present the Markdown diagnostic output cleanly in your reply bubble.

- **`/faiz-dash live` (refresh probes first)**
  Run:
  ```bash
  faiz-dash inspect --live
  ```
  Wait for the probe snapshot to finish, then present the updated Markdown diagnostic report.

- **`/faiz-dash json`**
  Run:
  ```bash
  faiz-dash inspect --json
  ```
  Return or summarize the exact JSON payload fields requested.

- **`/faiz-dash doctor`**
  Run:
  ```bash
  faiz-dash doctor --markdown
  ```
  Present the redacted Markdown environment diagnostic table and highlight any failing or missing prerequisites.

- **`/faiz-dash status` / `/faiz-dash config`**
  Run `faiz-dash status` (cache freshness & auto-launch flag) or `faiz-dash config --help` to view/update `statusline_config.json`.

- **Legacy `side` / `dock` invocations**
  If requested, note that the Textual TUI (`side`/`dock`) was archived to `archive/tui_v1` (`pre-tui-archive-20261211`) and use `faiz-dash inspect` (or `faiz-dash inspect --live`) instead.

## Safety Rules

- Never print raw secrets or bypass backoff cooldowns; rely on `faiz-dash inspect` output which already applies `sanitize_for_json` and `cloud_backoff.json` cooldown reporting.
