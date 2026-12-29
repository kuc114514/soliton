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
