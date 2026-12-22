# agent-corral

中文 | [English](README.en.md)

面向单人、本地开发的 Herdr 多 Agent 协作规范与极简 Git/CLI 护栏。适合用 Git worktree 和清晰边界约束多个本地 coding agent、又不想引入重框架或污染主仓的项目。它只管**合同、隔离、验收与交付**，不绑定开发方法，默认单会话，仅用户明确授权且项目显式接入后生效；完整规范见 [`workflow.md`](workflow.md)。

## 快速上手

在要接入的项目里打开你的 coding agent，把这段话发给它：

```text
如果 ~/.local/share/agent-corral 不存在，就把 https://github.com/hanpei/agent-corral 克隆到那里；已存在就不要更新。然后按其中的 INSTALL.md 安装，并接入当前项目。
```

这段话会让 agent 下载并运行本仓库的代码，可以先看一遍 [`INSTALL.md`](INSTALL.md)。agent 会检查依赖、跑通测试、安装命令，并根据项目情况填好配置。提交文件和安装 Git hook 之前，它会先给你看改动并征求同意。

- **依赖**：macOS / Unix，`git`、`bash`、`python3`、`shasum`，`~/.local/bin` 在 `PATH` 中；派发和回收 worker 还需要 `hc`（`herdr-core`）。
- **影响范围**：只在 `~/.local/bin/` 添加 `corral-*` 软链，不覆盖已有文件，不改 dotfiles 或全局配置。写入型命令只对显式接入的项目生效。
- **hook 的作用**：防止 linked worktree 误动 `main` 与 `integration/*`；**它是防误操作护栏，不是安全边界**。

想手动安装，也按 `INSTALL.md` 操作。

## 开始一批任务

在已接入的项目里开一个 agent 作 **Lead**，你只和它对话。把需求发给它：

```text
用 Herdr 编排完成：<需求>。你是 Lead。
先和我确认范围和验收标准；我同意后按 agent-corral README「开始一批任务」拉起 Orchestrator，把批准的需求发给它，并让它先读 agent-corral 的 workflow.md 和本项目 profile，派 worker 时用自己的终端地址作 --parent，有结果或卡住时用 hc send 报告给你。
```

**Orchestrator** 要建 worktree、合并分支，所以除项目目录外，还要能写仓外工作目录和 `.git`。Lead 把批准的需求写进文件，在项目主 checkout 运行：

```sh
corral-orchestrator --worktrees /path/to/worktrees/my-project --message-file <批准的需求文件>
```

它用固定参数在 Herdr 中启动 Codex（`--no-daemon`，可写 worktree 根与 `.git`，Lead 退出后继续运行），等它就绪后发去需求文件的路径，输出 `PASS orchestrator <地址>`。重复启动、等待就绪超时、状态为 blocked/error 或需求未送达时，输出 BLOCK，不自动重发。超时会显示最后观测到的 `state`、`status.state` 和 `turn`。状态缺失时可能仍在初始化，也可能有对话框（Codex 信任框不报 blocked）。Lead 先读终端，把信任或权限对话框交你处理。确认需求未送达且阻碍已解除后，只补发一次。也可以自己先开好 Orchestrator（在项目根目录运行 `codex --no-daemon --add-dir <worktree 根> --add-dir "$PWD/.git"`），把它的终端地址（`hc ls --table`）告诉 Lead；这样启动的不会被查重识别。

## 角色概览

| 角色 | 职责 |
| --- | --- |
| **Lead** | 对接用户，定目标、范围与验收标准并汇报交付，负责批末会话归档和 run 目录清理；不拆技术票、不派 worker、不写代码。 |
| **Orchestrator** | 拆票、写合同、派发并核验范围/报告，完成快进、资源回收与交接；不擅改范围。 |
| **Worker** | `implementer` 在限定路径提交并写报告；`reviewer`/`verifier` 只读核验并写报告；不派子 agent。 |
| **Advisor**（可选） | 只读参谋（方案评审、流程评估、UX 走查），不进派发与验收主链路。 |

