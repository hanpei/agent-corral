# 安装与接入（由 agent 执行）

用户让你安装 agent-corral 时，在目标项目里按顺序执行。也可以照此手动安装。

- 任一步失败或输出 `BLOCK`：停下，把原始输出和建议告诉用户。不要覆盖、删除、强制执行或用 `sudo` 绕过。
- 默认只问用户 profile 中无法从项目确认的内容和第 4 步的授权。可选的技能链接需另获同意。
- 不改 shell 配置、dotfiles、全局规则和 Herdr 模板，不 push，不启动其他 agent。
- 用户只要安装、不接入项目时，做完第 2 步即可。

## 1. 检查环境

- 必需：`git`、`bash`、`python3`、`shasum`；缺少时停下，由用户安装。
- `~/.local/bin` 应在 `PATH` 中；不在时继续，并在最后告诉用户如何加入。
- `hc`（`herdr-core`）是 `corral-lead`/`corral-orchestrator`/`corral-spawn`/`corral-status`/`corral-teardown` 的依赖。模板列表（带 `--dir` 时除外）和所有模板写操作也需要它。编辑 Codex 模板还需 `codex debug models`。安装时缺少这些工具可以继续，在最后汇报。
- 当前目录应是目标项目的主 checkout，不是 linked worktree。

## 2. 安装稳定副本

工具和规则从独立的稳定副本 `~/.local/share/agent-corral` 运行。不要从开发主仓或任务 worktree 安装，否则开发中的改动会立刻影响正在使用的工具。

**副本原本就存在**：确认它是真实目录而不是软链（否则可能指向开发主仓），`origin` 指向 `hanpei/agent-corral`（HTTPS 或 SSH 地址均可；是 fork 时请用户确认）且工作区干净，沿用当前提交，不要顺手更新（其他项目可能有活跃批次）。

**副本不存在，或刚按用户给的命令克隆**：使用默认分支的最新提交；用户指定了提交时，先检出那个提交。

```sh
[ -e ~/.local/share/agent-corral ] || [ -L ~/.local/share/agent-corral ] ||
  git clone https://github.com/hanpei/agent-corral.git ~/.local/share/agent-corral
```

然后在该提交上跑通测试，再安装；测试失败就不会安装：

```sh
(
  cd ~/.local/share/agent-corral || exit 1
  for t in tests/test-*.sh; do "$t" || exit 1; done
  ./install.sh && git rev-parse HEAD
)
```

不带参数的 `install.sh` 只把 `bin/corral-*` 软链到 `~/.local/bin/`。同名条目指向别处时 `BLOCK`。从 linked worktree 安装或 `~/.local/bin` 被重定向时，命令和技能安装都会 `BLOCK`。记下输出的 SHA。

**可选的技能链接**会改动用户 HOME 下的技能目录，须先征得用户同意。获准后在稳定副本运行 `./install.sh --link-skills [DIR...]`。这一步不安装命令。省略 DIR 时，只在已存在的 `~/.agents`（Codex）、`~/.claude`（Claude Code）、`~/.gemini/antigravity-cli`（Antigravity CLI）下按需创建并使用 `skills/`。指定 DIR 时只用列出的技能目录。

每个含 `SKILL.md` 的 `skills/*/` 目录都会按原名链接到目标目录。已有同名链接指向本副本时沿用，其他同名条目一律列出并跳过。自定义目录里的链接需手动移除。

## 3. 准备项目文件（先不提交）

1. 项目已有 `docs/agents/workflow-profile.md` 或 `docs/agents/orchestration.md` 时，在原文件上补齐，不要覆盖；否则把稳定副本的 `templates/project-profile.md` 复制为 `docs/agents/workflow-profile.md`。
2. 保留单独一行 `agent-corral: enabled`，再根据项目文档、脚本和 CI 配置逐项填写。没有的写“无”，不能确认的一次性问用户，不要猜。worktree 根放在仓库外，建议 `<仓库上级目录>/worktrees/<仓库名>/`。
3. 在项目的 `AGENTS.md` 中追加（没有就新建），路径换成实际使用的 profile：

   ```md
   - 默认单会话。仅当用户明确要求 Herdr 编排时，读取 `~/.local/share/agent-corral/workflow.md` 和 `docs/agents/workflow-profile.md`。
   ```

公开仓库不要写入含用户名的本机绝对路径或其他私有信息，用 `<worktrees>` 这类占位符，实际值放仓外。

## 4. 请用户确认，然后启用

在回复中贴出完整 diff（不要只给文件链接或摘要），并一次性请求授权：提交这些文件，以及安装 Git hook。hook 只防 linked worktree 误动 `main` 与 `integration/*`，不影响主 checkout；它是防误操作护栏，不是安全边界。

获准后，按项目惯例只提交这些文件，再在项目根目录执行：

```sh
~/.local/bin/corral-ref-guard install
```

项目已有内容不同的同名 hook，或设置了 `core.hooksPath` 时会 `BLOCK`，需要项目所有者手动接入。

## 5. 汇报

告诉用户：稳定副本的 SHA、提交 SHA、hook 的 `PASS` 输出、缺少的依赖，以及接下来的两步：

1. 在项目主仓分别打开将使用的 Agent，由用户确认目录信任。不要用 `hc send` 代替：它会自动确认 Codex 的信任框。各角色的权限与已知风险见 `README.md` 的“Agent 权限与沙箱”。
2. 按 `README.md` 的“开始一批任务”启动 Orchestrator，用一个小 ticket 试跑派发、核验、快进与清理。

## 可选：维护 hc 模板

`corral-templates` 在宿主会话独立运行，无需项目接入。`install.sh` 不安装模板。修改模板会影响所有项目下一次使用同名模板的派发。批次内的 agent 禁止运行 `install-examples`、`edit`、`set`。Lead 仅在用户明确要求、所有项目都没有活跃批次并暂停新派发时执行这些写操作。

