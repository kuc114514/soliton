"""Event-A3 carrier comparator with hysteresis and symmetric-congestion backoff.

Implements the policy layer from docs/INNOVATION.md:
- Hysteresis: switch only when scout beats active by at least max(25ms, 18% of active RTT).
- Symmetric congestion protection: if scout is NOT significantly better than active,
  do NOT switch; enter exponential backoff (default 15s -> 300s) to prevent futile
  probing/thrashing.
- Hard gray-failure override: if active carrier is stalled (no ACK progress beyond
  stall threshold) while scout is alive/responsive, switch immediately regardless of
  symmetric-congestion backoff.
- Anti-ping-pong circuit breaker: if too many switches/failures happen in a rolling
  window, lock single-carrier mode for a cooldown period.
"""

from __future__ import annotations

import time
from collections import deque
from dataclasses import dataclass
from typing import Callable


@dataclass(frozen=True, slots=True)
class CarrierMetrics:
    rtt_ms: float
    alive: bool = True
    stalled: bool = False


@dataclass(frozen=True, slots=True)
class A3Decision:
    should_switch: bool
    reason: str
    improvement_ms: float
    required_margin_ms: float
    backoff_until: float = 0.0


class A3Comparator:
    """Event-A3 comparator deciding whether to handover from active to scout."""

    def __init__(
        self,
        min_margin_ms: float = 25.0,
        min_margin_ratio: float = 0.18,
        initial_backoff_s: float = 15.0,
        max_backoff_s: float = 300.0,
        breaker_max_events: int = 4,
        breaker_window_s: float = 300.0,
        breaker_lock_s: float = 600.0,
        now_fn: Callable[[], float] = time.monotonic,
    ) -> None:
        self.min_margin_ms = min_margin_ms
        self.min_margin_ratio = min_margin_ratio
        self.initial_backoff_s = initial_backoff_s
        self.max_backoff_s = max_backoff_s
        self.breaker_max_events = breaker_max_events
        self.breaker_window_s = breaker_window_s
        self.breaker_lock_s = breaker_lock_s
        self._now = now_fn

        self._backoff_until: float = 0.0
        self._current_backoff_s: float = 0.0
        self._consecutive_rejects: int = 0
        self._switch_events: deque[float] = deque()
        self._breaker_locked_until: float = 0.0

    @property
    def backoff_until(self) -> float:
        return self._backoff_until

    @property
    def current_backoff_s(self) -> float:
        return self._current_backoff_s

    @property
    def consecutive_rejects(self) -> int:
        return self._consecutive_rejects

    @property
    def breaker_locked_until(self) -> float:
        return self._breaker_locked_until

    def required_margin_ms(self, active_rtt_ms: float) -> float:
        return max(self.min_margin_ms, active_rtt_ms * self.min_margin_ratio)

    def _prune_events(self, now: float) -> None:
        cutoff = now - self.breaker_window_s
        while self._switch_events and self._switch_events[0] < cutoff:
            self._switch_events.popleft()

    def record_switch_event(self) -> None:
        """Record a switch or handover failure for anti-ping-pong circuit breaking."""
        now = self._now()
        self._prune_events(now)
        self._switch_events.append(now)
        if len(self._switch_events) > self.breaker_max_events:
            self._breaker_locked_until = now + self.breaker_lock_s

    def reset_backoff(self) -> None:
        self._backoff_until = 0.0
        self._current_backoff_s = 0.0
        self._consecutive_rejects = 0

    def evaluate(self, active: CarrierMetrics, scout: CarrierMetrics) -> A3Decision:
        """Decide whether to migrate from active to scout."""
        now = self._now()
        margin = self.required_margin_ms(active.rtt_ms)
        improvement = active.rtt_ms - scout.rtt_ms

        if not scout.alive or scout.stalled:
            return A3Decision(
                should_switch=False,
                reason="scout_unhealthy",
                improvement_ms=improvement,
                required_margin_ms=margin,
                backoff_until=self._backoff_until,
            )

        # Hard gray-failure / dead active carrier overrides symmetric backoff.
        if not active.alive or active.stalled:
            self.reset_backoff()
            return A3Decision(
                should_switch=True,
                reason="active_stalled_or_dead",
                improvement_ms=improvement,
                required_margin_ms=margin,
            )

        # Anti-ping-pong circuit breaker check (for soft latency switches).
        if now < self._breaker_locked_until:
            return A3Decision(
                should_switch=False,
                reason="circuit_breaker_locked",
                improvement_ms=improvement,
                required_margin_ms=margin,
                backoff_until=self._breaker_locked_until,
            )

        # Symmetric-congestion backoff check.
        if now < self._backoff_until:
            return A3Decision(
                should_switch=False,
                reason="symmetric_congestion_backoff",
                improvement_ms=improvement,
                required_margin_ms=margin,
                backoff_until=self._backoff_until,
            )

        # Event-A3 hysteresis test: scout must beat active by >= max(25ms, 18%).
        if improvement >= margin:
            self.reset_backoff()
            return A3Decision(
                should_switch=True,
                reason="scout_significantly_better",
                improvement_ms=improvement,
                required_margin_ms=margin,
            )

        # Not significantly better -> symmetric congestion or noise -> backoff.
        self._consecutive_rejects += 1
        if self._current_backoff_s == 0.0:
            self._current_backoff_s = self.initial_backoff_s
        else:
            self._current_backoff_s = min(
                self._current_backoff_s * 2.0, self.max_backoff_s
            )
        self._backoff_until = now + self._current_backoff_s
        return A3Decision(
            should_switch=False,
            reason="symmetric_congestion_no_switch",
            improvement_ms=improvement,
            required_margin_ms=margin,
            backoff_until=self._backoff_until,
        )
