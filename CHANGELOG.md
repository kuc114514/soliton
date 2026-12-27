# Changelog

本项目遵循 [语义化版本](https://semver.org/lang/zh-CN/)：`主版本.次版本.修订号`。
主版本 = 不兼容变更，次版本 = 向后兼容新功能，修订号 = 向后兼容修复。

## [1.2.0] - 2026-12-27

多拓扑 + 可观测 + 易分发。100% 向后兼容 v1.1.0：不传 `--remote-target` 时生成的 sing-box 配置与 v1.1 语义一致，原配置、密码、204 探针路径不变；`nodes.json` 新增可选字段 `schema_version: "1.2"` / `chain` / `endpoints`，v1.1 格式仍可被 `gen_clients.py` 与 `windrush check` 直接读取。

### 新增
- 远程链式出站 + 多落地：`--remote-target`（可重复）/ `--remote-targets-file`（推荐，密码不进进程列表），支持 `ss2022://method:pass@host:port#tag` 与 `socks5://[user:pass@]host:port#tag`（含 IPv6 `[addr]:port` 与 `host:port:ss2022:pass` 简写）；`--outbound-strategy urltest|selector`（自动测速故障切换 / 固定主选）、`--remote-mux on|off`、`--urltest-url`、`--keep-local-direct`（首入口保留本机直连，direct 永不进 urltest 组）；自动生成防环路路由（私有段/远端 IP/域名直连）。远程密码只进 `sing-box.json`（600），不进 `nodes.json`/`config.env`/日志
- `windrush` CLI（纯 Python3 stdlib，安装到 `/usr/local/bin/windrush` 或 `~/.local/bin/windrush`）：
  - `windrush status [--json]` 七项体检（runtime/service/listen/probe_204/kernel/outbounds/security），退出码 0 healthy / 2 degraded / 1 unhealthy / 64 参数错误；OpenVZ/容器/无 root 时内核项只 skip 不误报；白名单字段输出，绝不打印任何密码
  - `windrush check` 多入口并发探活（`--endpoint` 可重复 / `--endpoints-file` / 默认读 `nodes.json` 的 `endpoints`，http(s) 期望 204、tcp:// 建连），退出码 0 全通 / 2 部分 / 1 全挂
  - `windrush share` 一次性 token 临时订阅：256-bit token、默认 180s（硬上限 600s）、成功拉取后即焚（`--max-uses`）、错误请求 10 次自毁（退出码 3）、HEAD/OPTIONS 返回 405 不消耗次数、`no-store` 防缓存头、不落日志、内存生成不落盘；`--format clash|singbox|uri`、`--local-only`（配 `ssh -L` 最安全）；二维码优先 `qrencode`，无则明说并打印 URL。诚实边界：短时明文 HTTP，靠一次性 token 保护，不自动改防火墙
- 多入口客户端分组：节点数 >1 时 Mihomo YAML 与 sing-box 客户端配置自动带 `url-test`/`urltest` 自动优选组
- 测试矩阵扩展至 96 项（远程链式/status/check/share/兼容全覆盖）

### 变更
- `server/upgrade.sh`：旧安装若用了远程链会明确警告无法自动恢复（远程 URI/密码从不落盘存储），需重跑 install 带 `--remote-targets-file`
- `server/uninstall.sh` 同步删除已安装的 `windrush` CLI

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
