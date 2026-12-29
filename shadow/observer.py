#!/usr/bin/env python3
"""Soliton v3.6.2-exp shadow observer: observe only, never control.

Read-only sources (no root): /proc/net/dev NIC counters + `ss -tinH`
TCP_INFO lines. No payload, no SNI/domain, remote addr truncated to
/24 (v4) or /48 (v6), flow id = salted hash (salt dies with process).
Design: docs/agy-shadow-controller.txt (agy gemini-4-neon).
"""
import hashlib, json, re, secrets, subprocess, time
from dataclasses import dataclass, field

SALT = secrets.token_bytes(16)

def flow_id(local, remote):
    return hashlib.sha256(SALT + f"{local}>{remote}".encode()).hexdigest()[:12]

def truncate_addr(addr):
    host = addr.rsplit(":", 1)[0].strip("[]")
    if "." in host:
        p = host.split(".")
        return ".".join(p[:3]) + ".0/24" if len(p) == 4 else host
    p = host.split(":")
    return ":".join(p[:3]) + "::/48"

def port_class(addr, proto):
    try:
        port = int(addr.rsplit(":", 1)[1])
    except (ValueError, IndexError):
        return "other"
    return f"443/{proto}" if port == 443 else "other"

@dataclass
class Flow:
    fid: str
    proto: str = "tcp"
    remote_prefix: str = ""
    port_class: str = "other"
    owned: bool = False          # self-managed socket (controllable)
    rx_bytes: int = 0
    tx_bytes: int = 0
    rtt_ms: float | None = None
    min_rtt_ms: float | None = None
    first_seen: float = 0.0
    last_seen: float = 0.0
    prev_rx: int = 0
    prev_tx: int = 0
    prev_t: float = 0.0
    rx_rate: float = 0.0         # bytes/s, last interval
    tx_rate: float = 0.0

    @property
    def q_delay_ms(self):
        if self.rtt_ms is None or self.min_rtt_ms is None:
            return None
        return max(0.0, self.rtt_ms - self.min_rtt_ms)

    def classify(self, nic_rx_rate=0.0, now=None):
        """bulk / interactive / streaming / blind-quic heuristic, no DPI."""
        age = (now or self.last_seen) - self.first_seen
        total = self.rx_rate + self.tx_rate
        asym = self.rx_rate / total if total else 0.0
        if self.proto == "udp" and self.port_class == "443/udp":
            return "blind-quic"
        if age >= 3 and self.rx_rate >= 200_000 and asym >= 0.85:
            return "bulk"
        if nic_rx_rate and age >= 3 and self.rx_rate >= 0.15 * nic_rx_rate and asym >= 0.85:
            return "bulk"
        if total < 50_000:
            return "interactive"
        return "streaming"

def parse_ss(text, now=None):
    """Parse `ss -tinH` output into Flows. Pure function, unit-tested."""
    now = time.time() if now is None else now
    flows, cur = [], None
    for line in text.splitlines():
        if not line.startswith((" ", "\t")):
            parts = line.split()
            if len(parts) < 5 or parts[0] != "ESTAB":
                cur = None
                continue
            local, remote = parts[3], parts[4]
            cur = Flow(fid=flow_id(local, remote), remote_prefix=truncate_addr(remote),
                       port_class=port_class(remote, "tcp"),
                       first_seen=now, last_seen=now, prev_t=now)
            flows.append(cur)
        elif cur is not None:
            for key, attr, cast in (("bytes_received:", "rx_bytes", int),
                                    ("bytes_sent:", "tx_bytes", int)):
                m = re.search(re.escape(key) + r"(\d+)", line)
                if m:
                    setattr(cur, attr, cast(m.group(1)))
            m = re.search(r"\brtt:([\d.]+)/", line)
            if m:
                cur.rtt_ms = float(m.group(1))
            m = re.search(r"\bminrtt:([\d.]+)", line)
            if m:
                cur.min_rtt_ms = float(m.group(1))
    return flows

