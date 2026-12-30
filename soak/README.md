# Soliton Laminar 真实链路长测包 + 演示（EXPERIMENTAL，默认关闭）

真实设备只读长测采样与一条命令机制演示。随 v3.6.2 入库，默认不启用。

## 诚实分层（红线）
- `[LOOPBACK-DEMO]`：本机机制演示（闭环 A/B、灰故障活迁移），不是公网结果。
- `[REAL-DEVICE-SHADOW]`：真实设备影子采样，只测不控。A/B 是 ABBA
  排程标签，控制器尚未接真实 socket，**不宣称处理效应**。
- 沙箱/代理出口上跑采样只能证明工具能跑、如实报空，
  不能冒充真实链路 R_ctrl/晚高峰数据。

## 现在测（真实设备，家宽/手机热点下的 Linux 机器）
```bash
python3 soak/longtest.py --minutes 10 --out soak/runs/now --device-tag home
# 晚高峰满测（同一命令）：
python3 soak/longtest.py --minutes 120 --out soak/runs/peak --device-tag home
python3 soak/longtest.py --plan-only --minutes 120   # 看 ABBA 排程
```
1Hz 采样 JSONL（隐私截断 /24、无 payload/SNI），结束生成
`manifest.json`（SHA256 + 汇总 + 门槛）。门槛：有效率 ≥98%、
隐私泄露 =0；排队窗口（q>15ms）才看 R_ctrl/R_blind 中位。
回滚：纯只读进程，Ctrl+C 即停，无路由/sysctl 改动。

## 一条命令演示
```bash
bash soak/demo.sh                              # ~45s, loopback 机制
bash soak/demo.sh --real-data soak/runs/now/manifest.json
```
任一子检查失败退出码非 0。验收：连跑 3 次 PASS、无孤儿进程。

## 下一道门
真实设备排队窗口 R_ctrl/R_blind 真值 + 晚高峰长测数据，过门槛才
v3.6.3→v3.7.0；畅通态（基线 P99 低）结论分支是「零伤害」，
不人为造拥塞冒充晚高峰。

## 排队延迟与可观测性

`manifest.json` 的 `summary` 保留原字段，另提供：

- `q_delay_ms`：每秒所有可观测 TCP 连接中最大的 `max(RTT - minRTT, 0)` 的分布。它是排队延迟估计，不是端到端 RTT，也不是每个包的时延。
- `q_delay_abs_delta_ms`：连续两个有效秒槽的上述最大值之差的绝对值。它描述波动，最大值可能来自不同连接；断采、缺值、失败均打断序列。
- 两项均输出 `n` 及 `p50/p95/p99`，按 0.1 ms 分桶，最近秩法；无数据时分位值为 null。样本少时不要把 P99 当作稳定的尾延迟结论。
- `q_coverage`：有延迟读数的秒槽数 / 计划秒数。`failed_samples` 为采集失败次数；`missed_slots` 为未执行的秒槽数。`valid_rate` 仍然只衡量采集成功率，不能保证有延迟数据。比较前先查看覆盖率和 n。
- `slot_s` 从 1 开始，按所结束的秒给样本标记区段（第 1–30 秒为过渡，第 31–600 秒为 A）。上述全程统计包含过渡期，不是处理效果比较。

## 离线复核（仓库根目录，Python 3.10+）

```sh
python3 soak/test_metrics.py
python3 soak/test_stream.py
# 在有原版 Git 历史的目录做可选基准，不需要联网或 root：
git show 8b2bcb3:shadow/observer.py > /tmp/soliton-old-observer.py
python3 soak/test_metrics.py --bench /tmp/soliton-old-observer.py
python3 soak/test_stream.py --compare
```

基准使用 5000 条合成的已建立连接，比较稳定状态下的单轮 Python 处理耗时中位数和 tracemalloc 临时分配峰值。未计入 ss 进程、输入生成或网络传输；只加载可信的本地基准模块。

## R5 时镜：离线回放、回归判定和黑匣子

```sh
python3 soak/timemirror.py --demo --html demo.html --json demo.json
python3 soak/longtest.py --minutes 30 --out soak/runs/new --blackbox
python3 soak/timemirror.py soak/runs/new/manifest.json --html replay.html
python3 soak/timemirror.py soak/runs/base/manifest.json soak/runs/new/manifest.json --html compare.html --json compare.json
python3 soak/test_timemirror.py -v
```

