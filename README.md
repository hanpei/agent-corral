# agent-corral

面向单人、本地开发的 Herdr 多 Agent 协作工作流规则与极简 CLI 护栏工具集。

`agent-corral` 只管**合同、隔离、验收与交付**，不绑定具体开发方法，默认保持单会话，仅在用户明确授权且项目显式接入后生效。完整协作规范见 [`workflow.md`](workflow.md)。

## 核心原则

- **显式接入才生效**：写入型命令（`corral-ref-guard`、`corral-spawn`、`corral-ff`、`corral-teardown`）仅在当前 Git 仓库的 `docs/agents/workflow-profile.md` 或 `docs/agents/orchestration.md` 中包含 `agent-corral: enabled` 时运行，未接入项目直接拒绝。
- **主仓零污染**：过程态台账（`STATE.md`、`tasks/*.json`、`reports/`、`messages/`）默认存放在仓库外的 `<worktrees>/<repo>/_runs/<batch>/`，无需修改业务仓 `.gitignore`。
- **不碰全局配置**：`./install.sh` 仅把 `bin/corral-*` 软链到 `~/.local/bin`，不改动 dotfiles、全局 Agent 规则、Herdr 模板或全局 Git 配置。
- **守住安全底线**：
  - `corral-ref-guard` 绝不覆盖已有外部 hook 或绕过 `core.hooksPath`。
  - `corral-teardown` 绝不使用 `--force` / `-D`，只回收工作区干净、已合入主分支且身份匹配的任务资源。

## 依赖环境

- `git`、`bash`、`python3`、`shasum`（macOS / Unix）
- `hc`（`herdr-core`，仅 `corral-spawn` 与 `corral-teardown` 需要）
- 确保 `~/.local/bin` 在 `PATH` 中

## 快速开始

### 1. 安装 CLI 软链

为避免自举开发或任务分支修改运行中的工具与规则，使用独立于开发主仓、任务 worktree 的稳定副本。另行克隆本仓到一个长期保留的位置，检出已验证的提交，在该副本根目录执行一次：

```sh
./install.sh
```

脚本会将 `bin/corral-*` 软链到 `~/.local/bin/`。若目标路径已存在非指向该副本的文件，脚本会直接 `BLOCK` 退出，不会覆盖。曾从别处安装的，先确认并移除指向旧位置的 `corral-*` 软链，再安装；不要删除其他文件。

> 所有接入项目均无活跃批次时，才将稳定副本更新到已验证的提交；每批在 `STATE.md` 记录该副本的 commit SHA。若 hook 有变，须先用旧版在各接入项目卸载匹配的 hook（`corral-ref-guard uninstall`），再更新稳定副本，最后重新安装 hook（`corral-ref-guard install`）。CLI 软链仍指向原稳定副本，无需切换到开发仓；若更新新增了 `corral-*` 命令，在稳定副本重跑 `./install.sh`。

### 2. 项目接入（三步）

首次接入前，先在目标项目主仓打开将使用的 Agent，由用户确认目录信任。

1. **添加项目 Profile 与接入声明**
   - 复制 [`templates/project-profile.md`](templates/project-profile.md) 到目标项目的 `docs/agents/workflow-profile.md`（或复用已有 `docs/agents/orchestration.md`），按项目实际情况填写，并保留首行 `agent-corral: enabled`。
   - 在目标项目的 `AGENTS.md` 中声明：仅当用户明确要求 Herdr 编排时，才读取稳定副本中 `workflow.md` 的绝对路径和项目 profile。
   - 将上述配置提交到项目基线。
2. **安装本地引用护栏 Hook**
   经授权在目标项目根目录执行：
   ```sh
   corral-ref-guard install
   ```
   Hook 仅防止 linked worktree 误移动 `main` 与 `integration/*`，不影响主 checkout 的正常 Git 操作（注意：它是防误操作护栏，不是安全权限边界）。
3. **小票试跑**
   用一个小型 ticket 验证派发、范围/报告核验、快进合入与清理链路。若首消息记录为 `sent=false`，先读取原终端，确认消息未到达；若为 `sent=true` 但 `started=false`，信任对话框可能是原因，并非已证实，先读取原终端确认任务未启动。确认对应状态且阻碍已解除后，只向该终端补发一次原消息并核实状态，不再重复派发 worker。

**退出接入**：经授权先在项目根目录执行 `corral-ref-guard uninstall` 卸载匹配的 hook，再移除项目中的接入声明。

## 角色概览

