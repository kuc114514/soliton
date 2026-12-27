# 接入向导（傻瓜式，复制粘贴就能用）

> 适用于风驰 WindRush v1.1.0：全环境自适应 + 全客户端一次生成。

## 你需要什么

- 一台自己的 VPS（任意 Linux 发行版；root 最佳，无 root/OpenVZ/LXC 也能装，自动降级）
- 任意主流客户端：FlClash / Clash Verge / Mihomo / Stash / Surge / Shadowrocket / Loon / sing-box / Nekoray / v2rayN / OpenWrt 等
- （relay 模式）一个能转发到 VPS 的前置中转，如机场订阅节点

## 第一步：服务端一条命令

SSH 登录 VPS，粘贴执行：

```bash
curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | sudo bash
# 无 root: curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | bash
```

启动先打印环境体检单，向导只问 2~3 个问题（直接回车用默认）：

1. **模式**：1=中转加速（有机场/入口机选这个）2=直连加速（手机直连 VPS）3=仅内核调优
2. **起始端口**：默认 9080，被占就换一个
3. **入口数量**：relay 默认 8（1 个直出 + 7 个回环转发到你原有出口 8081–8087）；只有一个出口填 1
4. relay 且入口>1 时问**原出口密码**（你原 SS 节点的密码）

跑完屏幕会打印客户端配置索引，全套客户端文件都在 `/etc/windrush/client/`（非 root 在 `~/.config/windrush/client/`），按你的客户端拿对应文件。

> 防火墙/安全组记得放行：加速端口段（如 9080–9087/tcp），relay 模式再加探针 18080/tcp。

## 第二步：拿客户端脚本

在 VPS 上查看生成好的脚本（已填好 IP 和密码）：

```bash
ls /etc/windrush/client/
cat /etc/windrush/client/flclash-override.js        # 手机 FlClash
cat /etc/windrush/client/clash-verge-override.js    # 电脑 Clash Verge
cat /etc/windrush/client/surge.conf                 # Surge
cat /etc/windrush/client/uris.txt                   # Shadowrocket / v2rayN 逐条导入
cat /etc/windrush/client/sub-base64.txt             # 通用订阅导入
```

整段复制下来。⚠️ 脚本里含节点密码，不要发给别人、不要提交到仓库。

## 第三步：导入客户端

**FlClash（手机）**：配置 → 覆写脚本 → 粘贴 → 保存 → 重新加载配置。
**Clash Verge（电脑）**：先在设置里开启链式代理（dialer-proxy）支持，再把脚本粘到覆写脚本处。
**其他客户端**：Surge/Loon 贴对应 `.conf` 片段；Mihomo/Stash/OpenWrt 合并 `mihomo-proxies.yaml`；sing-box/Nekoray 导入 `sing-box-client.json`；Shadowrocket/v2rayN 复制 `uris.txt`。注意 Surge/Shadowrocket/Loon 不支持 h2mux（仍吃内核调优+探针优选），Quantumult X 不支持 SS2022（见 `qx.conf` 说明）。

## 第四步：选节点，测速

- relay 模式：前置组选「⚡ 前置自动优选(到VPS)」，业务节点选「⚡ 风驰落地」（或回环出口节点）。
- direct 模式：直接选「⚡ 风驰落地」。
- 打开网页/API 对话感受首包速度，或在客户端里对节点测延迟，与原节点对比。
- 量化对比：`bash scripts/bench.sh https://www.google.com/generate_204 socks5h://127.0.0.1:7890`。

## 常见问题

| 现象 | 处理 |
|---|---|
| 节点测速超时 | 查安全组是否放行端口；relay 模式查前置中转是否支持 TCP 转发 |
| 首连偶发超时、之后正常 | h2mux 冷启动，正常现象 |
| 探针组测不出延迟 | 放行 18080/tcp；或客户端脚本里把 PROBE_PORT 改对 |
| 想回滚 | 客户端切回原节点；服务端 `sudo bash server/uninstall.sh` |
| 想升级 | `sudo bash server/upgrade.sh`，配置密码与探针路径保留 |
| 装不上/无 root/OpenVZ | 直接跑一键命令，自动降级用户态/应用层；看环境体检单提示 |
| UDP 不通 | 安装加 `--no-udp` |
| NAT 端口映射 | 安装加 `--public-host 对外IP --public-port 对外起始端口` |
