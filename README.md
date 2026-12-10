# agent-corral

中文 | [English](README.en.md)

面向单人、本地开发的 Herdr 多 Agent 协作规范与极简 Git/CLI 护栏。适合用 Git worktree 和清晰边界约束多个本地 coding agent、又不想引入重框架或污染主仓的项目。它只管**合同、隔离、验收与交付**，不绑定开发方法，默认单会话，仅用户明确授权且项目显式接入后生效；完整规范见 [`workflow.md`](workflow.md)。

## 快速上手

- **依赖**：`git`、`bash`、`python3`、`shasum`（macOS / Unix）；`hc`（`herdr-core`，仅 `corral-spawn`/`corral-teardown` 需要）；`~/.local/bin` 在 `PATH` 中。

### 1. 从独立稳定副本安装

不要从开发主仓或任务 worktree 安装，否则开发中的改动会立刻影响正在使用的工具与规则。另外克隆一份到长期保留的位置，检出已验证的提交（至少在该提交上跑通测试），再从那里安装。先把 `VERIFIED_SHA` 换成该提交的完整 SHA；任一步失败都会停止，不会继续安装：

```sh
git clone https://github.com/hanpei/agent-corral.git ~/.local/share/agent-corral &&
cd ~/.local/share/agent-corral &&
git checkout VERIFIED_SHA &&
./install.sh
```

`install.sh` 只把 `bin/corral-*` 软链到 `~/.local/bin/`，不碰 dotfiles、全局规则、Herdr 模板或 Git 配置；已有同名条目指向别处时直接 `BLOCK`，不覆盖。

### 2. 接入项目（三步）

写入型命令仅对**显式接入**的项目生效，未接入一律拒绝。首次接入前，先在项目主仓打开将使用的 Agent，由用户确认目录信任。

1. 复制 [`templates/project-profile.md`](templates/project-profile.md) 到 `docs/agents/workflow-profile.md`（或复用 `docs/agents/orchestration.md`），按项目实际情况填写各项，保留首行 `agent-corral: enabled`；在 `AGENTS.md` 中写明：仅当用户明确要求 Herdr 编排时，才读取稳定副本的 `workflow.md`（绝对路径）和本项目 profile；然后提交这些改动。
2. 经授权在项目根目录执行 `corral-ref-guard install`。Hook 仅防 linked worktree 误动 `main` 与 `integration/*`，不影响主 checkout；**它是防误操作护栏，不是安全边界**，不覆盖外部 hook，不绕过 `core.hooksPath`。
3. 用一个小 ticket 试跑派发、核验、快进与清理链路。

## 角色概览

| 角色 | 职责 |
| --- | --- |
| **Lead** | 对接用户，定目标、范围与验收标准并汇报交付；不拆技术票、不派 worker、不写代码。 |
| **Orchestrator** | 拆票、写合同、派发并核验范围/报告，完成快进与清理；不擅改范围。 |
| **Worker** | `implementer` 在限定路径提交并写报告；`reviewer`/`verifier` 只读核验并写报告；不派子 agent。 |
| **Advisor**（可选） | 只读参谋（方案评审、流程评估、UX 走查），不进派发与验收主链路。 |

详见 [`workflow.md`](workflow.md)。

## 命令一览

| 命令 | 需接入 | 用途 |
| --- | :---: | --- |
| `corral-ref-guard` | 是 | 安装/卸载保护 `main` 与 `integration/*` 的 hook。 |
| `corral-spawn` | 是 | 校验合同与 base SHA，建 worktree，原子记 JSON 并经 `hc` 派发与核验 worker（`--no-worktree` 仅限 reviewer/verifier）。 |
| `corral-scope` | 否 | 校验合同 `Allowed paths:`，或核对 `base..candidate` 改动是否在允许路径内。 |
| `corral-report` | 否 | 校验报告头精确 `base`/`candidate` SHA、`verdict=PASS` 及三段必选章节。 |
| `corral-ff` | 是 | 核对目标分支（推荐 `--ref`）、旧 SHA 与未跟踪/忽略碰撞后，执行 `--ff-only` 快进。 |
| `corral-teardown` | 是 | 核对终端身份、`hc` 会话、干净工作区（无 ignored）且已合主分支后，回收单任务资源（禁用 `--force`/`-D`）。 |

`corral-spawn`、`corral-teardown` 用 `--help` 查参数，其余用法见 [`workflow.md`](workflow.md)。

## 仓外工作目录

```text
<worktrees>/<repo>/              # 普通目录，长期保留
├── _notes/                      # 普通目录，长期私有资料，永不随批次清理
├── _runs/<batch>/               # 普通目录，批末删（人工：STATE.md/contracts/messages/reports；CLI：tasks/）
├── integration/<batch>/         # git worktree add（可选），批末回收
└── task/<batch>-<id>-<attempt>/ # git worktree add（corral-spawn 创建），批末回收
```

worker 报告可先写入沙箱已授权写根，再由 Orchestrator 归档到 `reports/`。合入主分支、报告和证据已收妥且资源无人使用后，任务的终端、worktree 与分支由 `corral-teardown` 回收（会结束仍在运行的 worker）；若用过 `integration/<batch>`，确认干净无人使用后以 `git worktree remove` 回收目录并以 `git branch -d` 删分支（不直接删目录或强删）。总结和证据收妥后，长期资料移入 `_notes/`，再删 `_runs/<batch>/`；主仓、稳定副本与 `_notes/` 永不随批次清理。

## 维护与排障

- **更新稳定副本**：所有接入项目均无活跃批次时更新到已验证提交（每批在 `STATE.md` 记该 SHA）；若新增 `corral-*` 命令，重跑 `./install.sh`。
- **Hook 有变**：先用旧版在各接入项目 `corral-ref-guard uninstall`，再更新稳定副本，最后 `corral-ref-guard install`。
- **更换安装位置**：确认并只删 `~/.local/bin/` 下指向旧位置的 `corral-*` 软链（不删其他文件），再从新副本运行 `./install.sh`，并同步更新各接入项目 `AGENTS.md` 中的稳定副本路径。
- **首消息未启动**：`sent=false` 读终端确认未到达；`sent=true` 且 `started=false`（信任对话框只是可能原因，并非已证实）读终端确认未启动。解除阻碍后，只补发一次原消息并核实，不要重新派发 worker。
- **退出接入**：经授权先执行 `corral-ref-guard uninstall` 卸载 hook，再移除接入声明。

## 运行测试

在临时目录用隔离 Git 仓与 mock `hc` 运行，不启动真实 worker，也不修改当前仓库：

```sh
for t in tests/test-*.sh; do "$t" || exit 1; done
```
