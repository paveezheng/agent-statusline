# agent-statusline

统一管理并跨设备同步各类 AI Agent CLI 的底部状态栏（`statusline`），让 **Antigravity CLI (`agy`)**、**Claude Code (`claude`)**、**OpenAI Codex CLI (`codex`)**、**Grok CLI (`grok`)** 等工具在不同设备上保持一致的视觉风格与信息布局。

> [!NOTE]
> 目前已完成 **`agy`（Antigravity CLI）**、**`claude`（Claude Code）**、**`codex`（OpenAI Codex CLI）** 与 **`grok`（Grok Build / Grok CLI）** 四类 Agent 的 statusline 模板、配置片段与测试验证；自动化跨设备安装器（`scripts/install.sh`）将随后补齐。

## 为什么需要这个项目

同时使用多个 AI Coding Agent 且在多台设备（macOS / Linux / WSL 等）间切换时，常见痛点包括：
- 每个 Agent 的状态栏配置位置、格式（JSON / TOML）和能力机制各不相同；
- 换一台新设备就需要重新手写或复制粘贴多套配置与脚本，很容易出现版本漂移；
- 不同 Agent 显示的目录、Git 分支、模型、上下文占比、额度等信息顺序和风格不统一。

`agent-statusline` 将所有 Agent 的 statusline 逻辑集中在一个 Git 仓库中管理，实现**一处修改、多 Agent 对齐、多设备同步**。

## 设计原则

- **统一信息布局**：尽量在所有 Agent 中保持一致的字段顺序与配色语义（如：`目录 / Git 分支` · `模型` · `上下文占用` · `用量 / 限额 / 费用`）。
- **非破坏性更新**：安装与同步脚本只精准更新各 Agent 配置文件里的 statusline 相关字段，自动备份原文件，不覆盖你的其他个性化设置。
- **快速且稳健**：状态栏渲染全程离线运行、毫秒级返回；面对空字段、非 Git 目录或版本差异时优雅降级，不报错不卡顿。
- **跨设备可移植**：不硬编码单机绝对路径，兼容多平台环境，支持重复执行（幂等）与一键回滚。

## 支持的 Agent

| Agent | CLI 命令 | 配置文件位置 | 集成方式 | 状态 |
| --- | --- | --- | --- | --- |
| **Antigravity CLI** | `agy` | `~/.gemini/antigravity-cli/settings.json` (`statusLine`) | 自定义脚本（`stdin` JSON -> `stdout`） | 已可用（[agents/agy/](./agents/agy/)） |
| **Claude Code** | `claude` | `~/.claude/settings.json` (`statusLine`) | 自定义脚本（`stdin` JSON -> `stdout`） | 已可用（[agents/claude/](./agents/claude/)） |
| **OpenAI Codex CLI** | `codex` | `~/.codex/config.toml` (`[tui].status_line`) | 原生内置项列表 | 已可用（[agents/codex/](./agents/codex/)） |
| **Grok Build / CLI** | `grok` | `~/.grok/config.toml` (`[ui.status_line]`) | 自定义脚本（`command`）或原生内置项（`builtin`） | 已可用（[agents/grok/](./agents/grok/)） |

## 目录结构

```text
agent-statusline/
├── AGENTS.md                        # 给 AI Agents 阅读的仓库开发与维护规范
├── README.md                        # 项目说明与使用指南
├── agents/
│   ├── agy/                         # Antigravity CLI 适配脚本、token 统计脚本与配置片段
│   │   ├── statusline.sh
│   │   ├── statusline-session-tokens.py
│   │   └── settings.snippet.json
│   ├── claude/                      # Claude Code 适配脚本、token 统计脚本与配置片段
│   │   ├── statusline.sh
│   │   ├── statusline-session-tokens.py
│   │   └── settings.snippet.json
│   ├── codex/                       # OpenAI Codex CLI 原生 [tui] status_line 配置片段
│   │   └── config.snippet.toml
│   └── grok/                        # Grok Build / CLI 适配脚本与配置片段
│       ├── statusline.sh
│       └── config.snippet.toml
└── tests/                           # 各 Agent 模拟 payload 与渲染/配置测试
    ├── agy.json
    ├── test_agy.sh
    ├── claude.json
    ├── test_claude.sh
    ├── test_codex.sh
    ├── grok.json
    └── test_grok.sh
```

> 后续将按需补充 `shared/` 公共渲染层与 `scripts/` 跨设备自动安装/同步脚本。

## Antigravity CLI (`agy`) 模板说明

