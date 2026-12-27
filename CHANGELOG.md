# Changelog

本项目遵循 [语义化版本](https://semver.org/lang/zh-CN/)：`主版本.次版本.修订号`。
主版本 = 不兼容变更，次版本 = 向后兼容新功能，修订号 = 向后兼容修复。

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
