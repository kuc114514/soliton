# 接入向导（傻瓜式，复制粘贴就能用）

> 适用于 Soliton 孤波 v3.6.5（沿用 v3.6.4 的诚实与安全收口：fq 真下发、配置事务、mux 默认 auto/off、egress fail-closed；Soliton Laminar 鼠象分层默认 safe 防负优化）：直连优先全覆盖 + 两分组通用多机场脚本（含 proxy-providers 型订阅）（🚀 节点选择 + 🔗 前置中转）+ 全客户端一次生成 + 远程链式多落地 + SS2022/Reality/Hysteria2 多协议 + `windrush` 体检/bench/扫码 CLI。

## 你需要什么

- 一台自己的 VPS（任意 Linux 发行版；root 最佳，无 root/OpenVZ/LXC 也能装，自动降级）
- 任意主流客户端：FlClash / Clash Verge / Mihomo / Stash / Surge / Shadowrocket / Loon / sing-box / Nekoray / v2rayN / OpenWrt 等
- （relay 模式）一个能转发到 VPS 的前置中转，如机场订阅节点

## 第一步：服务端一条命令

SSH 登录 VPS，粘贴执行：

```bash
curl -fsSL https://raw.githubusercontent.com/kuc114514/soliton/main/get.sh | sudo bash
# 无 root: curl -fsSL https://raw.githubusercontent.com/kuc114514/soliton/main/get.sh | bash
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

> Soliton Laminar v3.6.4 鼠象分层（自 v3.6.3）：默认 `LAMINAR_MODE="safe"` 纯 SS、鼠流池默认关且不生成（实测关掉就好），选节点方式不变；显式改 `"laminar3"` 后仅精确交互白名单经「⚡ 鼠流实验」开关组（默认跟随主组，手动切鼠流池才实验）走预热池，视频/下载/测速直通不劫持。链式 UDP 黑洞时 `QUIC_MODE="reject-media"`。

## 第三步：导入客户端

**FlClash（手机）**：配置 → 覆写脚本 → 粘贴 → 保存 → 重新加载配置。
**Clash Verge（电脑）**：先在设置里开启链式代理（dialer-proxy）支持，再把脚本粘到覆写脚本处。
**其他客户端**：Surge/Loon 贴对应 `.conf` 片段；Mihomo/Stash/OpenWrt 合并 `mihomo-proxies.yaml`；sing-box/Nekoray 导入 `sing-box-client.json`；Shadowrocket/v2rayN 复制 `uris.txt`。注意 Surge/Shadowrocket/Loon 不支持 h2mux（仍吃内核调优+探针优选），Quantumult X 不支持 SS2022（见 `qx.conf` 说明）。

## 第四步：选节点，测速

- relay 模式：只看两个组——🚀 节点选择选 Soliton 节点（或回环出口），🔗 前置中转默认 ⚡ 自动（按到 VPS 真实延迟优选前置），想固定前置就在 🔗 前置中转里手动选。
- direct 模式：在 🚀 节点选择里直接选 Soliton 节点。
- 打开网页/API 对话感受首包速度，或在客户端里对节点测延迟，与原节点对比。
- 量化对比：`bash scripts/bench.sh https://www.google.com/generate_204 socks5h://127.0.0.1:7890`。

## 进阶：远程链式多落地 + 体检扫码（v1.2）

入口机 → 落地机（可多台，自动选最快、挂了自动切）：

```bash
cat > /root/remotes.txt <<'EOF'
ss2022://2022-blake3-aes-128-gcm:<落地密码>@<落地IP>:443#jp-1
socks5://<user>:<pass>@<住宅出口IP>:1080#us-resi
EOF
chmod 600 /root/remotes.txt
sudo bash server/install.sh --mode relay --count 3 --remote-targets-file /root/remotes.txt --keep-local-direct
```

`--keep-local-direct` = 首入口本机直连、其余走链式。日常运维：

```bash
windrush status     # 八项体检，绝不打印密码
windrush check      # 多入口探活
windrush share      # 一次性订阅 URL/二维码（默认 180 秒、拉一次即焚、短时明文 HTTP）
```

## 进阶：多协议 SS2022 + Reality + Hysteria2（v1.3）

裸 IP 无域名也能开，互为备份：

```bash
sudo bash server/install.sh --mode direct --protocols ss2022,reality,hy2
```

Reality 走 TCP/443（伪装目标站默认 `www.microsoft.com`，可 `--reality-sni` 换），Hy2 走 UDP/443（自签证书，安装时打印 SHA256 pin，客户端配置已带 pin 校验）。安全组放行 443/tcp + 443/udp。客户端文件里三协议节点都有（Surge/Loon/QX 除外，文件内明说），选节点时哪个快用哪个。

