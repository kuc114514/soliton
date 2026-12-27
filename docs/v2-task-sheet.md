# WindRush v2 更迭任务单（给 agy）

你是设计/代码/方案专家，指挥我（Muse，执行者）。Chen 原话：「跟agy讨论一下这个下一版的更迭。我感觉这个适用范围还不够，要继续扩展范围，生成一站式脚本，方便满足所有用户。比如人家不用fclash的怎么办？人家vps上内核不同怎么办？我只是举例子，不能局限于这里」

目标：风驰 WindRush（已开源 v1.0.0，github.com/kuc114514/windrush，本地 ~/workspace/latency-accel/）下一版更迭讨论 + 第一期落地。适用范围全面扩展，一站式脚本满足所有用户。

现状 v1.0.0：Debian/Ubuntu + root；内核调优 BBR/fq 等；sing-box SS2022+h2mux；204 探针；relay/direct/kernel-only 三模式；客户端只生成 FlClash / Clash Verge 覆写脚本；get.sh 一键交互；upgrade/uninstall；CHANGELOG/Roadmap 已有（v1.1 bench/探针随机路径/SOCKS回环，v1.2 健康检查/监控，v2.0 Hy2/TUIC/Surge/Shadowrocket 片段）。

约束：质量优先、向后兼容 v1 配置与密码平滑升级、脱敏（无真实 IP/密码）、不吹牛（不适用场景明说）、一站式但不臃肿、脚本可回滚。Chen 举例只是例子，不能局限：请从用户全景出发系统扩展。

请你系统讨论并交付：
1) 方案决策：v2 架构（环境探测层/协议层/客户端生成层/拓扑层怎么分）、一站式脚本形态（单文件向导 vs 模块化）
2) 适用范围扩展矩阵，至少覆盖并超出以下维度，逐项给支持方式与降级策略：
   - 客户端：FlClash/Clash Verge/Surge/Shadowrocket/Stash/Sing-box/Quantumult X/Loon/v2rayN/nekoray/OpenWrt 软路由/通用订阅链接/二维码
   - VPS 系统/内核：Debian/Ubuntu/CentOS/RHEL/Alpine/Arch、OpenVZ/LXC 无调优权限、内核版本差异 BBR 可用性、systemd/OpenRC、无 root/容器
   - 协议：SS2022/Hysteria2/TUIC/Reality/VLESS/Trojan/WireGuard，各自适用与取舍
   - 拓扑：直连/中转/链式/住宅/多入口负载/多落地
   - 网络：IPv6-only/双栈、NAT/端口受限、UDP 不通
   - 自动检测环境自适应降级：一站式交互向导问最少问题、生成各客户端配置
3) 版本路线分期 v1.1/v1.2/v2.0（每期范围/优先级/为什么这个顺序）
4) 第一期（本次立即落地）具体文件清单与代码设计，能直接写的代码请写出或给伪代码到可执行粒度
5) 验收标准（可逐条打勾，含 dry-run/多环境模拟测试矩阵）
6) 回滚办法

不要问我设计意见，直接定。篇幅要实，不要空话。
