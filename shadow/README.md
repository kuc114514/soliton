# Soliton Laminar 影子观测 + α 控制器（EXPERIMENTAL，默认关闭）

Soliton Laminar（孤波层流）实验层：只读影子观测 + 闭环低排队控窗原型
（W = α·C·RTTmin/N，α∈[1.0,1.15]）。随 v3.6.2 入库但默认不启用、
不接管用户流量；真实设备与晚高峰长测过门槛后才评估合入默认链路。

## What landed

- `observer.py` — shadow observer, observe-only by construction (no
  socket/route/qdisc writes). Sources: `/proc/net/dev` NIC counters +
  `ss -tinH` TCP_INFO, no root. Privacy: no payload/SNI/domain, remote
  truncated to /24 or /48, flow id salted hash (salt dies with process).
  Classifies bulk/interactive/streaming/blind-quic by rate+asymmetry
  (no DPI), estimates q_delay = srtt - min_rtt, reports dual-calibre
  R_ctrl_tcp / R_ctrl_owned and R_blind.
- `controller.py` — alpha controller pure state machine,
  W = alpha*C*RTTmin/N, alpha locked to Phase-0 band [1.0, 1.15],
  OBSERVE/CLAMP_ACTIVE/PROBE_CAP/BYPASS_FALLBACK with hysteresis,
  blind-spot/zero-window/throughput-collapse forced fallback.
  Caller applies W to owned TCP sockets only; alpha never below 1.0
  to fight QUIC (starves TCP, saves nothing).
- `test_shadow.py` — 5 tests: ss parse+privacy, classify+R_ctrl,
  observe->clamp hysteresis, alpha band+N split, all fallbacks.

## Evidence (2026-12-29)

- `python3 test_shadow.py`: 5/5 PASS.
- Regression: continuity 12/12 OK, guard 4/4 PASS.
- Live sandbox sample 5s: flows=0 — observer runs and reports honestly
  empty; it does NOT manufacture R_ctrl data.
  Real R_ctrl / protocol share needs a real user device sample
  (home broadband / phone), which is the next gate.

## Closed-loop A/B (2026-12-29, mechanism-level PASS)

`closed_loop_ab.py` wires the controller into the user-space bottleneck
with estimated signals only (no bottleneck-truth peeking). A/B0/B1 x N=1/2/4: B1 interactive
P99 -95% vs A at all N, bulk loss <=0.7%, disconnects 0, no starvation,
B1 matches the fixed-alpha oracle anchor B0. Blind-spot injection first
failed the <=5s fallback gate (6.72s; design's 5s hold contradicted the
5s end-to-end gate), fixed with dual debounce (2.5s regular / 1.0s
deep-blind, agy review), retest 2.71s, recovery 99% of baseline.
Capacity step 20->10->20Mbps converges both ways, PROBE_CAP exercised.
Full numbers: `CLOSED-LOOP-RESULTS.md`.

## Gates before any release claim

- Real-device shadow sample: R_ctrl_tcp/owned, R_blind, q_delay
  distribution in queueing windows (q>15ms).
- Real-link long test (peak hours, real BBR server response).
- Only then v3.6.3 -> v3.7.0 small steps. No BBR/real-ISP claim
  from VM simulation; no invention claim (rwnd clamping prior art).
