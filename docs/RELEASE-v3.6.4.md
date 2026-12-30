# Soliton 孤波 v3.6.4 发布准备（待批准，未发布）

> 状态：发布准备完成，**未提交、未打 tag、未推送、未发布**，等维护者批准。
> 本地工作树 HEAD 为 v3.6.0 提交、含 v3.6.1–v3.6.4 全部未提交改动；推送前必须先与远端
> `main`（已发布 v3.6.3）对账，禁止盲推覆盖。版本号唯一真相源：根目录 `VERSION` = `3.6.4`。

## 1. GitHub Release notes 草稿（批准后粘贴）

```markdown
# Soliton 孤波 v3.6.4 — 诚实与安全收口

本版不宣称新的晚高峰提速。没有新的配对晚高峰 A/B 数据，鼠流池开池仍无可裁决收益
（默认关且不生成），实验层数字为离线合成采样，不是公网加速。

## 修复与收口
- fq 真下发：tc qdisc replace 到默认路由网卡 + 实况校验（noqueue/mq 保守跳过不宣称），
  原 qdisc 记录在案、uninstall 还原。此前只写 default_qdisc，已存在网卡不生效、体检误报。
- 新增 scripts/doctor.sh 纯只读实况体检（配置 vs 网卡/内核、fq 漂移，--json）与
  scripts/peakbench.sh 诚实测量（n_ok<100 不报 p99、失败计入错误率、小波动 INCONCLUSIVE；
  --proxy-b 配对 ABBA 交替实测裁决改动有没有用，工具零提速、未做真实手机 3 晚配对，
  见 docs/peakbench-paired.md）。
- 配置发布事务：目录锁、stage 预生成+双校验、intent 落盘、逐文件原子发布、失败/SIGKILL
  后恢复；受管集含 relay-target.secret 与 lib/gen_clients.py，同发布同回滚。
  边界：非全系统回滚，不回滚二进制/服务单元/内核参数/已运行进程（docs/r4.md）。
- 204 探针空闲轮询 0.5s→5s（连接就绪立即唤醒）；可选并发限制 --bounded 默认关，
  回环实测限制模式更慢，不默认启用（docs/probe204.md）。
- soak/shadow 观测采样升级（单调时钟定点采样、流式汇总、离线分析），默认关闭。

## P0 安全与 fail-closed
- CLIENT_MUX 默认 auto（relay 关、direct 开）、REMOTE_MUX 默认 off，链式永不写 max_streams。
- egress 无 remote 硬报错，拒绝静默直连 VPS IP；relay count>1 无回环密码拒绝占位出口。
- relay 回环密码落 relay-target.secret（0600），不进 config.env/profile；config.env 全字段
  %q 引用堵 source 注入；含换行密码显式拒绝；特殊字符密码全链路精确往返，
  Surge/Loon 无法安全表达时跳过并明说。
- windrush share 删除第二套渲染器，委托 gen_clients.render_share 唯一真相源。

## 升级注意
- mux 默认变更会改变 relay/链式形态（实测负优化后的收口）；确需旧行为显式
  --client-mux on --remote-mux on 并自行 A/B。
- egress 报错时补 --remote-targets-file，不要绕过。端口/协议/密码向后兼容 v3.6.3。

## 验证
测试矩阵 255/255、隔离补测 74/74（upgrade/share/特殊字符密码）、config_tx 14 tests、
probe204 6 tests；relay/direct/kernel-only dry-run 通过（relay 无密码按设计 fail-closed）。
未做：真实 systemd/OpenRC、整机掉电、手机 3 晚高峰配对 A/B（配对工具已落地、仅合成样本验证）。

一键接入: curl -fsSL https://raw.githubusercontent.com/kuc114514/soliton/main/get.sh | sudo bash
详见 CHANGELOG.md
```

## 2. 发布包清单

### 2.1 必须入包（缺一即坏）

