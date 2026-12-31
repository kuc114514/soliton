<div align="center">

# Soliton 孤波

**白天谁都快，晚高峰不卡才算数。**
*Any tunnel is fast at noon. Staying fast through peak-hour congestion is what counts.*

**核心杀器 · Soliton Laminar（孤波层流）**：面向通用直连用户，专治晚高峰越用越卡、大流堵小流、长连接老化假活。大流与小流混挤一条连接是湍流，层流把它们分道：v3.6.5 鼠象分层（自 v3.6.3）：默认 safe 纯 SS 防负优化，象流（视频/下载/测速）直通不劫持；laminar3 实验仅精确交互白名单经「⚡ 鼠流实验」开关组（默认跟随主组零撕裂）走预热复用池。宽槽位克隆经中转晚高峰实测负优化已废弃，宁可不加也不拖慢。实验层（影子观测 + α 闭环控窗原型）见 [shadow/](shadow/) 与 [soak/](soak/)，默认关闭，扎实再发、不跳版。

**全覆盖底座（v3.6.5 现行）**：不换机场、不换落地、不动原节点。Linux 内核调优 + sing-box SS2022/h2mux 连接复用 + 真实 RTT 探针，覆盖直连加速 / 中转提速 / 住宅出口 / 软路由 / 纯内核调优，自动探测已有节点无损接入。

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Version](https://img.shields.io/badge/Version-v3.6.5-brightgreen.svg)](CHANGELOG.md)
[![OS: Linux](https://img.shields.io/badge/OS-Debian%20%7C%20Ubuntu%20%7C%20RHEL%20%7C%20Alpine%20%7C%20Arch-orange.svg)](#快速开始)
[![Core: sing-box](https://img.shields.io/badge/Core-sing--box%20SS2022%20%2B%20Reality%20%2B%20Hy2-purple.svg)](#核心原理)
[![Clients: All](https://img.shields.io/badge/Clients-FlClash%20%7C%20Surge%20%7C%20Shadowrocket%20%7C%20sing--box%20%7C%20%E6%9B%B4%E5%A4%9A-brightgreen.svg)](#2-客户端接入复制粘贴)

[适用场景](#适用场景) · [核心原理](#核心原理) · [架构拓扑](#架构拓扑) · [实测数据](#自测数据对比) · [快速开始](#快速开始) · [接入向导](docs/QUICKSTART.md) · [版本与升级](docs/VERSIONING.md) · [路线图](#路线图) · [FAQ](#faq)

</div>

---

![接入向导演示](docs/assets/wizard-demo.svg)

![架构](docs/assets/architecture.svg)

> **v3.6.5 · 测速修订**：`soliton bench` 将首字节与完整响应分开计时，只有同一连接的第二次成功请求才计为热样本。修复源码检出后的 CLI 执行权限。旧基线请重采，默认传输链路不变。[测量与升级说明](docs/RELEASE-v3.6.5.md)。
>
> **v3.6.4 诚实与安全收口版**：本版不宣称新的晚高峰提速。fq 真下发到默认路由网卡并做实况校验（此前只写 sysctl、已存在网卡不生效）；新增只读体检 `scripts/doctor.sh` 与诚实统计 `scripts/peakbench.sh`（样本不足不报 p99、失败计入错误率、小波动判 INCONCLUSIVE；`--proxy-b` 配对交替 ABBA 实测裁决改动有没有用，工具本身零提速、未做真实手机 3 晚配对，见 [docs/peakbench-paired.md](docs/peakbench-paired.md)）；配置发布事务（锁/stage/双校验/intent/逐文件原子发布/中断恢复，边界见 [docs/r4.md](docs/r4.md)）；204 探针空闲轮询降频、可选并发限制默认关（回环实测限制模式更慢，不默认启用，见 [docs/probe204.md](docs/probe204.md)）；soak/shadow 观测采样升级（离线合成实验数字非公网加速）。P0 安全收口：`CLIENT_MUX` 默认 `auto`（relay 关、direct 开）、`REMOTE_MUX` 默认 `off`、鼠流池默认关且不生成、egress 无 remote 硬报错拒绝静默直连、relay 回环密码落 0600 secret 文件不进 config.env、特殊字符密码全链路往返。详见 [CHANGELOG](CHANGELOG.md)。
>
> **v3.6.3 Soliton Laminar 鼠象分层版**：单设备单晚高峰抽样观察（非配对测量、非普适承诺）：宽槽位克隆测速 140 Mbps，低于同晚兜底观察范围 210–370 Mbps，据此停用，下降幅度未定量；单池复用 170、safe 230、laminar3 280 Mbps 均在兜底同晚波动带内，未测出差异，不作优劣结论；视频单次观察未卡。默认 safe 纯 SS 防负优化，鼠流池默认关且不生成节点/分组/规则——实测结论就是关掉就好，开池未测出可裁决收益。`LAMINAR_MODE="laminar3"` 才开鼠流实验，`QUIC_MODE="reject-media"` 治链式 UDP 黑洞。建议用 `scripts/peakbench.sh` 在自己链路交替复测。详见 [CHANGELOG](CHANGELOG.md)。
>
> **v3.4.0 proxy-providers 订阅覆盖版**：节点全在 `proxy-providers`、靠分组 `use` 引用的订阅（多机场合并/Sub-Store 常见形态）此前覆写后前置池只剩 DIRECT、中转被静默绕过；现 🚀 节点选择 / 🔗 前置中转 / ⚡ 自动自动注入 `use` + 信息节点 `exclude-filter`，⚡ 自动有 provider 时绝不放 DIRECT。无 provider 的订阅行为与 v3.3.1 一致，仍只留两个可见组。详见 [CHANGELOG](CHANGELOG.md)。

> **v3.0.0 全覆盖版**：优先级 **直连加速 > 中转提速 > 指定IP/住宅出口**。启动先只读探测 VPS 已有节点/协议/端口/面板（xray/sing-box/ss/vless/reality/hy2/trojan、3x-ui 等，凭据字段绝不读取输出），空白机一键直连新建，已有现代节点只加内核底座不重复造轮子，已有传统节点并行新端口升级、原配置零修改，软路由不启公网服务端。`--detect-only` 只体检，`--mode auto`（默认）场景自适应，`--mode egress --egress-mode split|global` 住宅分流/全局。v2 实验出口仍默认关。详见 [CHANGELOG](CHANGELOG.md)。

> **v2.0.1 实测纠偏（v3 继承）**：（实测纠偏版）**：作者手机经机场中转实测，v2 实验新出口（新端口 SS2022 / Reality / Hy2）能用但**慢于原加速层**（VPS 本地同速，慢在中转路径的未验证变量）；且部署实例并未启用 SRS/fakeip/Hy2 标定/端口跳跃（代码有开关、默认关），此前宣传口径过头，本版纠正。默认推荐回到实测验证组合：**加速层主力 + 原版兜底**，探针固定 `18080/generate_204`，前置优选容差 40。实验协议保留为显式 opt-in，不宣称中转场景更快。详见 [CHANGELOG](CHANGELOG.md)。

| 默认状态 | 内容 |
|---|---|
| **默认启用** | 内核调优（含 fq 真下发网卡+实况校验）、SS2022 加速层（`padding: false` 两端显式；mux 默认 `auto`：relay 关、direct 开，链式 `REMOTE_MUX` 默认 off）、Soliton Laminar 鼠象分层（默认 safe 纯 SS、鼠流池默认关不生成，only-tcp 鼠流实验显式 opt-in，不屏蔽 QUIC）、204 探针固定路径、前置 url-test 容差 40、配置发布事务 |
| **默认关闭（显式开关才开）** | SRS 分流、fakeip DNS、Hy2 brutal 标定、Hy2 端口跳跃、Reality/Hy2 实验出口、204 探针并发限制（`--bounded`）、窗口分档（`WR_WINDOW_TIER=1`）、`shadow/` 影子观测与 α 闭环原型、`continuity/` 活迁移原型 |

## 适用场景

不止中转。凡是「链路长、跳数多、短连接多」的 TCP 场景都能吃到收益：

| 场景 | 推荐模式 | 生效特性 | 预期收益 |
|---|---|---|---|
| **单 VPS 直连加速（默认优先）** | `auto`/`direct` | 探测+内核+h2mux/Reality/Hy2 | 空白机一键新建，已有节点无损并行 |
| **已有节点（3x-ui/Xray/sing-box）** | `auto` | 只读探测+内核底座/并行层 | 原配置零修改、原端口零中断 |
| **指定IP/住宅出口** | `egress` | split分流/global全局 | AI/流媒体走住宅，其余直连 |
| **软路由/旁路由** | `router` | conntrack调优+客户端导出 | 不启公网服务端 |
| **机场中转 → 自有 VPS 落地** | `relay` | 内核 + h2mux + 204 探针 | 消除中转段重复握手，自动优选到 VPS 真实最快的入口 |
| **链式代理 / 住宅 IP / 家宽出口** | `relay` | 内核 + h2mux + 204 探针 | 高延迟多跳链路 TTFB 降幅最明显 |
| **多台自建 VPS 中转**（入口机 → 落地机） | `relay` + `--remote-targets-file` | 内核 + h2mux + 204 探针 + 链式出站 | 入口到落地保持长连接复用；多落地 `urltest` 自动选最快、挂了自动切换 |
| **直连自建 VPS 节点**（无中转） | `direct` | 内核 + h2mux | 降低网页首屏、API/AI 对话等短连接首包延迟（无需探针） |
| **已有节点仅做系统调优** | `kernel-only` | 仅内核 sysctl | 不装 sing-box，零侵入叠加 BBR/fq/抗慢启动/低缓冲膨胀 |
| **裸 IP 无域名、SS2022 被干扰** | `direct`/`relay` + `--protocols ss2022,reality,hy2` | Reality 伪装 TLS + Hy2 UDP 弱网 | 零域名零证书多一条活路，弱网丢包下 Hy2 更稳 |
| 网游 UDP / 单线程带宽跑分 | 不适用 | — | 本方案聚焦 TCP TTFB 与短连接响应，不突破物理带宽（Hy2 是代理通道，不是游戏加速） |

## 核心原理

三招叠加，全部针对「等待」下手：

1. **连接复用（SS2022 + h2mux）**：客户端/中转与 VPS 之间维持少量持久 TCP 通道，所有请求复用同一批连接。以前每个请求跨海握手两三次，每次一个来回；现在握手只做一次。
2. **Linux 内核调优**：`BBR + fq`、空闲后不重置拥塞窗口（`tcp_slow_start_after_idle=0`）、压低发送缓冲膨胀（`tcp_notsent_lowat=16384`）、`TCP Fast Open`、`MTU 探测`、大缓冲。数据发得果断，不排队。
3. **真实 RTT 优选前置（relay 模式）**：VPS 上跑极简 `HTTP 204` 探针，客户端 `url-test` 测的是「经中转节点 → VPS」的真实端到端延迟，替代传统「只测到机场入口」的失真测速，自动避开绕路节点。

## 架构拓扑

```mermaid
flowchart LR
    subgraph Client["客户端 (FlClash / Verge / Surge / sing-box / OpenWrt 等全客户端)"]
        U["应用请求"]
        SW{"运行模式"}
        UT["url-test 真实 RTT 优选"]
    end
    subgraph Transit["前置中转 (可选 / relay 模式)"]
        T1["中转节点 A / 自有入口"]
        T2["中转节点 B"]
    end
    subgraph VPS["自有 VPS (Soliton + 内核调优)"]
        SB["sing-box SS2022 + h2mux<br/>:9080 直出 / :9081+ 回环"]
        P204["probe204 :18080/generate_204 固定路径"]
        LOOP["原有本地出口 127.0.0.1:8081+<br/>(如住宅出口)"]
    end
    WEB(("目标网站 / API"))
    U --> SW
    SW -- "relay (dialer-proxy)" --> T1
    SW -. "按真实 RTT 优选" .-> UT
    UT -. "探测固定路径 204" .-> T1
    T1 -- "h2mux 长连接复用" --> SB
    T1 -. "204 探针" .-> P204
    SW -- "direct (直连 h2mux)" --> SB
    SB -- ":9080 直出" --> WEB
    SB -- ":9081+ 回环" --> LOOP --> WEB
```

## 自测数据对比

同一链路、同一出口、同一目标，TTFB（首字节时间）：

| 链路类型 | 优化前 | 优化后（Soliton） | 降幅参考 |
|---|---|---|---|
| **VPS 落地**（经中转） | `0.39 – 0.42 s` | `≈ 0.21 s` | 约 `-48%` |
| **住宅出口**（经 VPS 回环） | `2.08 – 2.33 s` | `1.47 – 1.55 s` | 约 `-30% ~ -33%` |

> 作者个人网络环境自测，仅作参考。收益受运营商、中转线路、丢包率与目标站点影响，链路越长跳数越多越明显，请以自身实测为准。

## 快速开始

### 1. 服务端一条命令（全 Linux 发行版，root / 非 root 均可）

```bash
curl -fsSL https://raw.githubusercontent.com/kuc114514/soliton/main/get.sh | sudo bash
```

启动先打印环境体检单（发行版/虚拟化/内核 BBR/Init/权限/IPv4-IPv6/NAT），向导只问 2~3 个问题，其余全自动：备份 → 内核调优（无权限自动降级不中断）→ 装 sing-box → 生成密码 → 起服务（systemd/OpenRC/用户态）→ **一次生成全部客户端配置**。OpenVZ/LXC/容器/老内核/无 root/IPv6-only/NAT 端口映射均自适应。

非 root 用户态安装（跳过内核调优，应用层加速照常）：

```bash
curl -fsSL https://raw.githubusercontent.com/kuc114514/soliton/main/get.sh | bash
```

非交互（脚本化部署）：

```bash
git clone https://github.com/kuc114514/soliton.git && cd soliton
sudo bash server/install.sh --mode relay          # 中转+多出口回环（默认，含204探针）
sudo bash server/install.sh --mode direct         # 直连单节点（不启探针）
sudo bash server/install.sh --mode kernel-only    # 仅内核调优
bash server/install.sh --mode relay --dry-run     # 只预览生成配置，不改系统
```

<details>
<summary>全部参数 / 环境变量</summary>

| 参数 / 环境变量 | 默认 | 说明 |
|---|---|---|
| `--mode` / `WINDRUSH_MODE` | `relay` | `relay` 中转+回环 / `direct` 直连单入口 / `kernel-only` 仅内核 |
| `--port` / `WINDRUSH_BASE_PORT` | `9080` | 加速入口起始端口 |
| `--count` / `WINDRUSH_COUNT` | relay:8 / direct:1 | 入口数量（首端口直出，其余回环转发） |
| `--target-base` / `WINDRUSH_TARGET_BASE` | `8080` | 回环原出口起始端口（9081→8081 …） |
| `--target-method` / `WINDRUSH_TARGET_METHOD` | `aes-256-gcm` | 原出口加密方式 |
| `--target-password` / `WINDRUSH_TARGET_PASSWORD` | — | 原出口密码（relay 且 count>1 需要） |
| `--probe-port` / `WINDRUSH_PROBE_PORT` | relay:18080 / direct:0 | 204 探针端口，0 关闭 |
| `--public-ip` / `WINDRUSH_PUBLIC_IP` | 自动探测 | 写进客户端脚本的 VPS 地址 |
| `--interactive` | — | 交互向导 |
| `--target-proto` / `WINDRUSH_TARGET_PROTO` | `ss` | 回环出口协议 `ss`/`socks`/`http`（住宅 SOCKS5 出口选 socks） |
| `--probe-path` / `WINDRUSH_PROBE_PATH` | 固定 `/generate_204` | 探针路径（升级保留旧路径不破坏旧客户端） |
| `--public-host` / `--public-port` | 自动探测 | NAT 映射时客户端写入的对外地址/端口 |
| `--no-udp` | — | UDP 不通/QoS 网络：客户端写 `udp: false` |
| `--clients` | `all` | 只生成指定客户端配置 |
| `--dry-run` | — | 只在 `./out/` 生成样本，不改系统 |
| `--remote-target` | — | 远程落地 URI（可重复）：`ss2022://method:pass@host:port#tag` / `socks5://[user:pass@]host:port#tag`，IPv6 用 `[addr]:port` |
| `--remote-targets-file` | — | 每行一个远程 URI（`#` 注释）；**推荐**：密码不进进程列表 |
| `--outbound-strategy` | `urltest` | 多落地策略：`urltest` 自动测速+故障切换 / `selector` 固定首选 |
| `--remote-mux` | `off` | 到 ss2022 远端的 h2mux 复用（v3.6.4 起默认关防链式队头阻塞；`on` 显式开，socks5 忽略，链式出站永不写 `max_streams`） |
| `--urltest-url` | gstatic 204 | 多落地测速 URL |
| `--keep-local-direct` | — | 首入口保留本机直连，其余入口链到远程落地 |
| `--protocols` / `WINDRUSH_PROTOCOLS` | `ss2022` | 协议组合：`ss2022,reality,hy2` 任意组合，同机共存 |
| `--reality-port` / `--reality-sni` | `443` / `www.microsoft.com` | VLESS-Reality TCP 端口与伪装目标站（候选值，可换任意 TLS1.3+H2 域名） |
| `--hy2-port` | `443` | Hysteria2 UDP 端口（可与 Reality TCP 同号） |
| `--tls-cert` / `--tls-key` | 自签 | Hy2 已有证书（须成对）；默认 openssl 自签并打印 SHA256 pin |
| `--hy2-up-mbps` / `--hy2-down-mbps` | 不设=BBR 自动 | Hy2 brutal 带宽标定（**客户端视角**上/下行 Mbps）；填真实带宽 **80–90%**，填虚高反降速 |
| `--hy2-port-hop` | 关 | Hy2 UDP 端口跳跃段如 `20000-30000`；服务端 root+iptables/nft 时自动加 REDIRECT 并给回滚命令，无权限诚实提示跳过 |
| `--srs-routing` | `off` | `on`：sing-box 客户端加 geosite-cn/geoip-cn SRS 分流 + fakeip/DoH DNS；mihomo 给 GEOSITE/GEOIP 片段 |
| `--client-mux` | `auto` | `auto`：relay 关、direct 开（v3.6.4 起）；`on` 强制开、`off` 全关（高丢包防队头阻塞） |

</details>

安装产物在 `/etc/windrush/`（非 root 在 `~/.config/windrush/`）：`credentials.txt` + `nodes.json`（凭据，600，**勿外发**）、`client/` 下全套客户端配置（已填好地址密码）。

### 2. 客户端接入（复制粘贴）

不用问你用什么客户端——安装完 `client/` 里全套都有，拿对应文件即可：

| 客户端 | 文件 | h2mux | relay 链式 |
|---|---|---|---|
| FlClash | `flclash-override.js` | ✅ | ✅ dialer-proxy + 204 优选 |
| Clash Verge Rev | `clash-verge-override.js` | ✅ | ✅ 同上 |
| Mihomo / Clash Meta / Stash / OpenWrt(OpenClash/Nikki) | `mihomo-proxies.yaml` | ✅ | ✅ |
| sing-box / Nekoray / NekoBox / SFA / SFI / Karing / HomeProxy | `sing-box-client.json` | ✅ | ✅ detour |
| Surge 5+ | `surge.conf` | ❌ 不支持 | ✅ underlying-proxy（不导出 Reality/Hy2，文件内明说） |
| Shadowrocket / v2rayN | `uris.txt` / `shadowrocket.conf` | ❌ | 手动设转发（含 vless/hysteria2 URI） |
| Loon | `loon.conf` | ❌ | 策略组（不导出 Reality/Hy2，文件内明说） |
| Quantumult X | `qx.conf` | ❌ | 不支持 SS2022，文件内明说；Trojan 兼容入口已明确不做 |
| 通用订阅 | `sub-base64.txt` | 视客户端 | 节点列表 |

FlClash：把 `flclash-override.js` 复制到 **配置 → 覆写脚本**，只看两个组：🚀 节点选择选 Soliton 节点（relay 默认经 🔗 前置中转的 ⚡ 自动优选到 VPS 最快的前置，也可在 🔗 前置中转里手动指定前置）；direct 直接在 🚀 节点选择里选节点。装有 `qrencode` 时安装结束会打印首节点二维码，手机扫码导入。详细图文见 [接入向导](docs/QUICKSTART.md)。

测速对比：`bash scripts/bench.sh https://www.google.com/generate_204 socks5h://127.0.0.1:7890`（直连 vs 代理 TTFB 中位数）。

### 3. 远程链式 / 多落地（v1.2）

入口机只做加速、流量再链到一台或多台落地机（替代本机回环出口）：

```bash
# 推荐：URI 写文件，避免密码出现在 ps aux 里
cat > /root/remotes.txt <<'EOF'
ss2022://2022-blake3-aes-128-gcm:<落地密码>@<落地IP>:443#jp-1
socks5://<user>:<pass>@<住宅出口IP>:1080#us-resi
EOF
chmod 600 /root/remotes.txt
sudo bash server/install.sh --mode relay --count 3 \
  --remote-targets-file /root/remotes.txt --keep-local-direct
# 单落地也可以直接传：--remote-target 'ss2022://...@host:443#jp-1'
```

多落地默认 `urltest`（每 3 分钟测速、自动切最快、挂了自动故障切换）；`--outbound-strategy selector` 则固定用第一个。`--keep-local-direct` 让首入口（⚡ Soliton 落地）保持本机直连、其余入口走链式；直连永不进 urltest 组（否则直连延迟最低会把流量全吸走）。防环路路由自动生成（私有段、远端 IP/域名直连）。远程密码只写进 `sing-box.json`（600），不会出现在 `nodes.json`、`config.env` 或任何日志里。

### 4. 运维体检与一次性扫码（v1.2 `windrush` CLI）

```bash
windrush status            # 八项体检：环境/服务/监听(TCP+UDP)/204探针/内核/出站/协议/权限
windrush status --json     # 机器可读；退出码 0 健康 / 2 降级 / 1 不健康 / 64 参数错
windrush check             # 多入口并发探活（默认读 nodes.json 的 endpoints）
windrush check --endpoint tcp://<IP>:9080 --endpoint http://<IP>:18080/generate_204
windrush share             # 一次性订阅：打印 URL + 二维码，拉取一次即焚
windrush share --format uri --ttl 180
windrush share --local-only --port 18080   # 最安全：本地 ssh -L 18080:127.0.0.1:18080 user@server 后导入
```

定时巡检一行接 cron 告警：`*/10 * * * * windrush status --json >/dev/null || echo windrush unhealthy | mail -s alert you@example.com`（降级退出码 2、故障 1，按需区分）。

`windrush share` 安全边界（明说）：256-bit 一次性 token、默认 180 秒过期（硬上限 600 秒）、成功拉取后立即销毁、错误请求 10 次自毁、不落日志、内容只在内存生成；但传输是**短时明文 HTTP**（自签 TLS 会被手机客户端拒收），token 本身就是钥匙——不要把 URL 发到公开渠道，介意就用 `--local-only` + `ssh -L`。Soliton 不会替你改防火墙规则：公网拉取需自己放行所用端口。二维码依赖系统 `qrencode`，没有时只打印 URL 并明说（不假装有码）。

### 5. 多协议：SS2022 + Reality + Hysteria2（v1.3）

裸 IP、无域名也能开三协议同机共存，互为备份（SS2022 被干扰时切 Reality，弱网丢包时切 Hy2）：

```bash
sudo bash server/install.sh --mode direct --protocols ss2022,reality,hy2
# 自定义: --reality-port 8443 --reality-sni www.apple.com --hy2-port 9443
# 有域名证书: --tls-cert /path/fullchain.pem --tls-key /path/privkey.pem
```

- **Reality**（TCP/443 + Vision）：零域名零证书，x25519 密钥自动生成（sing-box → cryptography → openssl；都没有时真实安装报错、绝不用占位密钥上线，dry-run 占位会明确标注）。`--reality-sni` 默认 `www.microsoft.com` 只是候选伪装目标站，可换任意支持 TLS1.3+H2 的域名；目标站可用性不做探测，连不上就换一个重装。
- **Hysteria2**（UDP/443）：默认 openssl 自签证书，安装打印 SHA256 pin，客户端配置已带 `fingerprint`/`pinSHA256` 校验；只开跳过校验不核对 pin 有中间人风险，有域名证书优先 `--tls-cert/--tls-key`。无 openssl 又无证书会直接报错说明出路。
- 端口冲突按传输层检测：Reality TCP/443 与 Hy2 UDP/443 可同号；撞 SS2022 端口段/探针端口直接报错。防火墙/安全组记得放行 443/tcp + 443/udp（或你改的端口）。NAT 环境 Reality/Hy2 需自行同号映射（`--public-port` 只映射 SS2022 段）。
- 客户端：Mihomo/sing-box/FlClash/Verge/URI/订阅全含三协议并进自动优选组；Surge/Loon/QX 片段不导出 Reality/Hy2（文件内明说）。三协议流量同样可链远程落地（v1.2 链式出站），`windrush share` 一次性分发多协议订阅，`windrush status` 查 UDP 监听与 Reality 字段完整性（脱敏）。


### 6. 提速调优：Hy2 精细调优 / SRS 分流 / 关 mux（v2.0）

```bash
sudo bash server/install.sh --mode direct --protocols ss2022,reality,hy2 \
  --hy2-up-mbps 80 --hy2-down-mbps 180 --hy2-port-hop 20000-30000 \
  --srs-routing on
# 高丢包线路再加: --client-mux off --remote-mux off
```

- **brutal 带宽标定**：`--hy2-up-mbps/--hy2-down-mbps` 是**客户端视角**的真实上/下行（服务端入站自动互换写入）。brutal 按标定值恒定发包、不看丢包退让：**填真实带宽的 80–90%**，填虚高会过量发包、队列溢出，**反而降速甚至断流**；拿不准就宁可填低或不填（不填走 BBR 自动）。带宽随网络变化（换 Wi-Fi/流量）时标定会失准，这是 brutal 的固有取舍。
- **端口跳跃**：`--hy2-port-hop 20000-30000` 让客户端在段内轮换 UDP 端口（抗单端口 QoS/封堵）。客户端 mihomo `ports`、sing-box `server_ports`、URI `host:443,20000-30000` 自动写入；服务端生成 `hy2-port-hop.sh`（iptables 优先、nft 兜底，`apply|rollback`），安装时 root 且有 iptables/nft 就自动 apply 并打印回滚命令，无权限/无工具则**明说跳过**并给手动命令（绝不假装生效）。注意：安全组要放行**整个 UDP 段**；规则**不跨重启持久化**，重启后重跑 `sudo bash /etc/windrush/hy2-port-hop.sh apply`；卸载时自动 rollback。跳跃段与 SS2022 UDP 端口段重叠会被拒绝（REDIRECT 会偷走 SS2022 的 UDP 流量）。
- **SRS 分流 + DNS 冷启动**（`--srs-routing on`，默认关）：sing-box 客户端生成 `route.rule_set`（geosite-cn/geoip-cn 远程 SRS，国内直连、其余走 Soliton 优选组）+ `dns` 段（fakeip 秒回 + 远程 DoH 占位 `dns.google`，可改成你自己的解析器；国内域名走本地 DNS）。国内流量不再绕道 VPS、DNS 不再冷启动等解析。需 sing-box ≥ 1.12 的 dns 格式；规则集经代理下载（`download_detour`），首次启动需能连上代理。mihomo 文件内附 GEOSITE/GEOIP 规则片段（注释形式，取消注释合并进主配置，需备 geodata），不直接覆盖你现有 rules。FlClash/Verge 覆写脚本不注入分流（保持只管节点）。
- **高丢包关 mux**：mux 复用一条 TCP 承载所有流，丢一个包整条连接队头阻塞。v3.6.4 起默认已收口：`--client-mux auto`（relay 关、direct 开）+ `--remote-mux off`；高丢包线路再加 `--client-mux off` 全关，每请求独立连接、互不拖累；低丢包直连线路可 `--client-mux on` 强制开，握手复用收益更大。

## 自测是否真提速（bench）

部署前存基线，部署后对比，别凭感觉：

```bash
windrush bench --save before.json      # 部署前
windrush bench --compare before.json   # 部署后：冷/热 TTFB、DNS/TCP/TLS 分段、p50/p95
windrush bench --runs 10 --json        # 机器可读
```

v3.6.5 起，`bench` 的 TTFB 计到首个 HTTP 响应字节可读；`cold_total_ms` / `warm_total_ms` 另计完整读取。仅完整的 2xx 请求计入统计。报告中的 `timing` 须一致，旧基线请重新 `--save`。对端关闭连接时热测可能没有样本，不代表零延迟。使用无敏感参数的小型测试 URL，报告保留 URL。±5% 只是冷请求中位数变化的提示线，不是统计显著性或提速保证。

v3.6.4 引入的 `bash scripts/doctor.sh`（只读体检）与 `bash scripts/peakbench.sh`（晚高峰测量）保持原行为，和 `bench` 不是同一个工具。

判断某个改动（如开/关 mux、鼠流池）到底有没有用，用配对交替模式，别拿两个时段的单臂数字硬比：

```bash
bash scripts/peakbench.sh --proxy socks5h://127.0.0.1:18080 \
  --proxy-b socks5h://127.0.0.1:18081 --save night1.json
```

默认 10 轮 ABBA 交替（每块 10 次、块间隔 2 秒、每臂预热 1 次），penalized p50 配对差值裁决：中位改善 ≥10%、≥80% 轮同向、AB/BA 无次序冲突、汇总 p95 不恶化 >5% 才记 `CANDIDATE_IMPROVED`，其余诚实判 `INCONCLUSIVE`/`FAIL`。该工具不改配置、不宣称提速；**真实手机 3 晚高峰配对实测尚未完成**，三晚全过才记候选收益。双入口搭建（Termux / USB 网络共享 + 双入站 sing-box）、单变量约束与完整协议见 [docs/peakbench-paired.md](docs/peakbench-paired.md)。

![bench 对比演示](docs/assets/bench-compare.svg)

非交互部署与配置复用：`bash server/install.sh --yes`（planner 推荐+安全默认，不提问）；`--save-config profile.json` 保存脱敏参数（不含密码），迁移时 `--config profile.json --yes` 一键复用。

## 升级与回滚

```bash
sudo bash server/upgrade.sh     # 保留配置与密码平滑升级（先备份）
sudo bash server/uninstall.sh   # 一键卸载：停服务、删调优、恢复 sysctl（--purge 彻底清理 / --restore <备份> 回滚）
```

客户端回滚：切回原节点或移除覆写脚本，原订阅全程未动。版本规则见 [版本与升级](docs/VERSIONING.md)，变更记录见 [CHANGELOG](CHANGELOG.md)。

## 路线图

- [x] **v1.0.0** 内核调优 + SS2022/h2mux + 204 探针 + 三模式 + 一键接入 + 客户端脚本自动生成
- [x] **v1.1.0** 全环境 + 全客户端底座：模块化重构、全发行版/OpenVZ/LXC/老内核/OpenRC/非 root 自适应降级、IPv6-only/NAT 修复、全客户端导出（FlClash/Verge/Mihomo-Stash-OpenWrt/sing-box-Nekoray/Surge/Shadowrocket/Loon/QX 标注/订阅/二维码）、探针双栈（随机路径已于 v2.0.1 取消）、SOCKS5/HTTP 回环、`scripts/bench.sh`、多环境测试矩阵
- [x] **v1.2.0** 多拓扑 + 可观测 + 易分发：远程链式出站、多落地 urltest/selector、`windrush status` 体检、一次性 token 临时订阅扫码导入、`windrush check` 多入口健康检查
- [x] **v1.3.0** 零域名多协议：VLESS-Reality + Hysteria2 与 SS2022 同机共存、全客户端导出、status UDP/Reality 检查
- [x] **v2.0.0** 提速定版：Hy2 brutal 带宽标定 + UDP 端口跳跃（REDIRECT 脚本可回滚）、SRS 规则集分流 + fakeip DNS、高丢包关客户端 mux；全部默认保持 v1.3 行为
- [x] **v3.0.0** 全覆盖版：直连>中转>指定IP、只读探测已有节点/面板（零凭据）、场景决策无损并行、`--detect-only`/`--mode auto|egress|router`
- [x] **v3.1.0** 真实提速验证：`windrush bench` 冷/热 TTFB 前后对比+诚实负优化提示、探测扩展（v2ray-agent/宝塔/1Panel/WARP）、`--yes` 非交互+脱敏配置复用、脚本化 SVG 文档截图
- [x] **v3.2.0** Top3 创造性提速：分层分流+住宅静态剥离、大小流隔离、双线热备竞速（[docs/TOP3.md](docs/TOP3.md)）
- [x] **v3.2.1** 治本攻坚中转段：initcwnd/MSS/保活、h2mux 抗队头阻塞、通用多机场覆写
- [x] **v3.3.0** 两分组通用脚本：节点选择+前置中转(自动)，多机场适配
- [x] **v3.3.1** 两分组映射治本：嵌套分组递归判定、前置池含单个香港、Mihomo 无重名组、tolerance 全客户端统一 40
- [x] **v3.4.0** proxy-providers 订阅覆盖：use 注入两分组+⚡自动、信息节点 exclude-filter、无内联节点时 ⚡自动 不放 DIRECT
- [x] **v3.5.0** 隧道保温（v3.6.0 已砍：保活锁死劣化连接）
- [x] **v3.6.0** 核心审计整治：砍保温组、retries2 快速失败、initcwnd 回调（客户端三项参数已于 v3.6.2 纠偏）
- [x] **v3.6.1** 改名 Soliton 孤波（仓库迁移、旧变量/目录/CLI 兼容保留）
- [x] **v3.6.2** Soliton Laminar（孤波层流）命名落地，实验层 shadow/soak/continuity 入库默认关闭
- [x] **v3.6.3** Laminar 鼠象分层：晚高峰实测证伪宽槽位，默认 safe 纯 SS + 鼠流实验开关组 + QUIC 开关
- [x] **v3.6.4** 诚实与安全收口：fq 真下发+doctor/peakbench（含配对 ABBA 实测）、配置事务、探针降频、mux 默认 auto/off、egress fail-closed、特殊字符密码（不宣称新提速）
- [ ] **v3.7.0 门槛**：真实设备排队窗口数据 + 晚高峰公网长测过关后，α 闭环才评估合入默认链路
- **性能天花板**（agy 2026-12-27 评估）：直连出口已撞物理 RTT 天花板，调参只能再抠 <8%；住宅出口与晚高峰 P95 仍有真实空间。真实提速项与玄学清单见 [docs/PERFORMANCE.md](docs/PERFORMANCE.md)
- **明确不做**（agy 提速评估定版）：Trojan/TUIC——与 Reality/Hy2 功能重叠、强依赖域名+可信 TLS，协议层已近天花板，加协议不提速；ACME 证书自动化——只服务于 Trojan/TUIC 的域名生态，Hy2 自签+pin 已够用；多用户——是管理功能不是提速项，单用户自建定位不变。后续只接受能实测提速的改动

## FAQ

<details>
<summary><strong>h2mux 首次连接偶发超时正常吗？</strong></summary>
正常。冷启动建立首批复用通道时偶发一次，通道保活后稳定。
</details>

<details>
<summary><strong>直连模式要开探针端口吗？</strong></summary>
不需要。direct 默认不启探针，只放行加速入口端口（默认 9080/tcp）。
</details>

<details>
<summary><strong>能加速游戏吗？</strong></summary>
不能。本方案面向首包延迟与短连接（网页/API/AI 对话）；v1.3 的 Hysteria2 是 UDP 代理通道（弱网更稳），但不是游戏加速，不保证游戏延迟。
</details>

<details>
<summary><strong>为什么我的收益和 README 不一样？</strong></summary>
收益取决于链路 RTT 与丢包。原链路延迟极低（&lt;30ms）时省一次握手的绝对值自然小；链路越长、跳数越多越明显。
</details>

<details>
<summary><strong>会不会影响我原来的节点？</strong></summary>
不会。Soliton 是独立端口独立服务，原节点全程不动，客户端切回即回滚。
</details>

## 免责声明与许可

请遵守所在地区法律法规及服务器/网络服务商条款。本项目基于 [MIT License](LICENSE) 开源。
