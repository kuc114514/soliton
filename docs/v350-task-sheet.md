# WindRush 每日改进任务单 2026-12-29

Chen 原话：风驰每天都要改进，和 agy 讨论一个真实改进点落地发版，README 全局同步，无真实改进不硬凑，博客/Threads 不自动发，脚本保持两分组通用多机场。

现状 v3.4.0 已发布。agy 定版（docs/agy-v350-design.txt）：隧道保温隐藏组 WindRush-KeepWarm，治闲置冷启动+补全链路探活盲区；不改 smux 参数（与 min-streams 1 冲突、无真机 A/B）、不做 fake-ip/tun/quickack（兼容/真机验证不足）。
Muse 修正：direct 模式可见组恒 1（agy 断言写 2，与现状不符）；保温只探 SS 风驰节点首个。
验收：三处覆写+Mihomo YAML 同步、test-matrix 全过、文档全局同步、GitHub main+Release v3.5.0 验证、不动 Chen 手机脚本/VPS。