- 已跟踪文件改动（`git status` 中 ` M` 项）：`VERSION`、`README.md`、`CHANGELOG.md`、
  `.github/workflows/release.yml`、`.gitignore`、`get.sh`、`client/` 两模板、
  `docs/PERFORMANCE.md`、`docs/QUICKSTART.md`、`docs/VERSIONING.md`、`docs/assets/` 三图、
  `scripts/bench.sh`、`scripts/gen_docs_assets.py`、`server/` 全部已跟踪文件、
  `tests/test-matrix.sh`。（注：`docs/agy-core-audit.txt`、`docs/agy-top3-design.txt`
  的改动是否入包由维护者定，见 2.3。）
- 新增运行时/测试/文档：`server/lib/config_tx.py`（install/upgrade 直接调用，缺失即装不上）、
  `scripts/doctor.sh`、`scripts/peakbench.sh`、`docs/peakbench-paired.md`、`tests/test-isolated-v364.py`、
  `tests/test_config_tx.py`、`tests/test_probe204.py`、`docs/probe204.md`、`docs/r4.md`、
  本文件 `docs/RELEASE-v3.6.4.md`。

### 2.2 实验层（README/CHANGELOG 已引用，不入包则链接断裂；默认关闭）

- `shadow/`、`soak/`、`continuity/`（排除 `__pycache__/`、`soak/runs/`、`soak/dist/`、
  `soak/pkg-src/`、`shadow/closed_loop_matrix.log`，均已在 `.gitignore` 或应排除）。
- 可选：`scripts/peak-segment.sh`（通用只读分段定位工具，未被用户文档引用，入包与否维护者定）。

### 2.3 默认不入包（内部研究/任务稿，待维护者逐项决定）

- `docs/agy-*.txt` 全部新增稿、`docs/outside-review-*.md`、`docs/peak-research-*.md`、
  `docs/peak-segment-*.md`、`docs/INNOVATION.md`、`docs/INVENTION-PROPOSAL-20261229.md`、
  `docs/LAMINAR2-REDESIGN.md`、`docs/NAME-CANDIDATES-20261229.md`、
  `docs/PEAK-DOMINANCE-EVAL.md`、`docs/RESEARCH-*.md`、`docs/flag-icons-*`、
  `docs/r8-audit-20261230.md`、`docs/gpt-astra-collab-*.txt`、`docs/agy-collab-review-*.txt`、
  `phase0/`、`phase0-strong/`、`v4/`。
- **禁止无清单 `git add -A`**：上述内部稿中有真实服务器 IP（见第 3 节），一把梭会泄漏。

## 3. 脱敏扫描结果（2026-12-30）

扫描范围：全工作树（排除 `.git`/`__pycache__`），模式：IPv4、邮箱、GitHub token、
私钥头、通用 secret 赋值、个人域名/账号标识。

- **入包候选集（2.1+2.2）干净**：无真实服务器 IP、无个人域名、无 token/私钥；
  命中均为占位符（`__PASSWORD_9080__` 等）、测试假密码/假域名（198.51.100.0/24
  文档段、example.com）、公共 DNS、仓库自身地址 `kuc114514/soliton`（公开仓库名，预期）。
- **内部稿含真实 IP，必须排除**：`docs/agy-connection-rotation.txt`、
  `docs/agy-controller-name-release.txt`、`docs/agy-laminar3-youtube.txt`、
  `docs/agy-ssh-stable-design.txt`、`docs/agy-aging-rotation-design.txt`
  含真实服务器公网 IP（及内网代理地址、SSH 端口语境）。这些文件默认不入包（2.3）；
  若将来要公开，先逐行脱敏再扫。
- 工作树无 `out/`、`credentials.txt` 残留（dry-run 产物已清理）。

## 4. 文档与代码一致性核对（本轮修正）

- `VERSION` 3.6.3→3.6.4；`server/windrush --version` 硬编码同步 3.6.4；
  矩阵两条版本断言同步；客户端两模板 + `gen_clients.py` 版本注释同步；
  doctor/peakbench/kernel.sh 的 “unreleased” 标注去除。
