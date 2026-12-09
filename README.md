# agent-statusline

统一管理并跨设备同步各类 AI Agent CLI 的底部状态栏（`statusline`），让 **Antigravity CLI (`agy`)**、**Claude Code (`claude`)**、**OpenAI Codex CLI (`codex`)**、**Grok CLI (`grok`)** 等工具在不同设备上保持一致的视觉风格与信息布局。

> [!NOTE]
> 项目当前处于初始化阶段，本文档定义整体目标、支持的 Agent 机制与规划结构，具体渲染脚本与跨设备安装工具将陆续补充。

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
| **Antigravity CLI** | `agy` | `~/.gemini/antigravity-cli/settings.json` (`statusLine`) | 自定义脚本（`stdin` JSON -> `stdout`） | 规划中 |
| **Claude Code** | `claude` | `~/.claude/settings.json` (`statusLine`) | 自定义脚本（`stdin` JSON -> `stdout`） | 规划中 |
| **OpenAI Codex CLI** | `codex` | `~/.codex/config.toml` (`[tui].status_line`) | 原生内置项列表（按相同信息顺序对齐） | 规划中 |
| **Grok CLI** | `grok` | `~/.grok/config.toml` (`[ui.status_line]`) | 自定义脚本（`command`）或原生内置项（`builtin`） | 规划中 |

## 规划目录结构

```text
agent-statusline/
├── AGENTS.md          # 给 AI Agents 阅读的仓库开发与维护规范
├── README.md          # 项目说明与使用指南
├── shared/            # 跨 Agent 复用的格式化、主题配色、Git 状态等公共逻辑
├── agents/
│   ├── agy/           # Antigravity CLI 适配脚本与配置模板
│   ├── claude/        # Claude Code 适配脚本与配置模板
│   ├── codex/         # Codex CLI 内置 status_line 配置片段
│   └── grok/          # Grok CLI 适配脚本与配置模板
├── scripts/           # 跨设备安装、配置合并、卸载与验证脚本
└── tests/             # 各 Agent 模拟 payload 与渲染测试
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