`agents/agy/statusline.sh` 搭配同目录的 `agents/agy/statusline-session-tokens.py` 展示效果示例（宽屏单行，中/窄屏自动折行自适应）：

```text
~/C/agent-statusline main* +5 -2 ctx █░············· 9.7% tok 149k A 2 S 1 T 1 SB off tps 90.0    accept-edits Gemini 4 Neon (XHigh)
```

- **左侧信息**：Fish 风格路径首字母缩写（保留末级目录名）、Git 分支与脏标记（`*`）及未提交增删行数（`+N` / `-M`）。
- **状态统计**：15 段 Unicode 上下文进度条与百分比（`ctx`，反映当前焦点会话上下文占比）、全会话累计 token（`tok`，通过 `statusline-session-tokens.py` 增量解析主会话与全部 swarm worker / subagent transcript，含 `cache_read_tokens`、`CHECKPOINT` 压缩轮次与当前焦点会话实时流式输出增量，自动将聚焦在 worker 的视图回溯至 coordinator 汇总整组 swarm 用量并对 `fork` 复制历史去重，同时排除 `CANCELED` 轮次以对齐 AGY 原生口径；缺失 `python3` 或无本地 transcript 时优雅回退到 stdin `context_window` 统计）、非零时自动显示的 `A`（artifacts）/ `S`（subagents）/ `T`（tasks）、沙箱状态（`SB ON/off`）、以及仅基于当前焦点会话输出增量的纯生成吞吐速度（`tps`，不混入其他子 Agent 输出）。
- **右侧对齐**：当前执行模式（`default` / `auto` / `accept-edits` / `plan`）与当前模型名称，右对齐贴齐终端边缘。
- **运行依赖**：`bash`、`jq`（缺失时安全降级）、`python3`（可选，3.9+ 标准库，用于主会话 + swarm/subagent 精确 token 统计，缺失时自动回退 stdin 统计）、`git`（可选，用于分支与 diff 统计）。
- **可选环境变量**：
  - `STATUSLINE_TOKEN_MODE`：`tok` 统计口径，默认 `total`（含 `cache_read` / `cache_write` 全部 token），设为 `nocache`（不区分大小写）则仅统计 `input + output` 且不破坏共享缓存。
  - `AGY_BRAIN_DIR` / `STATUSLINE_AGY_BRAIN_DIR` / `AGY_DATA_DIR`：覆盖 AGY `brain/` 目录路径；未设置时自动从 `stdin.transcript_path` 推导（无 `conversation_id` 时亦可从中回退推导会话 ID），最后回退至 `~/.gemini/antigravity-cli/brain`。

### 手动启用（在 `install.sh` 完成前）

```bash
mkdir -p ~/.gemini/antigravity-cli
cp ./agents/agy/statusline.sh ~/.gemini/antigravity-cli/statusline.sh
cp ./agents/agy/statusline-session-tokens.py ~/.gemini/antigravity-cli/statusline-session-tokens.py
chmod +x ~/.gemini/antigravity-cli/statusline.sh ~/.gemini/antigravity-cli/statusline-session-tokens.py
```

然后在 `agy` 中运行 `/statusline ~/.gemini/antigravity-cli/statusline.sh`，或参考 [agents/agy/settings.snippet.json](./agents/agy/settings.snippet.json) 将 `statusLine` 字段合并到 `~/.gemini/antigravity-cli/settings.json`。

### 验证测试

```bash
./tests/test_agy.sh
```

## Claude Code (`claude`) 模板说明

`agents/claude/statusline.sh` 搭配同目录的 `agents/claude/statusline-session-tokens.py` 展示单行状态信息：

```text
agent-statusline (main +2 -1 ?1) Claude Opus xhigh ctx 24% 150K tok 100 t/s
```

- **目录与 Git 状态**：显示当前目录名、Git 分支（分离头指针自动回退短 SHA）、相对 `HEAD` 的增删行数（`+N -M`）与未跟踪文件数（`?K`）。
- **模型与推理深度**：显示当前模型名（缺失时回退 `Claude`）、推理强度（`effort.level`）或在开启思考模式时显示 `think`。
- **上下文与会话统计**：显示上下文占用百分比（缺失时自动按 `total_input_tokens / context_window_size` 兜底计算，支持 50%/80% 变色）；通过 `statusline-session-tokens.py` 增量解析 transcript JSONL（带偏移量与尾部校验字节缓存）汇总全会话 token（含 cache 读写）及近 5 轮输出速度（`t/s`）。
- **运行依赖**：`bash`、`jq`、`python3`（用于会话总 token 与 `t/s`，缺失时安全降级显示 `— tok`）、`git`（可选）。