- README 参数表纠偏：`--remote-mux` 默认 `on`→`off`、`--client-mux` 默认 `on`→`auto`
  （与 `server/install.sh` 一致）；默认启用/关闭表补 fq 真下发、配置事务、探针限制、
  窗口分档；路线图补 v3.6.1/v3.6.4。
- QUICKSTART 版本与 mux 口径同步，补 egress fail-closed、doctor/peakbench、升级回滚速记。
- PERFORMANCE 顶部加历史参数警告（旧段落勿照配），文末加 v3.6.4 无新提速宣称节。
- VERSIONING 当前版本、下一修复号（v3.6.5）、发布前检查与 v3.6.4 升级注意同步。
- CI（release.yml）补跑 `test_config_tx.py` + `test_probe204.py`（此前只跑矩阵+隔离补测）；
  tag 与 VERSION 不一致时 CI 仍硬失败。

## 5. 验证证据（2026-12-30 本机实跑）

- `bash tests/test-matrix.sh` → `RESULT: PASS=255 FAIL=0`（含 peakbench 配对 ABBA 合成断言 18 项）
- `python3 tests/test-isolated-v364.py` → `RESULT: PASS=74 FAIL=0`
- `python3 tests/test_config_tx.py` → `Ran 14 tests OK`
- `python3 tests/test_probe204.py` → `Ran 6 tests OK`
- dry-run：direct/kernel-only 退出 0；relay 无回环密码退出 1 且报错明确（fail-closed
  按设计），带密码退出 0 并生成全套客户端文件。
- 未验证：真实 systemd/OpenRC 服务启停、整机掉电恢复、真实 sing-box 公网链路、
  v3.6.4 手机 3 晚高峰配对 A/B（工具已落地、仅合成样本验证）、远端 CI 实跑。

## 6. 回滚方案

### 用户侧（已升级 v3.6.4 后想退回）
1. 客户端最快回滚：切回原节点或移除覆写脚本，原订阅全程未动，立即生效。
2. 服务端：`sudo bash server/uninstall.sh --restore <升级前备份>`（upgrade 前自动备份
   `/etc/windrush` 与 sysctl）；或 checkout v3.6.3 tag 后 `sudo bash server/upgrade.sh`
   以原配置/密码重装。uninstall 会还原 install 记录的原 qdisc。
3. 配置事务失败：不要手工删未完成事务；重跑一次非 dry-run install/upgrade 触发恢复，
   再用 `scripts/doctor.sh` + `windrush status` 核对服务实况。事务只回滚受管配置文件，
   二进制/服务单元/内核参数/已运行进程需人工核对（docs/r4.md 边界）。
4. mux 形态不适：不必整版回滚，显式 `--client-mux on --remote-mux on` 重装恢复旧形态。

### 维护者侧（发布后发现问题）
1. 先在 GitHub Release 标注已知问题并指向上一版 v3.6.3，避免新用户继续装。
2. 修复发 v3.6.5 小步（不改已发布 tag、不强推覆盖）；严重安全问题才考虑撤 Release，
   但已拉取的 tag 无法收回，撤版不等于回滚用户机器。
3. 回滚提交用 revert，不用 reset 强推 main。

## 7. 批准后发布步骤（本轮不执行）

1. 与远端 `main` 对账（本地 HEAD 是 v3.6.0、远端已发 v3.6.3），确认改动基线无冲突。
2. 按第 2 节清单逐项 `git add`（禁止 `git add -A`），`git status` 复核暂存集无内部稿。
3. 对暂存集再跑一遍脱敏扫描 + 全套测试（第 5 节四命令）。
4. 提交、打 tag `v3.6.4`、推送 main+tag；CI 校验 VERSION=tag 并跑测试后自动建 Release，
   将第 1 节草稿粘贴为 Release notes。
5. 发布后验证：Release 页、get.sh 一键命令、README 徽章与 CHANGELOG 顶条一致。