def read_nic_rx(path="/proc/net/dev", skip=("lo",)):
    total = 0
    with open(path) as f:
        for line in f.readlines()[2:]:
            name, _, rest = line.partition(":")
            if name.strip() in skip:
                continue
            total += int(rest.split()[0])
    return total

@dataclass
class ShadowObserver:
    """Tracks flows across samples; emits window summaries. Never writes
    any socket/route/qdisc state -- shadow mode by construction."""
    flows: dict = field(default_factory=dict)
    nic_prev: int | None = None
    nic_prev_t: float | None = None

    def sample(self, ss_text=None, nic_rx=None, now=None):
        now = time.time() if now is None else now
        if ss_text is None:
            ss_text = subprocess.run(["ss", "-tinH"], capture_output=True,
                                     text=True, timeout=5).stdout
        if nic_rx is None:
            nic_rx = read_nic_rx()
        nic_rate = 0.0
        if self.nic_prev is not None and now > self.nic_prev_t:
            nic_rate = max(0, nic_rx - self.nic_prev) / (now - self.nic_prev_t)
        seen = set()
        for f in parse_ss(ss_text, now):
            seen.add(f.fid)
            old = self.flows.get(f.fid)
            if old is None:
                f.prev_rx, f.prev_tx, f.prev_t = f.rx_bytes, f.tx_bytes, now
                self.flows[f.fid] = f
            else:
                dt = max(1e-9, now - old.prev_t)
                old.rx_rate = max(0, f.rx_bytes - old.prev_rx) / dt
                old.tx_rate = max(0, f.tx_bytes - old.prev_tx) / dt
                old.prev_rx, old.prev_tx, old.prev_t = f.rx_bytes, f.tx_bytes, now
                old.rx_bytes, old.tx_bytes = f.rx_bytes, f.tx_bytes
                old.rtt_ms, old.min_rtt_ms, old.last_seen = f.rtt_ms, f.min_rtt_ms, now
        for fid in [k for k in self.flows if k not in seen]:
            del self.flows[fid]
        self.nic_prev, self.nic_prev_t = nic_rx, now
        return self.summarize(nic_rate, now)

    def summarize(self, nic_rx_rate, now):
        by_class = {}
        qdelays, bulk_rx, owned_bulk_rx = [], 0.0, 0.0
        for f in self.flows.values():
            cls = f.classify(nic_rx_rate, now)
            by_class[cls] = by_class.get(cls, 0.0) + f.rx_rate
            if cls == "bulk":
                bulk_rx += f.rx_rate
                if f.owned:
                    owned_bulk_rx += f.rx_rate
            if f.q_delay_ms is not None:
                qdelays.append(f.q_delay_ms)
        denom = nic_rx_rate if nic_rx_rate > 0 else 0.0
        r_ctrl_tcp = bulk_rx / denom if denom else None
        r_ctrl_owned = owned_bulk_rx / denom if denom else None
        return {
            "ts": now, "mode": "shadow-observe-only",
            "flows": len(self.flows), "nic_rx_Bps": round(nic_rx_rate),
            "by_class_Bps": {k: round(v) for k, v in sorted(by_class.items())},
            "q_delay_ms_max": round(max(qdelays), 1) if qdelays else None,
            # R_ctrl only meaningful in queueing windows; caller gates q>15ms
            "R_ctrl_tcp": round(r_ctrl_tcp, 3) if r_ctrl_tcp is not None else None,
            "R_ctrl_owned": round(r_ctrl_owned, 3) if r_ctrl_owned is not None else None,
            "R_blind": round(1 - r_ctrl_tcp, 3) if r_ctrl_tcp is not None else None,
        }

# Soliton Laminar（孤波层流）实验层命名别名，保留原名兼容
LaminarObserver = ShadowObserver


if __name__ == "__main__":
    import sys
    seconds = float(sys.argv[1]) if len(sys.argv) > 1 else 5
    obs, t0 = ShadowObserver(), time.time()
    obs.sample()
    while time.time() - t0 < seconds:
        time.sleep(1)
        print(json.dumps(obs.sample(), ensure_ascii=False))
