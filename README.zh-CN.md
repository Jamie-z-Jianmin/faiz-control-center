# Faiz Control Center (`faiz-dash`)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Python 3.12+](https://img.shields.io/badge/Python-3.12%2B-3776ab.svg)](pyproject.toml)
[![Textual TUI](https://img.shields.io/badge/Textual-8.0%2B-green.svg)](https://textual.textualize.io/)

**专为 [Antigravity CLI](https://antigravity.google) (`agy`) 打造的极速 (`<80ms`) TrueColor 状态栏、两位小数 `/usage` 实时配额同步、无占屏对话气泡诊断 (`/faiz-dash`) 与按需 Textual 控制台。**

[English](README.md) | 简体中文

![Faiz StatusLine Themes](docs/assets/hero-statusline-themes.png)

---

## 核心特性

- **零延迟原生 `stdin` 配额快路径 + PTY `/usage` 双重保障（`GEMINI MODELS` + `CLAUDE AND GPT MODELS`）**：当 `agy` 通过 `stdin.quota` 注入实时配额时直接零开销解析 `remaining_fraction` 与 `reset_in_seconds`（自动将后台 PTY 轮询冷却拉长至 `600s`，仅用于补充 1h/24h 全域消耗）；否则无缝回退至隔离 PTY 探针（活跃 `20s` / 空闲 `180s`，带 `flock` 与动态尾帧收敛）。内置 `stdin.terminal_width` 优先识别、`reset_at_epoch + 60s` 过期自动重设与 `weekly == 0` 耦合归零保护。
- **`<80ms` 纯 Bash + `jq` 热路径渲染**：永不阻塞输入提示符。采用统一**深石板蓝**默认视觉，支持 **6 种胶囊风格**（含全宽统一 **`outline`** `[ ... ]` 框线与 **`capsule`** 磨砂胶囊）及独立窄屏 **`narrow_style`**（`auto` | `outline` | `capsule`）开关：第 4 栏垂直对齐 `Gemini + Claude` 的 **`2×4` 全宽矩阵**覆盖宽/超宽屏（`>=155` 列）与中屏分屏（`86–154` 列，引入温和 4 级渐进紧缩，在 `120–132` 列下完整保留进度条与全称标签）；窄屏分屏与手机端（`36–85` 列，将 `80` 列半屏稳锁富遥测 `4×2`，`<46` 列锁定 `36c` 固定双栏零飘移）统一按 `[Context, Gemini/GCP]` / `[Speed, Claude/GCP Burn]` + 分隔线 + `[Cache, Colab]` / `[Session, GCE]` 成对重排，并支持 `Apple_Terminal` 16 色降级与零噪音隐藏。
- **Prompt Cache 命中率与实时输出速率 (`t/s`)**：仅增量读取当前会话 `transcript.jsonl` 尾行（未落盘前自动以 `stdin.context_window.current_usage` 兜底计算 Cache %），实时呈现缓存命中率、3m/4m TTL 冷却预警与真实输出速度 (`t/s`)。
- **零常驻挤压的双通道检视与配额步速预测**：
  - **会话内气泡式诊断（`/faiz-dash` / `faiz-dash inspect`）**：不占用终端列宽，输出配额分组与重置倒计时、**配额燃烧步速与耗尽预测（`Pace / Forecast`）**、24 小时各模型 Token Burn、**OpenCode 3P 池与 Google Flow L2 额度遥测**、Cloud/Drive 退避与 `colab_source` / `colab_gpu` / `drive_backend` 遥测、Mailbox 队列核验与只读 APM 遥测摘要。
  - **一键环境体检（`faiz-dash doctor`）**：检测 Python 运行时、依赖包、`bash`/`jq`、TrueColor 支持、Nerd Font 胶囊字形（` ● `）、`statusline.sh` 权限、`agy settings.json` 接线与缓存健康度（支持 `--markdown` 隐私脱敏输出与 `--json`）。
  - **Rex 按需右侧边栏（`faiz-dash side`）**：在 Rex 内一键开关右侧 28% 宽度实时看板（`--focus=false` 不抢焦点，并在 `QuotaPanel` 内显示精简 `Pace:` 提示；按 `q` 或再次执行 `faiz-dash side` 关闭），默认关闭启动自动 Dock（`faiz-dash off`）。
- **中英双语设置工作室（`faiz-dash config`）**：交互式配置 **9 个信息模块**（新增独立 `gce` 胶囊默认开启、`mailbox` 默认转为按需开启）、**6 种视觉风格**（`capsule` / `outline` / `ghost` / `powerline` / `pill` / `minimal`）、**分屏/窄屏风格（`narrow_style`: `auto` / `outline` / `capsule`）**、5 套主题配色、**按胶囊独立覆盖配色（`capsule_colors` / `--capsule-color`，独立支持 `gce`、`claude` 与 `gcp`）**、行统一配色（`row_colors`）、`ring`/`bar` 指示器、配额精度（`exact` 2 位 / `1dp` / `int`）及 Rex 分屏比例；预览区支持按 `p` 切换独立测试场景与按 `w` 切换目标列宽。
- **双平面云算力、独立 GCE 胶囊、双通道隔离 GCP 60s 速率与异步队列扩展**：将 `google-colab-cli`（`colab --auth=adc`）控制平面与**独立 `GCE` 虚机/Spot 胶囊**（`○ GCE Idle` / `▲ GCE 1·Spot(2h00m)`，由 Compute Engine REST API 直连驱动）从 Drive 数据平面解耦，支持 `gdrive` CLI 与 `rclone` 双后端自动优选；集成 **`faiz` / `faiz gcp` 双通道隔离监控**（`AGY_ADC_AUTH=1` 下隐藏订阅胶囊并展示 60s `GCP <TPM>·<RPM>r · <N>p` / `GCP !ADC` 与 GCP 1h/24h 归因消耗），以及按需开启（`--enable mailbox`）的队列任务诊断。

---

## TUI 控制中心与设置工作室

![Control Center Dock and Rex Sidebar](docs/assets/control-center-dock-side.png)

![Faiz Config Studio](docs/assets/config-studio.png)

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
    Cache --> Inspect["faiz-dash inspect (/faiz-dash 技能)"]
    Cache --> TUI["FaizControlCenterApp (faiz-dash side / --dock)"]
```

---

## 30 秒快速上手

### 环境依赖
- **macOS 或 Linux**，Python **3.12+**、`bash`、`jq`
- **Antigravity CLI**（`agy` 位于 `PATH`）
- 可选：**Rex Terminal**（支持 `faiz-dash side` / `dock` 按需分屏）；仅需监控 Colab/GCE/Drive 时才需要 **`colab` CLI（`google-colab-cli`）、`gdrive` CLI、`rclone` 或 `gcloud`**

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
faiz-dash config          # 打开支持多场景 (p) 与多宽度 (w) 实时预览的设置中心
```

---

## 常用指令与快捷键

| 指令 | 作用 |
| :--- | :--- |
| `faiz-dash inspect [--live] [--json]` | 非交互式输出配额、**Pace / Forecast 耗尽预测**、24h Burn、云端退避、Mailbox 与 APM 遥测报告 |
| `faiz-dash doctor [--markdown] [--json]` | 运行 9 项安装与环境体检（Python、`bash`/`jq`、TrueColor、字形、配置与缓存） |
| `faiz-dash side` | 在 Rex 中按需打开/关闭右侧边栏（保持主对话焦点；非 Rex 终端会提示替代方案） |
| `faiz-dash dock` | 在 Rex 中按需打开/关闭底部三栏 Dock |
| `faiz-dash config` | 启动设置 UI（按 `p` 切换预览场景、`w` 切换预览宽度；亦支持 CLI 参数：`--style outline\|capsule\|...`、`--narrow-style auto\|outline\|capsule`、`--enable/--disable gce\|mailbox\|...`、`--indicator`、`--density`、`--secondary`、`--theme`、`--lang zh\|en`、`--quota-precision exact\|1dp\|int`、`--row-colors`、`--capsule-color <id>=<color>`、`--side-ratio`、`--auto-dock on\|off`、`--show`、`--reset`） |
| `faiz-dash off` / `on` / `status` | 关闭/开启新会话自动弹出底部 Dock（`~/.agents/cache/dash_disabled`）及查看缓存状态 |
| `faiz-dash --once-json [--quota-only] [--no-pty]` | 单次采集快照并输出脱敏 JSON |
| `faiz-dash --preset 1 \| 2` | 在当前终端直接以横排 Dock (`1`) 或竖排侧栏 (`2`) 启动全屏 TUI |

### TUI 面板快捷键

- `Tab` / `Shift+Tab`：切换焦点面板
- `1` / `2`：切换横排 Dock / 竖排侧栏视图
- `m`：放大 / 还原当前焦点面板
- `[` / `]`：微调当前面板占比（`-0.1fr` / `+0.1fr`）
- `v` / `0` / `!` `@` `#`：隐藏或恢复面板
- `s`：交换面板顺序；`u` / `r`：手动刷新配额或云端探针；`q`：退出关闭分屏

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

[GitHub Actions CI](.github/workflows/ci.yml) 在 Ubuntu 与 macOS 上自动校验 Shell 语法、`styles.tcss` 打包完整性以及全部 81 项单元与 Textual Pilot 集成测试。采用 [MIT License](LICENSE) 开源。