### 手动启用

```bash
mkdir -p ~/.claude
cp ./agents/claude/statusline.sh ~/.claude/statusline.sh
cp ./agents/claude/statusline-session-tokens.py ~/.claude/statusline-session-tokens.py
chmod +x ~/.claude/statusline.sh ~/.claude/statusline-session-tokens.py
```

参考 [agents/claude/settings.snippet.json](./agents/claude/settings.snippet.json) 将 `statusLine` 字段合并到 `~/.claude/settings.json`。

### 验证测试

```bash
./tests/test_claude.sh
```

## OpenAI Codex CLI (`codex`) 模板说明

Codex CLI 仅支持通过 `~/.codex/config.toml` 的 `[tui]` 配置节启用内置状态栏项。仓库内 [agents/codex/config.snippet.toml](./agents/codex/config.snippet.toml) 启用了以下顺序与彩色输出：

```toml
[tui]
status_line = [
  "model-with-reasoning",
  "current-dir",
  "context-remaining",
  "context-window-size",
  "used-tokens",
  "session-id",
]
status_line_use_colors = true
```

### 手动启用

将 [agents/codex/config.snippet.toml](./agents/codex/config.snippet.toml) 中的 `status_line` 与 `status_line_use_colors` 合并到 `~/.codex/config.toml` 的 `[tui]` 节下（注意保留 `[tui]` 节下原有其他字段，勿整文件覆盖）。

### 验证测试

```bash
./tests/test_codex.sh
```

## Grok Build / CLI (`grok`) 模板说明

`agents/grok/statusline.sh` 以 `│` 分隔展示紧凑单行状态栏：

```text
agent-statusline │ ctx 42% │ 149k tok │ main +5 -1
```

- **目录与上下文**：显示末级目录名与上下文占用率（达到 `auto_compact_threshold_percent` 变黄、`>= 90%` 变红），缺失字段自动隐藏而非显示为 `0`。
- **会话 Token 与 Git 变更**：汇总 `session_input_tokens + session_output_tokens`；仅在检出分支时统计相对 `HEAD` 的增删行数以及未跟踪文本文件行数（自动跳过二进制文件与超 1 MiB 大文件，超过 400 个未跟踪文件时附加 `…`）。
- **低开销缓存**：`state` 事件触发时对 Git 统计缓存 3 秒，`refresh_interval` 定时刷新时强制重算；兼容 macOS 与 Linux `stat` 参数。
- **运行依赖**：`bash`、`jq`（缺失时安全退出）、`git`（可选）。

### 手动启用

```bash
mkdir -p ~/.grok
cp ./agents/grok/statusline.sh ~/.grok/statusline.sh
chmod +x ~/.grok/statusline.sh
```

参考 [agents/grok/config.snippet.toml](./agents/grok/config.snippet.toml) 将 `[ui.status_line]` 配置节合并到 `~/.grok/config.toml`。

### 验证测试

```bash
./tests/test_grok.sh
```

## 全量测试

```bash
./tests/test_agy.sh && ./tests/test_claude.sh && ./tests/test_codex.sh && ./tests/test_grok.sh
```

## 跨设备同步工作流（规划）

完成脚本与安装器实现后，预期在任意新设备上只需三步即可对齐所有 Agent 的 statusline：

1. 拉取仓库到本地：
   ```bash
   git clone <your-repo-url> ~/agent-statusline
   cd ~/agent-statusline
   ```
2. 执行安装脚本（支持全量检测本机已安装的 Agent，或仅同步指定 Agent）：
   ```bash
   # 示例（待实现）
   ./scripts/install.sh
   # 或指定单个/多个 Agent
   ./scripts/install.sh --agents agy,claude,codex,grok
   ```
3. 重启对应 Agent CLI 即可生效；后续调整样式后，在其他设备 `git pull` 并重新运行安装脚本即可同步。

## 扩展新的 Agent

如果要为新的 Agent CLI 添加 statusline 支持：
1. 调研该 Agent 的配置文件路径、statusline 支持模式（自定义脚本或内置项）及输入数据结构；
2. 在 `agents/<agent-name>/` 下添加适配器或配置模板，尽量复用 `shared/` 中的公共渲染逻辑；
3. 在 `tests/` 中补充脱敏后的测试 fixture 并验证正常与异常输入；
4. 将配置合并逻辑接入 `scripts/`，并同步更新 `README.md` 与 [AGENTS.md](./AGENTS.md)。

更多仓库约束、脚本性能要求与非破坏性配置合并规范，请参阅 [AGENTS.md](./AGENTS.md)。
