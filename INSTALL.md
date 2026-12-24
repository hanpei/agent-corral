# 安装与接入（由 agent 执行）

用户让你安装 agent-corral 时，在目标项目里按顺序执行。也可以照此手动安装。

- 任一步失败或输出 `BLOCK`：停下，把原始输出和建议告诉用户。不要覆盖、删除、强制执行或用 `sudo` 绕过。
- 只问用户两件事：profile 中无法从项目确认的内容，以及第 4 步的授权。
- 不改 shell 配置、dotfiles、全局规则和 Herdr 模板，不 push，不启动其他 agent。
- 用户只要安装、不接入项目时，做完第 2 步即可。

## 1. 检查环境

- 必需：`git`、`bash`、`python3`、`shasum`；缺少时停下，由用户安装。
- `~/.local/bin` 应在 `PATH` 中；不在时继续，并在最后告诉用户如何加入。
- `hc`（`herdr-core`）只有 `corral-lead`/`corral-orchestrator`/`corral-spawn`/`corral-status`/`corral-teardown` 需要；缺少时继续，在最后汇报。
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

`install.sh` 只把 `bin/corral-*` 软链到 `~/.local/bin/`；同名条目指向别处，或从 linked worktree 运行时直接 `BLOCK`。记下输出的 SHA。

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

## 可选：手动安装 hc 示例模板

这一步独立于项目接入，`install.sh` 不安装模板。只有用户明确要求时，才在宿主会话的维护窗口操作。修改本地模板会影响所有项目下一次使用同名模板的派发。批次内的 agent 不安装或修改模板。

1. 确认所有项目都没有活跃批次，暂停新派发。查看 `hc ls --json`，查询失败、结果无法解析、仍有带 `corral.batch` 或 `corral.role=orchestrator` 的 live 终端时停止。逐个核实无标签的 Codex 和 Claude 终端，无法确认空闲就停止。
2. 在稳定副本根目录检查 [四个示例](templates/hc/)，确认下方目标目录（含软链指向）与 core 使用的目录一致。只补缺失文件，已有条目包括悬空软链都列为 `skip`，保留原样。

```sh
python3 - <<'PY'
import os
from pathlib import Path

config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
dest = config / "herdr-core/templates"
dest.mkdir(parents=True, exist_ok=True)
for role in ("implementer", "reviewer", "verifier", "advisor"):
    source = Path("templates/hc") / (role + ".md")
    data = source.read_bytes()
    try:
        with (dest / source.name).open("xb") as target:
            target.write(data)
    except FileExistsError:
        print("skip", source.name)
    else:
        print("installed", source.name)
PY
```

用 `hc templates --json` 核对名称和命令，尤其是跳过的同名文件。示例使用 CLI 默认模型和 effort。有最低要求的票须在本地模板的 `command` 行明确指定，报告记录实际值，不可观察写 `unknown`。按 profile 预先授权报告目录和提交所需的 Git 目录（见 README「维护与排障」）。

**Reviewer 权限**。默认只读，完整报告放在一个 `text` 代码块中，由 Orchestrator 用 `hc read` 原样回收。若合同在工作目录外，在本地 reviewer 的 `--allowedTools` 后追加 `"Read(~/<worktrees>/_runs/*/contracts/**)"`。仅在明确授权写报告时再加 `"Edit(//<abs>/_runs/*/reports/**)"`，并将本地模板的只读约束改为只允许写合同指定的报告。替换占位符，尽量缩到本票文件。Claude 路径中 `~/` 从主目录起算，`//` 从文件系统根起算，每条规则连同括号整体加引号作为一个参数。

`dontAsk` 和 git 命令白名单都不提供文件系统隔离，例如 `git diff` 仍可带写文件的参数。首次派发前及 CLI 升级后，用本地测试数据核实合同可读、报告能完整回收、越界写入被拒。权限不符时停止派发。

## 卸载

先列出要改动和删除的内容，用户确认后再执行。有活跃批次时停下，先按 `workflow.md` 完成清理。

### 让一个项目退出

在项目主 checkout 的根目录按顺序执行，命令要在删除接入声明之前运行：

1. 运行 `~/.local/bin/corral-ref-guard uninstall`，它只删除与当前版本完全一致的 hook；不一致时 `BLOCK`，交给用户处理。
2. 删除 `AGENTS.md` 中的 agent-corral 条目，以及 `docs/agents/workflow-profile.md` 和 `docs/agents/orchestration.md` 中的 `agent-corral: enabled`。两个文件都要检查，漏掉一个，写入型命令就仍然可用。
3. 经授权提交这些改动。

### 从电脑上移除

没有登记接入项目的清单，先请用户确认所有项目都已退出，再执行：

```sh
~/.local/share/agent-corral/install.sh --uninstall
```

它只删除 `~/.local/bin/` 中指向该副本的 `corral-*` 软链。如果漏了某个项目，在删除副本之前，按它输出的命令到那个项目里卸载 hook。

最后检查 `~/.local/share/agent-corral` 是否有本地改动、ignored 文件、stash、未推送的提交或关联 worktree；有就列给用户决定。确认后再删除这个目录。不要删除仓外的 `_notes/` 和批次记录。