详见 [`workflow.md`](workflow.md)。

## 命令一览

| 命令 | 需接入 | 用途 |
| --- | :---: | --- |
| `corral-ref-guard` | 是 | 安装/卸载保护 `main` 与 `integration/*` 的 hook。 |
| `corral-orchestrator` | 是 | 在主 checkout 用固定参数启动本项目的 Orchestrator，查重、等就绪，可选发送需求文件路径并核实送达。 |
| `corral-spawn` | 是 | 校验合同与 base SHA，建 worktree，原子记 JSON 并经 `hc` 派发与核验 worker（`--no-worktree` 仅限 reviewer/verifier）；`--resend` 为首消息未送达的任务补发一次。 |
| `corral-status` | 否 | 只读核对本批任务记录与 Git、`hc` 实况，逐项列出需要对账的差异。 |
| `corral-verify` | 否 | 核对本仓 checkout 根目录的 HEAD 与候选完整 SHA，检查未完成的 Git 操作和工作区改动（允许 ignored 文件）。 |
| `corral-scope` | 否 | 校验合同 `Allowed paths:`，核对 `base..candidate` 改动是否在允许路径内（删除与空 diff 给出 WARN），或用 `--disjoint` 核对并行票路径互不相交。 |
| `corral-report` | 否 | 校验报告头精确 `base`/`candidate` SHA、`verdict=PASS` 及三段必选章节。 |
| `corral-ff` | 是 | 核对目标分支（推荐 `--ref`）、旧 SHA 与未跟踪/忽略碰撞后，执行 `--ff-only` 快进。 |
| `corral-teardown` | 是 | 核对终端身份、`hc` 会话、干净工作区（无 ignored）且已合主分支后，回收单任务资源（禁用 `--force`/`-D`）。 |
| `corral-archive-sessions` | 是 | 批末由 Lead 列出本批在已删除目录中启动的 Codex 会话，加 `--apply` 归档（可 `codex unarchive` 恢复）。 |

`corral-orchestrator`、`corral-spawn`、`corral-teardown` 用 `--help` 查参数，其余用法见 [`workflow.md`](workflow.md)。

## 仓外工作目录

```text
<worktrees>/<repo>/              # 普通目录，长期保留
├── _notes/                      # 普通目录，长期私有资料，永不随批次清理
├── _runs/<batch>/               # 普通目录，批末删（人工：STATE.md/contracts/messages/reports；CLI：tasks/）
├── integration/<batch>/         # git worktree add（可选），批末回收
└── task/<batch>-<id>-<attempt>/ # git worktree add（corral-spawn 创建），批末回收
```

沙箱中的 worker 默认不能写自身 worktree 以外的目录（worktree 放在仓内或仓外都一样），因此报告先写入沙箱已授权写根，再由 Orchestrator 归档到 `reports/`。合入主分支、报告和证据已收妥且资源无人使用后，按以下顺序清理。

1. **Orchestrator** 用 `corral-teardown` 回收各任务的终端、worktree 与分支（会结束仍在运行的 worker）。若用过 `integration/<batch>`，确认干净无人使用后以 `git worktree remove` 回收目录并以 `git branch -d` 删分支（不直接删目录或强删）。全部回收且 `corral-status --run-dir "$run"` PASS 后，将精确的 `--run-dir` 路径交给 Lead，不运行归档、不删 run 目录。
2. **Lead** 在宿主会话运行 `corral-archive-sessions --run-dir "$run"` 预览，确认会话 ID 和启动目录均属本批、目录均已删除，才加 `--apply` 执行一次。`codex app-server` 60 秒无应答时，报错会附上已收集的 stderr 尾部（如有）。若 Lead 的沙箱无法启动 `codex app-server`，仅就该条命令请用户批准提权，不放宽 Orchestrator 沙箱。遇 BLOCK 保留 run 目录并上报用户。
3. **Lead** 记录会话 ID 和恢复命令 `codex unarchive <id>`，收妥总结和证据，将长期资料移入 `_notes/` 后再删 `_runs/<batch>/`。主仓、稳定副本与 `_notes/` 永不随批次清理。

