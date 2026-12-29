# Continuity 活迁移原型（EXPERIMENTAL，默认关闭）

本地回环（loopback）双载体 make-before-break 活迁移机制原型：劣化未断时
先建新载体、重放未确认字节、再断旧载体，epoch fencing 拒绝旧帧。
纯机制级验证，不是公网协议，不接管用户流量，不随默认安装启用。

- `python3 -m continuity.demo`：1MiB 传输中注入静默黑洞，自动切载体，
  收发 SHA256 一致。
- `python3 continuity/test_continuity.py`：12/12。

诚实边界：字节重放/连接迁移已有业界先验（MPTCP、QUIC migration 等），
本原型做的是工程组合与策略标定，不宣称原理发明。真实链路 50 次切换
零断连门槛未过前，不进默认链路。
