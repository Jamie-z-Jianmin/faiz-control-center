# Faiz Control Center (`faiz-dash`)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Python 3.12+](https://img.shields.io/badge/Python-3.12%2B-3776ab.svg)](pyproject.toml)
[![Textual TUI](https://img.shields.io/badge/Textual-8.0%2B-green.svg)](https://textual.textualize.io/)

**专为 [Antigravity CLI](https://antigravity.google) (`agy`) 打造的极速 (`<80ms`) Geometry-First 响应式 TrueColor 状态栏、两位小数 `/usage` 实时配额同步与零占屏 CLI 诊断工具 (`/faiz-dash` inspect & doctor)。**

[English](README.md) | 简体中文

![Faiz StatusLine Themes](docs/assets/hero-statusline-themes.png)

---

## 核心特性

- **零延迟原生 `stdin` + `agy usage --json` 配额快路径 + PTY `/usage` 兜底（`GEMINI MODELS` + `CLAUDE AND GPT MODELS`）**：当 `agy` 通过 `stdin.quota` 注入实时配额时零开销解析 `remaining_fraction` 与 `reset_in_seconds`，后台由原生 `agy usage --json`（兼容 100% 满额省略 `reset_time`）与隔离 PTY 探针（活跃 `20s` / 空闲 `180s`，带 `flock`）协同；内置 `stdin.terminal_width` 优先识别、`reset_at_epoch + 60s` 过期重设与 `weekly == 0` 耦合归零保护。
- **`<80ms` Geometry-First 连续响应式矩阵网格（`bash` + `jq`）**：永不阻塞输入提示符。采用统一**深石板蓝**默认视觉，支持 **6 种胶囊风格**与独立窄屏 **`narrow_style`**（`auto` | `outline` | `capsule`）开关；**彻底消除 `36c` 固定宽度死锁**，在 `30–300+` 全列宽区间连续自适应 `1–9` 颗胶囊：宽屏与 `2×3`/`2×4` 模式按 `cols * 20` 几何门槛自动撑满全宽并保留完整标题（`Context`、`Speed`，GCP `2×3` 同步将 `Burn` 置右并展示进程数 `<N>p` 与项目简称）；三分屏（`45c`）/四分屏（`35c`）连续折叠为统一 3 行 `3×2`（移除不对称 `1+2` 分隔线），并通过单格预算回升器 `fit_cell_to_budget` 自动还原 `Speed`/`Spd`/`Sp` 与 `Cache`/`Cch`，绝不浪费留白。
- **Prompt Cache 命中率与实时输出速率 (`t/s`)**：仅增量读取当前会话 `transcript.jsonl` 尾行（未落盘前自动以 `stdin.context_window.current_usage` 兜底计算 Cache %），实时呈现缓存命中率、3m/4m TTL 冷却预警与真实输出速度 (`t/s`)。
- **零占屏双通道检视与配额步速预测**：
  - **会话内气泡式诊断（`/faiz-dash` / `faiz-dash inspect`）**：不占用终端列宽，输出配额分组与重置倒计时、**配额燃烧步速与耗尽预测（`Pace / Forecast`）**、24 小时各模型 Token Burn、**OpenCode 3P 池与 Google Flow L2 额度遥测**、Cloud/Drive 退避与 `colab_source` / `colab_gpu` / `drive_backend` 遥测、Mailbox 队列核验与只读 APM 遥测摘要。
  - **一键环境体检（`faiz-dash doctor`）**：检测 Python 运行时、依赖包、`bash`/`jq`、TrueColor 支持、Nerd Font 胶囊字形（` ● `）、`statusline.sh` 权限、`agy settings.json` 接线与缓存健康度（支持 `--markdown` 隐私脱敏输出与 `--json`）。
  - **旧版 Textual TUI 归档**：旧版交互式 TUI（`side`/`dock`）已归档至 [`archive/tui_v1/`](archive/tui_v1)（`git tag: pre-tui-archive-20261211`），全面轻量化聚焦无占屏 CLI 诊断与高速状态栏。
- **中英双语 CLI 配置工具（`faiz-dash config`）**：支持全 CLI 参数配置 **9 个信息模块**（关闭 `colab`/`gce`/`mailbox` 时自动跳过后台云端轮询）、**6 种视觉风格**、**分屏/窄屏风格（`narrow_style`）**、5 套主题配色、**按胶囊独立覆盖配色（`capsule_colors` / `--capsule-color`）**、行统一配色、`ring`/`bar` 指示器与配额精度（`exact` 2 位 / `1dp` / `int`）。
- **双平面云算力、独立 GCE 胶囊与双通道隔离 GCP 60s 速率**：将 `google-colab-cli`（`colab --auth=adc`）控制平面与**独立 `GCE` 虚机/Spot 胶囊**（`○ GCE Idle` / `▲ GCE 1·Spot(2h00m)`，由 Compute Engine REST API 直连驱动）从 `gdrive` CLI / `rclone` 数据平面解耦；集成 **`faiz` / `faiz gcp` 双通道隔离监控**（`AGY_ADC_AUTH=1` 下隐藏订阅胶囊，6 胶囊 `2×3` 依次展示 `GCP <TPM>·<RPM>r · <N>p`、`项目简称 1h/24h` 与右下角 `Burn`）。

---

## 会话内 CLI 诊断与健康体检（`inspect` & `doctor`）

![Faiz Control Center CLI 诊断](docs/assets/inspect-doctor-cli.png)

*（旧版 Textual TUI Dock / 侧边栏源码保留于 [`archive/tui_v1/`](archive/tui_v1)，标签 `pre-tui-archive-20261211`。）*

---

## 系统架构

```mermaid
flowchart LR
    Agy["agy CLI 会话"] -->|"statusLine JSON stdin"| SL["scripts/statusline.sh (<80ms)"]
    Transcript["transcript.jsonl 尾行"] -->|"Cache 命中, TTL, t/s"| SL
    SL -->|"毫秒级只读"| Cache["~/.agents/cache/*.json"]
    SL -.->|"活跃 20s / 空闲 180s (--quota-only)"| Daemon["faiz-dash --once-json"]
    Daemon -->|"PTY Within-each-group + rfind() + flock"| Usage["UsageProbe (/usage)"]
    Daemon -->|"控制平面 (colab --auth=adc)"| Colab["ColabCliGateway"]
    Daemon -->|"数据平面 (gdrive / rclone)"| Cloud["CloudProbe + MailboxProbe"]
    Usage --> Store["StateStore (密钥脱敏)"]
    Colab --> Store
    Cloud --> Store
    Store --> Cache
    Cache --> Inspect["faiz-dash inspect / doctor (/faiz-dash 技能)"]
    Archive["archive/tui_v1/ (旧版 TUI 归档, pre-tui-archive-20261211)"]
```

---

## 30 秒快速上手

### 环境依赖
- **macOS 或 Linux**，Python **3.12+**、`bash`、`jq`
- **Antigravity CLI**（`agy` 位于 `PATH`）
- 可选：仅需监控 Colab/GCE/Drive 时才需要 **`colab` CLI（`google-colab-cli`）、`gdrive` CLI、`rclone` 或 `gcloud`**

### 安装步骤

#### 一行命令自动安装（macOS & Linux）

```bash
curl -fsSL https://faiz-control-center.pages.dev/install.sh | bash
# 可选：自动安全写入 ~/.gemini/antigravity-cli/settings.json
curl -fsSL https://faiz-control-center.pages.dev/install.sh | FAIZ_WIRE_SETTINGS=1 bash
```

*（Cloudflare Pages 全球边缘节点加速；GitHub 备用源：`https://raw.githubusercontent.com/Jamie-z-Jianmin/faiz-control-center/main/docs/site/install.sh`）*

#### 手动 / 开发模式安装

```bash
git clone https://github.com/Jamie-z-Jianmin/faiz-control-center.git
cd faiz-control-center

# 1. 安装 Python 包与 Textual 依赖（建议在虚拟环境或 pipx 中执行）
python3 -m pip install -e .

# 2. 软链脚本与技能，并安全合并 settings.json（可传 --copy 独立安装）
./install.sh --link --wire-settings
```

确认 `~/.local/bin` 已加入 `PATH`。`--wire-settings` 会在修改前备份 `.bak.*`、校验 JSON 合法性并保留 `stack_with_default`/`padding` 等字段；如需手动配置 `~/.gemini/antigravity-cli/settings.json`：

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.agents/scripts/statusline.sh"
  }
}
```

### 快速验证

```bash
faiz-dash doctor          # 9 项运行环境、TrueColor、Nerd Font、settings.json 与缓存体检
faiz-dash inspect         # 读取缓存输出含 Pace / Forecast 的 Markdown 诊断报告
faiz-dash inspect --live  # 立即触发最新探针后输出诊断报告
faiz-dash config --show   # 查看或通过 CLI 参数更新 statusline_config.json
```

---

## 常用指令参考

| 指令 | 作用 |
| :--- | :--- |
| `faiz-dash inspect [--live] [--json]` | 非交互式输出配额、**Pace / Forecast 耗尽预测**、24h Burn、云端退避、Mailbox 与 APM 遥测报告 |
| `faiz-dash doctor [--markdown] [--json]` | 运行 9 项安装与环境体检（Python、`bash`/`jq`、TrueColor、字形、配置与缓存） |
| `faiz-dash config` | CLI 参数配置（`--style outline\|capsule\|...`、`--narrow-style auto\|outline\|capsule`、`--enable/--disable gce\|mailbox\|...`、`--indicator`、`--density`、`--secondary`、`--theme`、`--lang zh\|en`、`--quota-precision exact\|1dp\|int`、`--row-colors`、`--capsule-color <id>=<color>`、`--show`、`--reset`） |
| `faiz-dash status` | 查看快照缓存时间与自动启动标志状态 |
| `faiz-dash --once-json [--quota-only] [--no-pty]` | 单次采集快照并输出脱敏 JSON |
| `faiz-dash side \| dock` | 输出 `archive/tui_v1` 归档提示并清理残留 Rex 分屏格 |

---

## 配置与可选云端扩展

所有配置保存在 `~/.agents/statusline_config.json`（纯本地模式零配置即可开箱使用）。若你有 GCP Vertex AI（`AGY_ADC_AUTH=1`）或 Colab / Drive (`gdrive` CLI / `rclone`) / GCE Spot 监控需求：
1. **GCP 隔离通道 60s TPM/RPM、通道归因消耗与 GCE REST 直连（`AGY_ADC_AUTH=1`）**：开启 `AGY_ADC_AUTH=1` 后，`statusline.sh` 跳过 `agy usage --json`（`--no-pty`）并隐藏订阅 Gemini/Claude 配额胶囊，第 4 列专职展示基于 `gcp_win` 多进程汇总的 `GCP <TPM>·<RPM>r · <N>p`（OAuth 失效时告警 `GCP !ADC`）与基于 `ch_map` 字节偏移归因的 GCP 1h/24h 净消耗（`<proj_short|GCPΣ> <1h>/<24h>`）；`CloudProbe` 亦通过 ADC 直连 Compute Engine REST API 在 StatusLine 独立胶囊中展示 `○ GCE Idle` / `▲ GCE 1·Spot(<时长>)`（即使未配置 Colab/Drive 也可独立告警）。可通过环境变量 `FAIZ_GCP_TPM_WARN`（`1000000`）、`FAIZ_GCP_TPM_ALERT`（`2000000`）、`FAIZ_GCP_RPM_WARN`（`12`）、`FAIZ_GCP_RPM_ALERT`（`20`）或 `statusline_config.json` `.cloud` 覆写阈值。
2. **控制平面（`google-colab-cli`）**：完成 `colab --auth=adc` 授权（存在 ADC 或 `~/.config/colab-cli`）后，即可独立于 Drive 限流实时采集活跃会话数、GPU 型号（`colab_gpu`）、`CU:` 算力单元余额（`colab_balance_cu` / `colab_usage_rate`）及来源标记 `colab_source`（`colab_cli` 或 `drive` 回退）。
3. **数据平面（`gdrive` CLI / `rclone`）**：配置 `gdrive` CLI（`FAIZ_DRIVE_BACKEND=auto` 下自动优先）或在 `~/.config/rclone/rclone.conf` 中配置目标 remote（默认 `gdrive`），并在遥测中透出当前生效的 `drive_backend`（`gdrive` 或 `rclone`）。
4. 通过 `~/.agents/statusline_config.json` 的 `"cloud"` 字段或环境变量（`FAIZ_GCP_PROJECT`、`FAIZ_DRIVE_BACKEND=auto|gdrive|rclone`、`FAIZ_RCLONE_REMOTE`、`FAIZ_COLAB_STATUS_PATH`、`FAIZ_MAILBOX_ROOT`、`FAIZ_PROJECTS_ROOT`）覆盖路径与后端；未配置 GCP ADC、`colab` CLI、`gdrive` CLI 与 `rclone.conf` 时系统保持 `NOT_CONFIGURED` 零告警降级。

---

## 测试与开源协议

```bash
PYTHONPATH=src python3 -m unittest discover -s tests -v
```

[GitHub Actions CI](.github/workflows/ci.yml) 在 Ubuntu 与 macOS 上自动校验 CLI 安装入口、Shell 语法以及全部 77 项单元、集成与连续多宽度属性扫描测试。采用 [MIT License](LICENSE) 开源。
