agent-corral: enabled

# agent-corral 自身的 workflow profile

本仓用已安装的稳定版 agent-corral 维护自身。本机绝对路径、模板名与档位不写在这里，由批次的 STATE.md 或仓外本地说明提供。

- 主分支：main
- 集成分支：integration/<batch>
- worktree 根：`<worktrees>/agent-corral/`
- run 目录：`<worktrees>/agent-corral/_runs/<batch>/`
- 单票自测命令（在固定候选的独立 clone 根目录；`tests/test-spawn-teardown.sh` 会运行 `install.sh`，在 linked worktree 中必然 BLOCK）：
  ```sh
  for f in install.sh hooks/reference-transaction bin/corral-ref-guard bin/corral-ff bin/corral-report bin/corral-scope; do bash -n "$f" || exit 1; done
  for t in tests/test-*.sh; do "$t" || exit 1; done
  ```
- 固定候选完整验证入口：同上。
- 合 main 后交付构建及试用方式：无构建。批次清理完、且所有接入项目都没有活跃批次时，才更新稳定副本；若 `hooks/reference-transaction` 有变，先用旧版在各接入项目 `corral-ref-guard uninstall`，更新后再 `install`。
- 高风险路径（需独立审查）：`bin/corral-ff`、`bin/corral-teardown`、`bin/corral-ref-guard`、`hooks/`、`install.sh`，以及 `bin/corral-spawn` 的任务记录写入。
- 需另行批准的更改：新增运行时依赖、放宽护栏或清理条件、删除或削弱测试。
- 项目禁令：不从任务 worktree 运行 `install.sh` 到真实 HOME；不用候选版 `corral-*` 操作真实仓库或真实 `hc`；不改 dotfiles、全局配置与 Herdr 模板；不自动 push。
- 审查依据：票据合同、`workflow.md`、`README.md`。
- 报告目录：worker 写入其沙箱已授权的临时目录（合同 `Report:` 给出绝对路径），由 Orchestrator 归档到 run 目录的 `reports/`。
- 推送门禁：每次推送前，由专职只读审查者对 `origin/main..candidate` 中每个提交及其变更、以及候选的完整文件树进行脱敏审查；PASS 仅对该固定候选 SHA 有效。发现泄露须重做含泄露的提交并重新审查，不得追加提交掩盖历史中的泄露。推送仍须用户授权。
- 批次总结：只放仓外 run 目录的 `reports/`，不提交进仓库；否则 main 产生新 SHA，脱敏 PASS 失效。
