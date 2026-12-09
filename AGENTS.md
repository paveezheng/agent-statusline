# AGENTS.md

本文件为在 `agent-statusline` 仓库中协作的 AI Coding Agents（如 `agy`、`claude`、`codex`、`grok` 等）提供项目背景、架构约定与工程规范。

## 1. 项目定位

`agent-statusline` 是一个专门用于统一管理和跨设备同步各类 AI Agent CLI 底部状态栏（statusline）配置与渲染脚本的项目。

核心目标：
- **多 Agent 统一体验**：为 `agy`（Antigravity CLI）、`claude`（Claude Code）、`codex`（OpenAI Codex CLI）、`grok`（Grok CLI）及后续新增的 Agent 提供尽量一致的信息布局、符号与配色风格。
- **跨设备一致同步**：通过版本控制 + 幂等安装/同步机制，在多台设备（Linux / macOS / WSL 等）间快速复现相同的 statusline。
- **非破坏性集成**：仅接管各 Agent 配置中与 statusline 相关的字段或配置节，绝不破坏用户的其他配置（模型偏好、权限、MCP、快捷键、认证信息等）。

## 2. 各 Agent Statusline 机制速查

各 Agent 对 statusline 的支持分为两类：**自定义命令模式（stdin JSON -> stdout）**与**原生内置项模式**。修改或新增实现前，务必先核对目标 Agent 最新官方文档，勿凭猜测编造字段名。

| Agent | 配置文件路径 | 配置字段 / 节 | 支持模式 | 关键约束 |
| --- | --- | --- | --- | --- |
| **Antigravity CLI (`agy`)** | `~/.gemini/antigravity-cli/settings.json` | `statusLine`（`type`, `command`, `padding`, `enabled`, `stack_with_default`） | 自定义命令（`stdin` JSON -> `stdout`） | 支持 ANSI 与多行；300ms 节流、5s 超时、连续失败 30 次自动禁用 |
| **Claude Code (`claude`)** | `~/.claude/settings.json` | `statusLine`（`type`, `command`, `padding`, `refreshInterval`） | 自定义命令（`stdin` JSON -> `stdout`） | 异步随会话事件更新，可选 `refreshInterval` 定时刷新 |
| **OpenAI Codex CLI (`codex`)** | `~/.codex/config.toml` | `[tui]` 下的 `status_line`、`status_line_use_colors` | 仅原生内置项数组 | 不支持外部命令脚本；通过内置 item 标识符数组控制展示项与顺序 |
| **Grok CLI (`grok`)** | `~/.grok/config.toml` | `[ui.status_line]`（`type`, `items` / `command`, `refresh_interval`） | 原生内置项（`builtin`）或自定义命令（`command`） | 仅从用户级配置读取自定义命令；支持 `disabled` 关闭 |

## 3. 推荐目录结构

随着功能逐步完善，仓库应保持如下清晰分层（按需创建，不要预先堆砌空文件）：

```text
agent-statusline/
├── AGENTS.md                 # Agent 协作规范（本文件）
├── README.md                 # 项目说明与使用文档
├── shared/                   # 跨 Agent 复用的渲染、配色、Git 信息与字段归一化逻辑
├── agents/                   # 按 Agent 划分的专属适配层
│   ├── agy/                  # Antigravity CLI 适配脚本 / 配置模板
│   ├── claude/               # Claude Code 适配脚本 / 配置模板
│   ├── codex/                # Codex CLI 的 [tui].status_line 配置片段与同步脚本
│   └── grok/                 # Grok CLI 的 [ui.status_line] 配置模板 / 适配脚本
├── scripts/                  # 安装、卸载、配置合并、跨设备同步与自检脚本
└── tests/                    # 各 Agent 的模拟 stdin JSON fixtures 与测试脚本
```

## 4. 设计与开发规范

### 4.1 信息展示一致性
- 优先统一所有 Agent 的核心展示维度及默认顺序（如：`工作目录 / Git 分支` · `当前模型` · `上下文占用` · `用量 / 限额 / 费用`）。
- 对于支持自定义脚本的 Agent（`agy`、`claude`、`grok`），尽量通过 `shared/` 公共渲染层统一输出格式，各 Agent 目录仅负责将各自专属的 `stdin` JSON schema 归一化为统一数据结构。
- 对于仅支持内置项列表的 Agent（如 `codex`），在其可用内置项范围内尽量对齐相同的展示维度与排列顺序。

### 4.2 非破坏性配置合并（强制）
- 更新 `~/.gemini/antigravity-cli/settings.json`、`~/.claude/settings.json`、`~/.codex/config.toml`、`~/.grok/config.toml` 时，**严禁整文件覆盖**。
- 必须先对原文件进行备份，再以结构化方式（JSON / TOML 解析器，而非脆弱的正则替换）仅更新 statusline 相关键或配置节。
- 安装与同步操作必须是**幂等**的：重复运行不得产生重复配置、损坏符号链接或丢失原有用户设置，同时应支持回滚/卸载。

### 4.3 性能、跨平台与安全降级
- **极速渲染**：statusline 会随会话事件高频触发。渲染脚本应保持毫秒级执行（目标 `< 100ms`），严禁在渲染路径中发起任何网络请求或执行耗时命令。
- **安全降级**：当 `stdin` 为空、JSON 缺字段、当前目录不是 Git 仓库或部分字段为 `null` 时，脚本必须优雅跳过缺失项并正常退出（exit code `0`），避免因报错导致 Agent 自动禁用 statusline。
- **跨设备可移植**：
  - 严禁硬编码特定设备的用户名、绝对路径（如 `/Users/alice/...` 或 `/root/...`）；统一使用 `$HOME`、动态定位仓库路径或配置化路径。
  - 尽量减少对非标第三方 CLI 工具的强依赖；如依赖 `jq` / `python3` / `node` 等工具，需在 `README.md` 明确说明并在脚本中提供清晰的检查或零依赖降级方案。
  - 统一使用 UTF-8 编码；可执行脚本必须带有合法 shebang 并保持 `chmod +x`。

### 4.4 安全与隐私边界
- 仓库内**严禁**提交任何真实用户的完整 `~/.claude/settings.json`、`~/.codex/config.toml`、`~/.grok/config.toml`、`~/.gemini/antigravity-cli/settings.json` 副本，以及任何 API Key、Token、凭据或隐私路径。
- 仅在仓库内保存最小化的配置片段模板、合并脚本和脱敏后的测试 fixture。

## 5. 验证与交付要求

在完成代码或脚本修改后，提交/交付前应执行以下验证：
1. **脚本渲染测试**：使用 `tests/` 中的模拟 JSON fixture 通过管道测试渲染脚本（例如 `cat tests/claude.json | ./agents/claude/statusline.sh`），至少覆盖：
   - 完整字段 payload
   - 空输入 / 空对象 `{}` / 缺失关键字段
   - 非 Git 目录与含空格/特殊字符的路径
   - 退出码必须为 `0`
2. **配置合并测试**：在临时目录（而非直接改写用户真实 home 配置）中验证安装/合并逻辑，确认：
   - 原有无关配置项完好保留
   - 输出 JSON / TOML 语法严格合法
   - 重复执行安装脚本结果完全一致（幂等）
3. **文档同步**：每当新增 Agent 支持、变更配置路径/字段、调整展示样式或更新安装方式时，必须同步更新 `README.md`（以及必要时更新本文件）。