先查看 [五个示例](templates/hc/)，核对目标目录和软链指向。`advisor` 只读、不联网。`researcher` 可联网，启动时将工作目录设为委托指定的仓外调研目录，只允许写该目录。

模板目录跟随 herdr-core 配置目录。macOS 和 Linux 默认用 `${XDG_CONFIG_HOME:-$HOME/.config}/herdr-core/templates`，Windows 用 `%APPDATA%\herdr-core\templates`（agent-corral 不支持 Windows）。可在任一子命令后加 `--dir D` 指定目录。

建议用自己的版本库管理模板。迁移前先备份原文件和 `hc templates --json` 的输出。在模板目录中**逐个文件**软链到版本库。不要软链整个目录，否则 `.bak` 等文件也会进版本库。`corral-templates edit` 和 `set` 修改软链指向的真实文件，保留软链。后台 core 的环境变量可能与 shell 不同，迁移或修改后用 `hc templates --json` 逐个比对名称和命令，确认 core 读到了预期版本。默认列表也会提示同名命令差异。

```sh
corral-templates                         # 读 hc templates --json
corral-templates --dir "$directory"      # 只读本地文件，不调用 hc
corral-templates install-examples        # 只补缺失文件，列出跳过的条目（含悬空软链）
corral-templates edit                    # 依次选模板、模型、effort，核对 command 差异后输入 yes
corral-templates set "$name" model="$model" effort="$effort"
```

三个写操作都会在写前运行 `hc ls --json`，用 `hc get --json` 核实缺少标签的 live 终端。检查失败或仍有带 `corral.batch` 或 `corral.role=orchestrator` 的 live 终端时停止。逐个核实列出的无 corral 标签的 Codex 和 Claude 终端，确认不涉及活跃批次后，`edit` 再输入一次 `yes`，`set` 和 `install-examples` 加 `--confirm-unlabeled`。该选项不能跳过批次检查。

`set` 按文件名（去掉 `.md`）修改一个模板，至少指定一项。Codex 未指定模型时，设置 effort 须同时给模型，最终组合按 `codex debug models` 校验。Claude 支持 opus、sonnet 和默认模型，effort 可选 low、medium、high、xhigh、max。仅编辑能可靠解析的单行字面命令，复合命令、动态展开、重复或不支持的参数请手动核对。若包装器原样透传其余参数，可显式设置 `CORRAL_TEMPLATE_WRAPPERS=my-wrapper=codex`（多项用逗号分隔，右侧为 codex 或 claude）。

`edit` 和 `set` 保留软链，按真实目标加锁，备份在 `~/.local/state/agent-corral/template-backups/`。写后只校验本地文件。校验失败时仅在链接及本次写入内容仍匹配时恢复，否则保留现场，按提示核对备份。请避免同时手动编辑。描述只同步末尾的 `［模型 effort］` 或旧格式 `［档位 x：模型 effort］`，其余文字请人工核对。

用 `hc templates --json` 核对名称和命令，尤其是跳过的同名文件。示例使用 CLI 默认模型和 effort。有最低要求的票须在本地模板的 `command` 行明确指定，报告记录实际值，不可观察写 `unknown`。按 profile 预先授权报告目录和提交所需的 Git 目录（见 README「维护与排障」）。

**Reviewer 权限**。默认只读，完整报告放在一个 `text` 代码块中，由 Orchestrator 用 `hc read` 原样回收。若合同在工作目录外，在本地 reviewer 的 `--allowedTools` 后追加 `"Read(~/<worktrees>/_runs/*/contracts/**)"`。仅在明确授权写报告时再加 `"Edit(//<abs>/_runs/*/reports/**)"`，并将本地模板的只读约束改为只允许写合同指定的报告。替换占位符，尽量缩到本票文件。Claude 路径中 `~/` 从主目录起算，`//` 从文件系统根起算，每条规则连同括号整体加引号作为一个参数。

`dontAsk` 和 git 命令白名单都不提供文件系统隔离，例如 `git diff` 仍可带写文件的参数。首次派发前及 CLI 升级后，用本地测试数据核实合同可读、报告能完整回收、越界写入被拒。权限不符时停止派发。

## 卸载

先列出要改动和删除的内容，用户确认后再执行。有活跃批次时停下，先按 `workflow.md` 完成清理。

### 让一个项目退出

在项目主 checkout 的根目录按顺序执行，命令要在删除接入声明之前运行：

1. 运行 `~/.local/bin/corral-ref-guard uninstall`，它只删除与当前版本完全一致的 hook；不一致时 `BLOCK`，交给用户处理。
2. 删除 `AGENTS.md` 中的 agent-corral 条目，以及 `docs/agents/workflow-profile.md` 和 `docs/agents/orchestration.md` 中的 `agent-corral: enabled`。两个文件都要检查，漏掉一个，项目写入命令就仍然可用。
3. 经授权提交这些改动。

### 从电脑上移除

没有登记接入项目的清单，先请用户确认所有项目都已退出，再执行：

```sh
~/.local/share/agent-corral/install.sh --uninstall
```

它删除 `~/.local/bin/` 中指向该副本的 `corral-*` 软链和三个默认技能目录中指向该副本同名技能的软链。按提示核对并手动删除自定义目录里的技能链接。如果漏了某个项目，在删除副本之前，按它输出的命令到那个项目里卸载 hook。

最后检查 `~/.local/share/agent-corral` 是否有本地改动、ignored 文件、stash、未推送的提交或关联 worktree；有就列给用户决定。确认后再删除这个目录。不要删除仓外的 `_notes/` 和批次记录。
