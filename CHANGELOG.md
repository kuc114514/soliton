# Changelog

本项目遵循 [语义化版本](https://semver.org/lang/zh-CN/)：`主版本.次版本.修订号`。
主版本 = 不兼容变更，次版本 = 向后兼容新功能，修订号 = 向后兼容修复。

## [1.1.0] - 2026-12-27

全环境 + 全客户端底座。最大痛点「装不上」和「不用 FlClash 就没法用」一次打通，100% 向后兼容 v1.0.0（配置与密码平滑升级、探针路径保留）。

### 新增
- 环境探测层：发行版/包管理器/虚拟化/内核与 BBR/Init/权限/IPv4-IPv6/NAT/防火墙一屏体检，支持 `WR_MOCK_*` 注入测试
- 全 Linux 适配：Debian/Ubuntu/CentOS/RHEL/Rocky/Alma/Alpine/Arch；OpenVZ/非特权 LXC/容器无 sysctl 权限自动降级仅应用层加速；老内核无 BBR 降级 cubic、无 fq 降级 fq_codel，逐键写入单项失败不中断
- 服务托管三合一：systemd / OpenRC / systemd --user / 无 init 时 `windrush-ctl.sh` 守护；无 root 用户态安装（`~/.config/windrush`）
- 全客户端导出：标准中间文件 `nodes.json` + 零依赖 `gen_clients.py` 一次渲染 FlClash / Clash Verge / Mihomo-Stash-OpenWrt YAML / sing-box-Nekoray JSON / Surge / Shadowrocket / Loon / Quantumult X（不支持 SS2022 明说）/ 标准 URI / Base64 订阅，终端二维码（有 qrencode 时）
- SOCKS5/HTTP 回环出站（`--target-proto socks|http`，住宅出口直连）；direct 多入口
- IPv6-only 修复（URI/探针 URL 方括号）、NAT `--public-host/--public-port`、UDP 不通 `--no-udp`
- 204 探针双栈 `::` + 随机路径防扫描（全新安装 `/p/xxxx`，升级保留 `/generate_204` 不破坏旧客户端）
- `scripts/bench.sh` TTFB 对比测速；`tests/test-matrix.sh` 9 环境 mock 验收矩阵
- `get.sh` 无 git 时 tarball 降级、非 root 引导；卸载 `--purge` / `--restore <备份>` 一键回滚

### 变更
- 安装器模块化拆分 `server/lib/{detect,kernel,pkg,service,singbox}.sh` + `gen_clients.py`，干掉 sed/awk 拼客户端配置
- sing-box 二进制按架构/发行版直下 GitHub Release（amd64/arm64/armv7，Alpine musl）

## [1.0.0] - 2026-12-27

首个正式版。定位从「中转专用脚本」泛化为通用低延迟加速套件，定名风驰 WindRush。

### 新增
- 三种运行模式：`relay`（中转+多出口回环+204探针）/ `direct`（直连单入口）/ `kernel-only`（仅内核调优）
- 一键接入：`get.sh` 一条命令交互安装，自动生成填好 IP/密码的 FlClash / Clash Verge 覆写脚本
- 升级脚本 `server/upgrade.sh`：备份后保留配置与密码平滑升级
- 客户端模板 `MODE` 开关（relay/direct），配置区集中在文件顶部
- 接入向导 `docs/QUICKSTART.md`、版本说明 `docs/VERSIONING.md`
- 204 探针改多线程，避免并发测速排队造成假性高延迟

### 变更
- 项目名 latency-accel → 风驰 WindRush（仓库 windrush）
- 配置目录 `/etc/latency-accel` → `/etc/windrush`，sysctl `99-latency-accel.conf` → `99-windrush.conf`，服务名 `windrush` / `windrush-probe`
- 环境变量前缀 `ACCEL_*` → `WINDRUSH_*`（旧前缀仍兼容读取）

### 核心能力（自测）
- 内核调优：BBR+fq、slow_start_after_idle=0、notsent_lowat、Fast Open、MTU 探测
- sing-box SS2022 + h2mux 连接复用，消除跨海重复握手
- 204 探针真实 RTT 优选前置
- 自测 TTFB：落地 0.39–0.42s → ≈0.21s；住宅出口 2.08–2.33s → 1.47–1.55s
