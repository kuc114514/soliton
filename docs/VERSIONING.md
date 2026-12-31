# 版本与升级

## 版本规则

语义化版本 `v主.次.修`（当前 v3.6.5），根目录 `VERSION` 文件为当前版本唯一真相源。

- **主版本**：不兼容变更（配置格式、端口/路径迁移），升级前看 CHANGELOG 迁移说明
- **次版本**：向后兼容新功能（新模式、新客户端模板）
- **修订号**：向后兼容修复

## 节奏纪律（2026-12-29 Chen 定）
版本号一点一点迭代，不跳版：当前 v3.6.5 之后按小步走——修复发 v3.6.6…，向后兼容的新功能发 v3.7.0、v3.8.0…，以此类推。抗劣化引擎等开发中工作同样拆进 3.x 小步迭代（先观察模式、再逐步启用），不直接跳 v4；只有出现不兼容变更（配置格式、端口/路径迁移）时才考虑主版本升级。小改不升版、不每日凑版本，攒够真实改进+实测证据+复审再发；开发中工作不预挂版本号、不打 tag，扎实再发。实验目录（`shadow/`、`soak/`、`continuity/`）默认关闭，需过真实设备与晚高峰门槛后才合入默认链路并升次版本 v3.7.0。

## 发布流程（维护者）

1. 更新 `VERSION` 与 `CHANGELOG.md`（新版本条目置顶，写清新增/变更/修复/迁移）
2. 提交并打 tag：`git tag vX.Y.Z && git push origin main --tags`
3. GitHub Releases 按 tag 自动生成（`.github/workflows/release.yml`），发布说明取 CHANGELOG 对应段落
4. 发布前检查：脱敏扫描（无真实 IP/密码/订阅；内部研究稿默认不入包，禁止无清单 `git add -A`）、`tests/test-matrix.sh` + `tests/test-isolated-v364.py` + `tests/test_config_tx.py` + `tests/test_probe204.py` 全绿、三模式 `--dry-run`、全客户端生成验证；tag 必须与 `VERSION` 一致（CI 校验）。v3.6.5 发布清单/回滚见 `docs/RELEASE-v3.6.5.md`

## 升级（用户）

```bash
cd soliton && sudo bash server/upgrade.sh
```

升级脚本会：备份 `/etc/windrush` 与 sysctl → 拉取新版源码 → 以原模式/端口/密码重装（客户端脚本无需更换）→ 健康检查。失败自动提示回滚命令。v1.3 起协议组合（`--protocols` 等）从 `config.env` 恢复，Reality 密钥/UUID、Hy2 密码与自签证书经 `--keep-credentials` 复用（pin 不变）；v2.0 起提速开关（`--hy2-up-mbps/--hy2-down-mbps/--hy2-port-hop/--srs-routing/--client-mux`）同样从 `config.env` 恢复，端口跳跃 REDIRECT 规则在升级重装时重新 apply、卸载时自动 rollback；远程链仍需手动重传 `--remote-targets-file`（密码从不落盘）。`nodes.json` schema 升至 `"2.0"`（新增 `client_mux`/`srs_routing` 与 Hy2 调优字段），v1.1–v1.3 格式仍可被 `gen_clients.py`/`windrush` 直接读取；`windrush status/check --json` 的 `schema_version` 同步升至 `"2.0"`。

v3.6.4 升级注意：`--client-mux` 默认 auto（relay 关/direct 开）、`--remote-mux` 默认 off；egress 无 remote 硬报错；relay 密码迁入 `relay-target.secret`（0600）；fq 真下发网卡、uninstall 还原原 qdisc。跨主版本升级请先读 CHANGELOG 迁移说明；旧版配置目录（如 `/etc/latency-accel`）会在升级时被检测并提示迁移。

## 兼容性

| 项 | 支持 |
|---|---|
| 服务端 OS | Debian/Ubuntu/CentOS/RHEL/Rocky/Alma/Alpine/Arch；OpenVZ/LXC/容器自动降级 |
| Init / 权限 | systemd / OpenRC / systemd --user / ctl 守护；root 最佳，非 root 用户态可装 |
| 内核 | 4.9+ BBR；老内核自动降级 cubic/fq_codel；无 sysctl 权限仅应用层加速 |
| 网络 | IPv4/IPv6 双栈、IPv6-only、NAT 端口映射（`--public-host/--public-port`） |
| 核心 | sing-box（安装脚本按架构/发行版自动装，amd64/arm64/armv7，Alpine musl） |
| 客户端 | FlClash/Clash Verge/Mihomo-Stash-OpenWrt/sing-box-Nekoray/Surge/Shadowrocket/Loon/QX(标注)/URI/订阅/二维码，一次全生成 |
| 协议 | SS2022 + h2mux（TCP）/ VLESS-Reality（TCP+Vision，零域名）/ Hysteria2（UDP，自签+pin 或自备证书，brutal 标定+端口跳跃）；Trojan/TUIC/ACME/多用户明确不做（协议层近天花板，见 README 路线图） |
