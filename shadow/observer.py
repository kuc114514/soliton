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

@dataclass(slots=True)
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

    _generation: object = field(default=None, init=False, repr=False, compare=False)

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

# Literal prefixes let the regex engine skip unrelated TCP_INFO fields.
# Validate the old word boundary separately, including non-ASCII input.
_RX = re.compile(r"bytes_received:(\d+)")
_TX = re.compile(r"bytes_sent:(\d+)")
_RTT = re.compile(r"rtt:([\d.]+)/")
_MIN_RTT = re.compile(r"minrtt:([\d.]+)")


def _match(pattern, line):
    m = pattern.search(line)
    while m and m.start():
        c = line[m.start()-1]
        if not (c == '_' or c.isalnum()):
            break
        m = pattern.search(line, m.end())
    return m


def parse_ss(text, now=None):
    """List API retained for callers; sampling consumes one flow at a time."""
    return list(iter_ss(text, time.time() if now is None else now))


def _lines(text):
    # Bounded batches retain the C splitlines fast path without a second
    # full-size list of strings on large hosts. ss uses newline separators.
    start = 0
    while start < len(text):
        end = text.find('\n', start + 32768)
        if end < 0:
            yield from text[start:].splitlines()
            return
        yield from text[start:end+1].splitlines()
        start = end + 1


def _records(text):
    fid = None
    for line in _lines(text):
        if not line.startswith((' ', '\t')):
            if fid is not None:
                yield fid, remote, rx, tx, rtt, minimum
            fid = None
            parts = line.split(None, 5)
            if len(parts) < 5 or parts[0] != 'ESTAB':
                continue
            remote = parts[4]
            fid = flow_id(parts[3], remote)
            rx = tx = 0
            rtt = minimum = None
        elif fid is not None:
            if m := _match(_RX, line):
                rx = int(m[1])
            if m := _match(_TX, line):
                tx = int(m[1])
            if m := _match(_RTT, line):
                rtt = float(m[1])
            if m := _match(_MIN_RTT, line):
                minimum = float(m[1])
    if fid is not None:
        yield fid, remote, rx, tx, rtt, minimum


def _new_flow(fid, remote, rx, tx, rtt, minimum, now):
    f = Flow(fid)
    f.remote_prefix = truncate_addr(remote)
    f.port_class = port_class(remote, 'tcp')
    f.first_seen = f.last_seen = f.prev_t = now
    f.rx_bytes, f.tx_bytes = rx, tx
    f.rtt_ms, f.min_rtt_ms = rtt, minimum
    return f


def iter_ss(text, now):
    for record in _records(text):
        yield _new_flow(*record, now)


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
                                     text=True, timeout=5, check=True).stdout
        if nic_rx is None:
            nic_rx = read_nic_rx()
        nic_rate = 0.0
        if self.nic_prev is not None and now > self.nic_prev_t:
            nic_rate = max(0, nic_rx - self.nic_prev) / (now - self.nic_prev_t)
        # Keep new IDs separate until the exact number of survivors is known.
        current = self.flows
        generation = object()
        fresh = {}
        kept = 0
        for fid, remote, rx, tx, rtt, minimum in _records(ss_text):
            old = current.get(fid)
            if old is not None:
                if old._generation is not generation:
                    kept += 1
                    old._generation = generation
            else:
                old = fresh.get(fid)
                if old is None:
                    old = _new_flow(fid, remote, rx, tx, rtt, minimum, now)
                    old.prev_rx, old.prev_tx = rx, tx
                    fresh[fid] = old
                    continue
            dt = max(1e-9, now - old.prev_t)
            old.rx_rate = max(0, rx - old.prev_rx) / dt
            old.tx_rate = max(0, tx - old.prev_tx) / dt
            old.rx_bytes, old.tx_bytes = rx, tx
            old.rtt_ms, old.min_rtt_ms, old.last_seen = rtt, minimum, now
            old.prev_rx, old.prev_tx, old.prev_t = rx, tx, now

        if not kept:
            current.clear()  # Empty snapshot or total churn: no per-key scan.
        elif kept * 2 < len(current):
            survivors = {k:f for k,f in current.items() if f._generation is generation}
            current.clear()
            current.update(survivors)
        elif kept < len(current):
            for k in [k for k,f in current.items() if f._generation is not generation]:
                del current[k]
        current.update(fresh)
        self.nic_prev, self.nic_prev_t = nic_rx, now
        return self.summarize(nic_rate, now)

    def summarize(self, nic_rx_rate, now):
        by_class = {}
        peak, bulk_rx, owned_bulk_rx = None, 0.0, 0.0
        for f in self.flows.values():
            cls = f.classify(nic_rx_rate, now)
            by_class[cls] = by_class.get(cls, 0.0) + f.rx_rate
            if cls == "bulk":
                bulk_rx += f.rx_rate
                if f.owned:
                    owned_bulk_rx += f.rx_rate
            q = f.q_delay_ms
            if q is not None and (peak is None or q > peak):
                peak = q
        denom = nic_rx_rate if nic_rx_rate > 0 else 0.0
        r_ctrl_tcp = bulk_rx / denom if denom else None
        r_ctrl_owned = owned_bulk_rx / denom if denom else None
        return {
            "ts": now, "mode": "shadow-observe-only",
            "flows": len(self.flows), "nic_rx_Bps": round(nic_rx_rate),
            "by_class_Bps": {k: round(v) for k, v in sorted(by_class.items())},
            "q_delay_ms_max": round(peak, 1) if peak is not None else None,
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