仅离线重算已有观测，不启动新旧程序发送流量、不改动系统配置。需 R2+ 的 slot_s 字段，1 Hz 严格递增，输入为同目录 manifest.json 和 samples.jsonl。逐行重算摘要并核对 SHA256；校验一致不证明采集来源可信。只投影相对秒、采样成败、排队估计、网卡接收速率和连接数，不带设备标签、地址与绝对时间。每次长测请用独立目录。输出 HTML 自包含，默认只画至多 600 个时间格，每格保留峰值；判定使用全部有效样本。合成演示不代表公网结果。

两份报告需同样时长、同类来源；每份至少 1000 秒、有效率 ≥98%、延迟及接收数据覆盖率各 ≥95%、有效延迟样本至少 1000。缺数据退出 2。候选排队估计 P50/95/99 任一升幅超过 max(2 ms, 基线的 10%)、连续 >15 ms 时长增加超过 5 秒、最长缺口超过 max(2 秒, 基线+1 秒)、或平均接收量下降超过 10%，退出 1。通过退出 0；处理错误退出 3。单记录及演示模式只要成功生成报告就退出 0，不表示通过。阈值为工程启发式，不是统计显著性或发布保证。仅在同环境同负载下解释差异，接收量与可用带宽并不等价；尚未测量 CPU 或 RSS 回归。

--blackbox 为可选项，内存保留最近 10 个样本及最高排队延迟（≥50ms）、首次采样失败、最长漏采缺口的事件窗口，正常结束写 blackbox.json；离线回放始终重建窗口。每类最多一条，前后最多 10 秒，尾部缺口以首次缺失秒为锚点。该功能不替代原始日志；非正常退出不保证输出黑匣子文件。

## R6：短时尖峰、预算和配对复测

```sh
python3 soak/timemirror.py --demo --html mirror.html --json mirror.json
python3 soak/longtest.py --minutes 120 --resources --blackbox --out soak/runs/new
python3 soak/timemirror.py soak/runs/base/manifest.json soak/runs/new/manifest.json --require-resources --html result.html
python3 soak/test_lens.py -v
```

- 在 R5 阈值外，对比连续 5 秒、60 秒、3600 秒窗口均值的最大值。精度 0.1 ms，1 Hz，重叠窗口，不跨缺失或失败。若双方均有完整窗口，候选比基线增加超过 max(5 ms, 25%) 即告警。没有可比窗口显示 —，不算该项通过。另计排队估计 ≥100 ms 的秒数和事件数，增加至少 3 秒触发告警。不是逐包时延；1 Hz 可能完全漏掉亚秒波动。
- `--resources` 记录采集器自身的 CPU 增量（含已回收子进程，按采样次取均值）、Linux /proc/self/statm 常驻内存采样峰值和单次 observer.sample 墙钟耗时最大值。不是 sing-box 或整机指标。仅双方三项覆盖都达 95% 才比较；旧日志未测量时默认跳过，`--require-resources` 则判数据不足（双记录模式）。阈值依次为相对基线增加超过 max(25%,2 ms)、max(20%,4 MiB)、max(50%,50 ms)。不表示已经定位故障根因。
- 五个演示均为合成，含 901–903 秒三次 230 ms 排队估计、CPU 2→9 ms 两个独立反例。脚本不会修改系统设置。

### 多轮配对

`python3 soak/repeat.py --metric 5 --pair A1/manifest.json B1/manifest.json --pair A2/manifest.json B2/manifest.json ...`；每对必须独立、同负载同期同长，预先选定指标 5/60/3600/p99，不根据结果换指标。建议交替测试次序。拒绝重复的数值轨迹、标记为合成的记录和数据不合格的配对，但无法验证实际独立性。去掉平局后至少 6 对，统计候选高/低次数，对差值方向做双侧精确符号检验；p<0.05 才给方向判断。p 不是方案更好的概率，显著也不保证幅度有实际价值。单对任何回归仍阻止整体通过。退出码 0 改善且无告警，1 存在告警或显著变差，2 证据不足，3 输入错误。