| 角色 | 职责摘要 |
| --- | --- |
| **Lead** | 对接用户，确认需求、范围、验收标准与待决事项，审批交付结果；不拆技术票、不派 worker、不写应用代码。 |
| **Orchestrator** | 按已批准需求拆票、写合同、选 worker 档位，负责派发、证据核对、验收、快进合入与清理；不擅改需求范围。 |
| **Worker** | `implementer` / `reviewer` / `verifier`；一次一项任务，不再派生子 agent，在限定路径与隔离目录内执行并提交结构化报告。 |
| **Advisor**（可选） | 按需提供方案评审、流程评估或 UX 走查；只读提意见，不进入派发与验收主链路。 |

详细的合同格式、风险分级、并行/rebase 规则、验收清单与汇报/清理流程见 [`workflow.md`](workflow.md)。

## 命令一览

| 命令 | 需要接入 | 用途与基本用法 |
| --- | :---: | --- |
| `corral-ref-guard` | 是 | 安装/卸载 `hooks/reference-transaction`：`corral-ref-guard install\|uninstall` |
| `corral-spawn` | 是 | 校验合同与 base SHA，创建任务 worktree，记录任务 JSON 并调用 `hc run` 派发 worker（只读角色可加 `--no-worktree`）：`corral-spawn --run-dir <dir> --batch <batch> --task <id> --contract <file> --template <tpl> --parent <addr> --base <40-sha> [...]` |
| `corral-scope` | 否 | 校验合同 `Allowed paths:` 块，或核对 `base..candidate` 改动是否都在允许路径内：`corral-scope --check-contract <ticket>` / `corral-scope <ticket> <base> <candidate>` |
| `corral-report` | 否 | 校验报告头（精确 `base`/`candidate` SHA 与 `verdict=PASS`）及必选章节（`## What changed`、`## How it is proven`、`## Remaining risk`）：`corral-report <base> <candidate> <report> [...]` |
| `corral-ff` | 是 | 核对目标分支（推荐 `--ref`）、精确旧 `HEAD` SHA 与未跟踪/忽略路径碰撞后，执行 `--ff-only` 快进合入：`corral-ff [--ref <expected-ref>] <expected-old-full-sha> <candidate>` |
| `corral-teardown` | 是 | 核对任务记录、终端身份、工作区干净且已合入主分支后，安全回收单个任务的终端、worktree 与分支：`corral-teardown --run-dir <dir> --task <id> [--attempt <n>] [--main <branch>]` |

## 仓库结构

```text
agent-corral/
├── AGENTS.md                     # 项目 Agent 规则
├── CLAUDE.md                     # Claude 入口
├── README.md                     # 项目概览与快速上手
├── workflow.md                   # 唯一运行时协作规则文档（含合同与 STATE.md 骨架）
├── install.sh                    # 将 bin/corral-* 软链到 ~/.local/bin
├── bin/                          # CLI 工具（corral-ref-guard / corral-spawn / corral-scope / corral-report / corral-ff / corral-teardown）
├── hooks/reference-transaction   # 保护 main 与 integration/* 的 Git hook
├── templates/project-profile.md  # 项目接入配置模板
├── docs/agents/workflow-profile.md  # 本仓自身的接入配置
├── tests/                        # 基于临时仓库与 mock hc 的自动化测试
└── LICENSE                       # MIT
```

## 仓外工作目录

```text
<worktrees>/<repo>/                   # 普通目录，长期保留
├── _notes/                           # 普通目录，长期私有资料，永不随批次清理
├── _runs/                            # 普通目录，长期保留
│   └── <batch>/                      # 普通目录，批末删除
│       ├── STATE.md                  # 批次台账
│       ├── contracts/                # 合同
│       ├── messages/                 # 交接消息
│       ├── reports/                  # 归档报告及证据指针
│       └── tasks/                    # CLI 写入的任务 JSON
├── integration/<batch>/              # 可选，git worktree add 创建，批末回收
└── task/<batch>-<id>-<attempt>/      # git worktree add 创建，批末回收
```

普通目录由调度人准备（CLI 自动创建任务记录目录）；worker 的报告可能先写入其获授权的其他写根，再归档到 reports/。任务与集成 worktree 均须在合入主分支、确认干净且无人使用后，通过 Git 正常回收，不直接删除目录。批末将需长期保留的资料先移入 `_notes/`，其余随 run 目录删除。开发主仓、独立稳定副本和 `_notes/` 长期保留，不属于批次清理范围。

## 运行测试

所有测试均在临时目录中使用隔离 Git 仓库与 mock `hc` 运行，不会启动真实 worker 或修改当前仓库：

```sh
./tests/test-scope.sh
./tests/test-report.sh
./tests/test-ref-guard.sh
./tests/test-spawn-teardown.sh
```