## 维护与排障

- **更新稳定副本**：所有接入项目均无活跃批次时更新到已验证提交（每批在 `STATE.md` 记该 SHA）；若新增 `corral-*` 命令，重跑 `./install.sh`。副本中没有 `INSTALL.md` 说明版本较旧，也不支持 `--uninstall`，先更新再安装或卸载。
- **Hook 有变**：先用旧版在各接入项目 `corral-ref-guard uninstall`，再更新稳定副本，最后 `corral-ref-guard install`。
- **更换安装位置**：先在旧副本运行 `./install.sh --uninstall`，再从新副本运行 `./install.sh`，并同步更新各接入项目 `AGENTS.md` 中的稳定副本路径。
- **首消息启动未确认**：只有 `sent` 和 `started` 均为布尔值 `true` 才可能派发成功。`started` 缺失或非真记为 `incomplete`。即使 `turn=0`，任务也可能已启动。先读终端，确认消息未到达（`sent=false`）或任务确实未启动。解除阻碍后，用 `corral-spawn --resend --run-dir "$run" --task <id> --attempt <n>` 补发一次原消息并更新任务记录。不要重新派发 worker 或手动 `hc send`（记录会停在 incomplete）。
  - 补发前核对终端身份，先检查 `state=live`、`status.state=idle`，再检查 `turn` 为整数 `0`（不接受布尔值或浮点数）。任一不符均 BLOCK，不写 `resend_status`。正在工作或已有 turn 时首消息可能已到达，即使已恢复空闲也要先读终端，不要补发。
  - 发送时 `hc send --if idle` 再检查空闲状态。仅当 `unavailable` 或 `status_mismatch` 明确提示 `nothing was typed` 时才释放补发机会，先读终端确认仍需补发。记录显示 `resend_status=sending` 或 `unknown` 时结果不明，先读终端确认是否收到，再人工对账，`corral-teardown` 会拒绝回收。
  - 旧记录若未保存首消息，只能在同样确认未启动且空闲后手动补发，该任务回收前 `corral-status` 会一直报 `launch incomplete`。
- **worker 在 worktree 中提交被拒**：linked worktree 的 Git 元数据分两处，Codex 的 workspace-write 沙箱会单独保护该 worktree 自己的 gitdir。只授权 `.git`（如 `--add-dir .git`）时仍会报 `index.lock: Operation not permitted`（Codex v0.179.0 实测）。需要提交的 worker 应把 `git rev-parse --path-format=absolute --git-common-dir` 与 `git rev-parse --absolute-git-dir` 两个目录都加入 `sandbox_workspace_write.writable_roots`；不提交的 reviewer/verifier 不必授权。主仓库已信任时，Codex 与 Claude Code 在其 linked worktree 中不会再弹信任对话框。
- **不支持的情况**：sparse checkout 的 skip-worktree 标志会被 `corral-verify`/`corral-status` 当作未提交改动而 BLOCK，验收请用完整 checkout；`corral-status` 须在启动该批的主 checkout 中运行，另一个独立 clone 认不出该批的终端。

## 卸载

先确认没有活跃批次，再把这段话发给 agent：

```text
按 ~/.local/share/agent-corral/INSTALL.md 的“卸载”一节，让当前项目退出 agent-corral。先列出要改动和删除的内容，等我确认。
```

这只会让当前项目退出。要从电脑上彻底移除，先让所有接入项目都退出，再让 agent 按同一节删除命令软链和稳定副本。仓外的 `_notes/` 和批次记录不会被删除。

## 运行测试

在临时目录用隔离 Git 仓与 mock `hc` 运行，不启动真实 worker，也不修改当前仓库：

```sh
for t in tests/test-*.sh; do "$t" || exit 1; done
```
