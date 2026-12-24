# agent-corral

- 本仓公开：提交内容不得包含本机绝对路径、私有项目名、个人模板名或档位。提案、审查报告、批次记录等过程资料放仓外 `<worktrees>/agent-corral/`，只有面向读者的成稿才进仓库。
- 改动后运行 `tests/test-*.sh`；测试只使用临时仓库与 mock `hc`。
- 默认按 Herdr 编排流程处理改动：读取 [项目 profile](docs/agents/workflow-profile.md) 和**已安装稳定副本**的 `workflow.md`（`corral-spawn` 软链所指的安装目录），不要以正在修改的工作区版本作为运行规则。仅当用户明确要求单会话时，才在当前会话直接修改。
