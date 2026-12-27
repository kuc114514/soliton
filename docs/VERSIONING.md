# 版本与升级

## 版本规则

语义化版本 `v主.次.修`（当前 v1.3.0），根目录 `VERSION` 文件为当前版本唯一真相源。

- **主版本**：不兼容变更（配置格式、端口/路径迁移），升级前看 CHANGELOG 迁移说明
- **次版本**：向后兼容新功能（新模式、新客户端模板）
- **修订号**：向后兼容修复

## 发布流程（维护者）

1. 更新 `VERSION` 与 `CHANGELOG.md`（新版本条目置顶，写清新增/变更/修复/迁移）
2. 提交并打 tag：`git tag vX.Y.Z && git push origin main --tags`
3. GitHub Releases 按 tag 自动生成（`.github/workflows/release.yml`），发布说明取 CHANGELOG 对应段落
4. 发布前检查：脱敏扫描（无真实 IP/密码/订阅）、`tests/test-matrix.sh` 多环境矩阵全绿、三模式 `--dry-run`、全客户端生成验证

## 升级（用户）

```bash
cd windrush && sudo bash server/upgrade.sh
```

升级脚本会：备份 `/etc/windrush` 与 sysctl → 拉取新版源码 → 以原模式/端口/密码重装（客户端脚本无需更换）→ 健康检查。失败自动提示回滚命令。v1.3 起协议组合（`--protocols` 等）从 `config.env` 恢复，Reality 密钥/UUID、Hy2 密码与自签证书经 `--keep-credentials` 复用（pin 不变）；远程链仍需手动重传 `--remote-targets-file`（密码从不落盘）。

跨主版本升级请先读 CHANGELOG 迁移说明；旧版配置目录（如 `/etc/latency-accel`）会在升级时被检测并提示迁移。

## 兼容性

| 项 | 支持 |
|---|---|
| 服务端 OS | Debian/Ubuntu/CentOS/RHEL/Rocky/Alma/Alpine/Arch；OpenVZ/LXC/容器自动降级 |
| Init / 权限 | systemd / OpenRC / systemd --user / ctl 守护；root 最佳，非 root 用户态可装 |
| 内核 | 4.9+ BBR；老内核自动降级 cubic/fq_codel；无 sysctl 权限仅应用层加速 |
| 网络 | IPv4/IPv6 双栈、IPv6-only、NAT 端口映射（`--public-host/--public-port`） |
| 核心 | sing-box（安装脚本按架构/发行版自动装，amd64/arm64/armv7，Alpine musl） |
| 客户端 | FlClash/Clash Verge/Mihomo-Stash-OpenWrt/sing-box-Nekoray/Surge/Shadowrocket/Loon/QX(标注)/URI/订阅/二维码，一次全生成 |
| 协议 | SS2022 + h2mux（TCP）/ VLESS-Reality（TCP+Vision，零域名）/ Hysteria2（UDP，自签+pin 或自备证书）；Trojan/TUIC/ACME 在 v2.0 |