## 进阶：提速调优（v2.0）

```bash
sudo bash server/install.sh --mode direct --protocols ss2022,reality,hy2 \
  --hy2-up-mbps 80 --hy2-down-mbps 180 --hy2-port-hop 20000-30000 --srs-routing on
```

- `--hy2-up-mbps/--hy2-down-mbps`：Hy2 brutal 带宽，填**你客户端**真实上/下行的 **80–90%**（如宽带上行 100M 填 80）。**填虚高反降速**，拿不准就不填。
- `--hy2-port-hop 20000-30000`：UDP 端口跳跃抗 QoS。安全组放行整个 UDP 段；服务端 root 时自动加 REDIRECT（回滚 `sudo bash /etc/windrush/hy2-port-hop.sh rollback`），重启后需重跑 `apply`。
- `--srs-routing on`：sing-box 客户端国内直连分流 + fakeip DNS（DoH 占位可改）；mihomo 文件内有 GEOSITE/GEOIP 片段待合并。
- v3.6.4 起 mux 默认收口：`--client-mux auto`（relay 关、direct 开）+ `--remote-mux off`；高丢包线路再加 `--client-mux off` 全关防队头阻塞，低丢包直连可 `--client-mux on` 强制开。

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
| 入口机链到落地机 | URI 写文件后 `--remote-targets-file remotes.txt`（多行=多落地，自动测速切换） |
| 装完想体检 | `windrush status`（`--json` 给脚本/cron，退出码 0/2/1） |
| 手机扫码导入 | `windrush share` 打印一次性 URL/二维码，拉取一次即焚；最安全用 `--local-only` + `ssh -L` |
| 多入口哪个还活着 | `windrush check` |
| SS2022 被干扰/连不上 | 重装加 `--protocols ss2022,reality,hy2`，客户端切 Reality 节点；安全组放行 443/tcp |
| Reality 也连不上 | 换伪装目标站：`--reality-sni <支持TLS1.3+H2的域名>` 重装 |
| Hy2 连不上 | 查安全组 443/udp 是否放行；运营商封 UDP 时改 `--hy2-port` 或只用 Reality |
| Hy2 开了 brutal 反而变慢 | 带宽填虚高了：改填真实带宽 80–90%，或去掉 `--hy2-*-mbps` 走 BBR 自动 |
| 端口跳跃不生效 | 查安全组是否放行整个 UDP 段；无 root 安装时手动 `sudo bash /etc/windrush/hy2-port-hop.sh apply`；重启后需重跑 apply |
| 高丢包时网页卡死 | 重装加 `--client-mux off`（链式默认已关），或切 Hy2 节点 |
| egress 模式报错无 remote | v3.6.4 起 fail-closed：补 `--remote-targets-file`，不再静默直连 VPS IP |
| 装完想核 fq 是否真生效 | `bash scripts/doctor.sh` 只读实况体检（`--json` 机器可读） |
| 晚高峰量化对比 | `bash scripts/peakbench.sh`（样本不足不报 p99、小波动判 INCONCLUSIVE）；改动有没有用用 `--proxy A --proxy-b B` 配对 ABBA，见 `docs/peakbench-paired.md` |


## v3.1 自测与非交互

```bash
windrush bench --save before.json      # 部署前基线
windrush bench --compare before.json   # 部署后对比（诚实判定，变慢会提示回退）
bash server/install.sh --yes           # 非交互：planner 推荐 + 安全默认
bash server/install.sh --yes --save-config profile.json   # 保存脱敏配置
bash server/install.sh --config profile.json --yes        # 迁移复用
```

## v3.6.4 升级与回滚速记

```bash
sudo bash server/upgrade.sh     # 保留配置/密码升级；relay 密码迁入 relay-target.secret(0600)
bash scripts/doctor.sh          # 只读核对 fq/内核实况与配置漂移
bash scripts/peakbench.sh --proxy socks5h://127.0.0.1:18080 --proxy-b socks5h://127.0.0.1:18081 --save night1.json  # 配对 ABBA 裁决单变量改动（未做手机3晚实测）
sudo bash server/uninstall.sh   # 卸载并还原原 qdisc/sysctl（--restore <备份> 回滚）
```

客户端回滚最快：切回原节点或移除覆写脚本，原订阅全程未动。配置事务只回滚受管配置文件，不回滚二进制/服务单元/内核参数/已运行进程，失败后先看 doctor/status 再决定恢复（边界见 `docs/r4.md`）。
