# 版本与升级

## 版本规则

语义化版本 `v主.次.修`（如 v1.0.0），根目录 `VERSION` 文件为当前版本唯一真相源。

- **主版本**：不兼容变更（配置格式、端口/路径迁移），升级前看 CHANGELOG 迁移说明
- **次版本**：向后兼容新功能（新模式、新客户端模板）
- **修订号**：向后兼容修复

## 发布流程（维护者）

1. 更新 `VERSION` 与 `CHANGELOG.md`（新版本条目置顶，写清新增/变更/修复/迁移）
2. 提交并打 tag：`git tag v1.0.0 && git push origin main --tags`
3. GitHub Releases 按 tag 自动生成（`.github/workflows/release.yml`），发布说明取 CHANGELOG 对应段落
4. 发布前检查：脱敏扫描（无真实 IP/密码/订阅）、三模式 `--dry-run`、客户端双模式 mock 验证

## 升级（用户）

```bash
cd windrush && sudo bash server/upgrade.sh
```

升级脚本会：备份 `/etc/windrush` 与 sysctl → 拉取新版源码 → 以原模式/端口/密码重装（客户端脚本无需更换）→ 健康检查。失败自动提示回滚命令。

跨主版本升级请先读 CHANGELOG 迁移说明；旧版配置目录（如 `/etc/latency-accel`）会在升级时被检测并提示迁移。

## 兼容性

| 项 | 支持 |
|---|---|
| 服务端 OS | Debian 11+ / Ubuntu 20.04+（systemd） |
| 内核 | 4.9+（BBR）；推荐 5.x+ |
| 核心 | sing-box（安装脚本自动装最新稳定版） |
| 客户端 | FlClash、Clash Verge（mihomo 内核，需 dialer-proxy 支持） |
| 协议 | SS2022 + h2mux（TCP）；不加速 UDP |
