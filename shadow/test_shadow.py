#!/usr/bin/env python3
"""Shadow observer + alpha controller tests. Run: python3 test_shadow.py"""
import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from observer import ShadowObserver, parse_ss, truncate_addr
from controller import AlphaController, Reading, ALPHA_MIN, ALPHA_MAX

SS = """ESTAB 0 0 192.168.1.5:51000 203.0.113.77:443
\t cubic wscale:7,7 rtt:180.5/20 minrtt:40.0 bytes_sent:100000 bytes_received:5000000 delivery_rate 20Mbps
ESTAB 0 0 192.168.1.5:51001 198.51.100.9:22
\t cubic rtt:45.0/5 minrtt:42.0 bytes_sent:50000 bytes_received:60000
TIME-WAIT 0 0 192.168.1.5:51002 198.51.100.9:443
"""

def test_parse_and_privacy():
    flows = parse_ss(SS, now=1000.0)
    assert len(flows) == 2, flows
    assert flows[0].rx_bytes == 5_000_000 and flows[0].rtt_ms == 180.5
    assert flows[0].q_delay_ms == 140.5
    assert flows[0].remote_prefix == "203.0.113.0/24"  # host part gone
    assert "77" not in flows[0].remote_prefix
    assert truncate_addr("[2001:db8:abcd:1234::1]:443") == "2001:db8:abcd::/48"

def test_classify_and_rctrl():
    obs = ShadowObserver()
    obs.sample(ss_text=SS, nic_rx=10_000_000, now=1000.0)
    ss2 = SS.replace("bytes_received:5000000", "bytes_received:9000000") \
            .replace("bytes_received:60000", "bytes_received:70000")
    # bulk flow aged via first_seen backdate, 4MB in 10s = 400KB/s, asym high
    for f in obs.flows.values():
        f.first_seen = 990.0
    s = obs.sample(ss_text=ss2, nic_rx=14_100_000, now=1010.0)
    assert s["by_class_Bps"].get("bulk", 0) >= 390_000, s
    assert s["by_class_Bps"].get("interactive", 0) >= 900, s
    assert s["R_ctrl_tcp"] is not None and 0.9 < s["R_ctrl_tcp"] <= 1.0, s
    assert s["R_ctrl_owned"] == 0.0  # nothing owned in shadow sample
    assert s["q_delay_ms_max"] == 140.5

def R(q=50.0, n=1, rctrl=0.8, cap=2_500_000.0, rttmin=40.0, total=2_400_000.0, zw=0.0):
    return Reading(q_delay_ms=q, rtt_min_ms=rttmin, capacity_Bps=cap,
                   n_bulk=n, r_ctrl_owned=rctrl, total_Bps=total, zero_window_ms=zw)

def test_observe_to_clamp_hysteresis():
    c = AlphaController()
    for i in range(2):
        st, w = c.step(R(), now=i * 0.1)
        assert st == "OBSERVE" and w is None
    st, w = c.step(R(), now=0.2)
    assert st == "CLAMP_ACTIVE" and w is not None
    # W = 1.10 * 2.5MB/s * 40ms / 1 = 110000
    assert w == 110_000, w
    # low R_ctrl never enters clamp
    c2 = AlphaController()
    for i in range(5):
        st, _ = c2.step(R(rctrl=0.2), now=i * 0.1)
    assert st == "OBSERVE"

def test_alpha_band_and_n_split():
    c = AlphaController(state="CLAMP_ACTIVE", alpha=1.10)
    for i in range(40):  # sustained queue: alpha floors at 1.0, never below
        c.step(R(q=80.0), now=i * 0.1)
    assert c.alpha == ALPHA_MIN, c.alpha
    c = AlphaController(state="CLAMP_ACTIVE", alpha=1.10)
    for i in range(40):  # no queue: alpha caps at 1.15 (probe excursions ok)
        c.step(R(q=6.0), now=i * 0.1)
        assert ALPHA_MIN <= c.alpha <= ALPHA_MAX
    # N split: 4 bulk flows -> quarter window each
    c = AlphaController(state="CLAMP_ACTIVE", alpha=1.0)
    _, w1 = c.step(R(q=15.0, n=1), now=0)
    _, w4 = c.step(R(q=15.0, n=4), now=0.1)
    assert w1 == 100_000 and w4 == 25_000, (w1, w4)

def test_fallbacks():
    # blind spot deep (rctrl<0.15): fast lane 1.0s hold, end-to-end <=5s gate
    c = AlphaController(state="CLAMP_ACTIVE", alpha=1.0)
    st = None
    for i in range(15):
        st, w = c.step(R(q=60.0, rctrl=0.1), now=i * 0.1)
    assert st == "BYPASS_FALLBACK" and c.reason == "quic-blind-spot" and w is None
    # blind spot regular (0.15<=rctrl<0.30): 2.5s hold, no early trigger
    c = AlphaController(state="CLAMP_ACTIVE", alpha=1.0)
    for i in range(20):
        st, w = c.step(R(q=60.0, rctrl=0.2), now=i * 0.1)
    assert st == "CLAMP_ACTIVE"
    for i in range(20, 30):
        st, w = c.step(R(q=60.0, rctrl=0.2), now=i * 0.1)
    assert st == "BYPASS_FALLBACK" and c.reason == "quic-blind-spot"
    # cooldown holds, then back to observe
    st, _ = c.step(R(q=0.0), now=10.0)
    assert st == "BYPASS_FALLBACK"
    st, _ = c.step(R(q=0.0), now=100.0)
    assert st == "OBSERVE"
    # transient 1.2s blind blip must not false-trigger
    c = AlphaController(state="CLAMP_ACTIVE", alpha=1.0)
    for i in range(12):
        st, w = c.step(R(q=60.0, rctrl=0.2), now=i * 0.1)
    for i in range(12, 30):
        st, w = c.step(R(q=5.0, rctrl=0.9), now=i * 0.1)
    assert st != "BYPASS_FALLBACK"
    # zero window immediate fallback
    c = AlphaController(state="CLAMP_ACTIVE", alpha=1.1)
    st, w = c.step(R(zw=300.0), now=0)
    assert st == "BYPASS_FALLBACK" and c.reason == "zero-window" and w is None
    # throughput collapse at low queue
    c = AlphaController(state="CLAMP_ACTIVE", alpha=1.1)
    for i in range(25):
        st, _ = c.step(R(q=5.0, total=1_000_000.0), now=i * 0.1)
    assert st == "BYPASS_FALLBACK" and c.reason == "throughput-collapse"

if __name__ == "__main__":
    for name, fn in sorted({k: v for k, v in globals().items()
                            if k.startswith("test_")}.items()):
        fn(); print(f"PASS {name}")
    print("all shadow tests passed")
