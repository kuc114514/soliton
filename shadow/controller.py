#!/usr/bin/env python3
"""Soliton alpha controller prototype: W = alpha * C * RTTmin / N.

Pure state machine (no socket writes here): caller applies W to owned
TCP sockets only. alpha locked to Phase-0 optimal band [1.0, 1.15];
never below 1.0 to fight QUIC blind spot (starves TCP, saves nothing).
States: OBSERVE -> CLAMP_ACTIVE -> PROBE_CAP / BYPASS_FALLBACK.
Design: docs/agy-shadow-controller.txt (agy gemini-4-neon).
"""
from dataclasses import dataclass, field

ALPHA_MIN, ALPHA_MAX = 1.0, 1.15
W_MIN = 16 * 1024

@dataclass
class Reading:
    q_delay_ms: float
    rtt_min_ms: float
    capacity_Bps: float          # bottleneck estimate C
    n_bulk: int                  # active controllable bulk flows
    r_ctrl_owned: float          # 0..1
    total_Bps: float = 0.0
    zero_window_ms: float = 0.0

@dataclass
class AlphaController:
    state: str = "OBSERVE"
    alpha: float = 1.10
    _hot: int = 0                # consecutive queueing cycles
    _cool: int = 0
    _idle_s: float = 0.0
    _blind_s: float = 0.0
    _collapse_s: float = 0.0
    _probe_s: float = 0.0
    _cooldown_until: float = 0.0
    _fallback_streak: int = 0
    reason: str = ""

    def window_bytes(self, r: Reading):
        n = max(1, r.n_bulk)
        w = self.alpha * r.capacity_Bps * (r.rtt_min_ms / 1000.0) / n
        return max(W_MIN, int(w))

    def _fallback(self, now, reason):
        self.state, self.reason = "BYPASS_FALLBACK", reason
        self._fallback_streak += 1
        cool = min(120.0, 30.0 * (2 ** (self._fallback_streak - 1)))
        self._cooldown_until = now + cool
        self._hot = self._cool = 0
        self._blind_s = self._collapse_s = 0.0
        return self.state, None  # None window = restore kernel autotuning

    def step(self, r: Reading, now: float, dt: float = 0.1):
        """Advance one cycle. Returns (state, window_bytes|None)."""
        if self.state == "BYPASS_FALLBACK":
            if now >= self._cooldown_until:
                self.state, self.reason = "OBSERVE", ""
            else:
                return self.state, None

        # forced fallback: zero-disconnect priority, any state
        if r.zero_window_ms > 200:
            return self._fallback(now, "zero-window")
        if r.q_delay_ms < 10 and r.capacity_Bps > 0 and \
                0 < r.total_Bps < 0.8 * r.capacity_Bps and self.state != "OBSERVE":
            self._collapse_s += dt
            if self._collapse_s >= 2.0:
                return self._fallback(now, "throughput-collapse")
        else:
            self._collapse_s = 0.0
        # blind spot dominates: queue persists at alpha floor, we own little.
        # Dual debounce (agy review 2026-12-29): end-to-end gate is <=5s,
        # signal+alpha-decay already eats ~1.7s, so internal hold must be
        # 2.5s regular / 1.0s deep-blind fast lane, not 5s (measured 6.72s).
        if self.state == "CLAMP_ACTIVE" and self.alpha <= ALPHA_MIN + 1e-9 \
                and r.q_delay_ms > 40 and r.r_ctrl_owned < 0.30:
            self._blind_s += dt
            hold = 1.0 if r.r_ctrl_owned < 0.15 else 2.5
            if self._blind_s >= hold:
                return self._fallback(now, "quic-blind-spot")
        else:
            self._blind_s = 0.0

        if self.state == "OBSERVE":
            threshold = max(15.0, 0.3 * r.rtt_min_ms)
            if r.q_delay_ms > threshold and r.n_bulk >= 1 and r.r_ctrl_owned >= 0.35:
                self._hot += 1
                if self._hot >= 3:
                    self.state, self.alpha, self._hot = "CLAMP_ACTIVE", 1.10, 0
                    self._fallback_streak = 0
            else:
                self._hot = 0
            return self.state, self.window_bytes(r) if self.state != "OBSERVE" else None

        if self.state == "PROBE_CAP":
            self._probe_s += dt
            if self._probe_s >= 0.5 or r.q_delay_ms > 15:
                self.state, self.alpha, self._probe_s = "CLAMP_ACTIVE", 1.10, 0.0
            return self.state, self.window_bytes(r)

        # CLAMP_ACTIVE hysteresis, dead zone 8..25ms
        if r.n_bulk == 0:
            self._idle_s += dt
            if self._idle_s >= 5.0:
                self.state, self._idle_s = "OBSERVE", 0.0
                return self.state, None
        else:
            self._idle_s = 0.0
        if r.q_delay_ms > 25:
            self._hot += 1; self._cool = 0
            if self._hot >= 2:
                self.alpha = max(ALPHA_MIN, self.alpha - 0.05); self._hot = 0
        elif r.q_delay_ms < 8:
            self._cool += 1; self._hot = 0
            if self._cool >= 5:
                if self.alpha >= ALPHA_MAX - 1e-9 and r.q_delay_ms < 5:
                    self.state = "PROBE_CAP"  # refresh capacity estimate
                self.alpha = min(ALPHA_MAX, self.alpha + 0.025); self._cool = 0
        else:
            self._hot = self._cool = 0
        assert ALPHA_MIN - 1e-9 <= self.alpha <= ALPHA_MAX + 1e-9
        return self.state, self.window_bytes(r)


# Soliton Laminar（孤波层流）实验层命名别名，保留原名兼容
LaminarController = AlphaController
