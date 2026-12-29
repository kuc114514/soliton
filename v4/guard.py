#!/usr/bin/env python3
"""WindRush v4 anti-degradation guard (observe-first prototype).

Core killer + full-coverage base: this module only scores tunnel health and
decides interventions. It does not touch v3.x scripts or client behaviour.
Signals: RTT / jitter / loss / fresh-stream TTFB, relative to line baseline.
"""
from dataclasses import dataclass, field
import statistics, time

def clamp01(x): return max(0.0, min(1.0, x))

@dataclass
class Sample:
    rtt_ms: float | None      # None = probe timeout
    ttfb_ms: float | None = None

@dataclass
class Guard:
    baseline_rtt: float = 180.0
    window: list = field(default_factory=list)
    state: str = "HEALTHY"
    slot: str = "tunnel-a"  # same VPS, fresh connection pool
    last_switch: float = -1e9
    switches: list = field(default_factory=list)
    cooldown: float = 30.0

    def degradation_index(self):
        w = self.window[-12:]
        if not w: return 0.0
        if len(w) >= 3 and all(s.rtt_ms is None for s in w[-3:]):
            return 100.0  # blackhole hard override
        ok = [s.rtt_ms for s in w if s.rtt_ms is not None]
        loss = 1 - len(ok) / len(w)
        rtt_med = statistics.median(ok) if ok else self.baseline_rtt * 4
        jitter = statistics.mean(abs(b-a) for a, b in zip(ok, ok[1:])) if len(ok) > 1 else 0.0
        ttfbs = [s.ttfb_ms for s in w if s.ttfb_ms is not None]
        ttfb = statistics.median(ttfbs) if ttfbs else rtt_med
        s_loss = clamp01(loss / 0.15)
        s_ttfb = clamp01(max(0.0, ttfb - 1.5 * self.baseline_rtt) / 1500.0)
        s_jitter = clamp01(jitter / 150.0)
        s_rtt = clamp01(max(0.0, rtt_med - self.baseline_rtt) / max(200.0, 1.5 * self.baseline_rtt))
        return round(100 * (0.35*s_loss + 0.30*s_ttfb + 0.20*s_jitter + 0.15*s_rtt), 1)

    def step(self, sample: Sample, now: float | None = None):
        now = time.time() if now is None else now
        self.window.append(sample)
        di = self.degradation_index()
        action = "none"
        # circuit breaker: >6 switches / 10min -> lock nomux
        self.switches = [t for t in self.switches if now - t < 600]
        if len(self.switches) > 6:
            self.state, self.slot = "CONGESTED", "slot-nomux"
            return di, self.state, "circuit-breaker-lock-nomux"
        if di >= 90:
            new_state, action = "DEAD", "kill-connections+switch-slot"
        elif di >= 60:
            new_state, action = "CONGESTED", "fallback-nomux"
        elif di >= 30:
            new_state, action = "DEGRADING", "rotate-slot"
        else:
            new_state = "HEALTHY"
        if new_state == self.state:
            action = "none"
        elif action != "none":
            if new_state == "DEAD" or now - self.last_switch >= self.cooldown:
                self.slot = {"DEGRADING": "tunnel-b" if self.slot == "tunnel-a" else "tunnel-a",
                             "CONGESTED": "tunnel-nomux", "DEAD": "tunnel-b"}[new_state]
                self.last_switch = now
                self.switches.append(now)
            else:
                action = "cooldown-hold"
        self.state = new_state
        return di, self.state, action

if __name__ == "__main__":
    g = Guard()
    for s in [Sample(185, 210)]*5 + [Sample(420, 1800)]*5 + [Sample(None)]*3:
        print(g.step(s))
