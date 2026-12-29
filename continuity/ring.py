"""Bounded sender replay ring and O(1) receiver deduplicator.

Core invariant (from docs/INNOVATION.md):
    send_next <= acked_offset + min(peer_window, max_bytes)
Therefore 100% of unacknowledged bytes [acked_offset, next_offset) are always
available in the sender's ReplayRing for lossless replay on carrier handover.
"""

from __future__ import annotations

from collections import deque
from dataclasses import dataclass


class ReplayBufferFull(Exception):
    """Raised when pushing would exceed the ReplayRing's bounded capacity."""


class ReplayRing:
    """Bounded in-memory replay buffer indexed by logical byte offset."""

    def __init__(self, max_bytes: int = 2 * 1024 * 1024, initial_offset: int = 0) -> None:
        if max_bytes <= 0:
            raise ValueError("max_bytes must be positive")
        self.max_bytes = max_bytes
        self._acked_offset = initial_offset
        self._next_offset = initial_offset
        self._buffered_bytes = 0
        # Each entry is (start_offset, data_bytes), strictly contiguous and ordered.
        self._chunks: deque[tuple[int, bytes]] = deque()

    @property
    def acked_offset(self) -> int:
        return self._acked_offset

    @property
    def next_offset(self) -> int:
        return self._next_offset

    @property
    def unacked_bytes(self) -> int:
        return self._buffered_bytes

    def available_space(self) -> int:
        return self.max_bytes - self._buffered_bytes

    def can_accept(self, n: int) -> bool:
        return n <= self.available_space()

    def push(self, data: bytes) -> int:
        """Append bytes to the replay ring and return their starting offset."""
        if not data:
            return self._next_offset
        if len(data) > self.available_space():
            raise ReplayBufferFull(
                f"cannot push {len(data)}B: only {self.available_space()}B free "
                f"(cap={self.max_bytes}B)"
            )
        start = self._next_offset
        self._chunks.append((start, data))
        self._next_offset += len(data)
        self._buffered_bytes += len(data)
        return start

    def ack(self, cum_offset: int) -> int:
        """Advance cumulative ACK offset and evict acknowledged bytes.

        Returns the number of newly acknowledged bytes. Stale ACKs
        (cum_offset <= acked_offset) are ignored.
        """
        if cum_offset <= self._acked_offset:
            return 0
        # Clamp to next_offset to guard against nonsensical future ACKs.
        target = min(cum_offset, self._next_offset)
        newly_acked = target - self._acked_offset
        self._acked_offset = target

        while self._chunks:
            chunk_start, chunk_data = self._chunks[0]
            chunk_end = chunk_start + len(chunk_data)
            if chunk_end <= target:
                self._chunks.popleft()
                self._buffered_bytes -= len(chunk_data)
            elif chunk_start < target:
                trim = target - chunk_start
                self._chunks[0] = (target, chunk_data[trim:])
                self._buffered_bytes -= trim
                break
            else:
                break

        assert self._buffered_bytes == self._next_offset - self._acked_offset
        return newly_acked

    def unacked_slices(self, from_offset: int | None = None) -> list[tuple[int, bytes]]:
        """Return ordered (offset, data) slices for all unacked bytes >= from_offset."""
        start_from = (
            self._acked_offset
            if from_offset is None
            else max(self._acked_offset, from_offset)
        )
        result: list[tuple[int, bytes]] = []
        for chunk_start, chunk_data in self._chunks:
            chunk_end = chunk_start + len(chunk_data)
            if chunk_end <= start_from:
                continue
            if chunk_start < start_from:
                trim = start_from - chunk_start
                result.append((start_from, chunk_data[trim:]))
            else:
                result.append((chunk_start, chunk_data))
        return result


@dataclass(slots=True)
class DedupeResult:
    accepted: bytes
    duplicate_bytes: int
    gap_rejected: bool


class StreamReassembler:
    """O(1) prefix-truncation deduplicator for in-order carriers with replay overlap.

    Because each carrier is TCP (strictly in-order) and handover replays from
    the receiver's cumulative ACK offset, overlapping frames only ever overlap
    at the prefix (< next_expected_offset). Any frame starting beyond
    next_expected_offset is a gap and is rejected so the sender replays from
    next_expected_offset cleanly without reordering or holes.
    """

    def __init__(self, initial_offset: int = 0) -> None:
        self._next_expected = initial_offset
        self.total_duplicate_bytes = 0
        self.total_gap_rejects = 0

    @property
    def next_expected_offset(self) -> int:
        return self._next_expected

    def ingest(self, offset: int, data: bytes) -> DedupeResult:
        if not data:
            return DedupeResult(accepted=b"", duplicate_bytes=0, gap_rejected=False)

        end = offset + len(data)
        if offset > self._next_expected:
            self.total_gap_rejects += 1
            return DedupeResult(accepted=b"", duplicate_bytes=0, gap_rejected=True)

        if end <= self._next_expected:
            self.total_duplicate_bytes += len(data)
            return DedupeResult(
                accepted=b"", duplicate_bytes=len(data), gap_rejected=False
            )

        if offset < self._next_expected:
            dup = self._next_expected - offset
            fresh = data[dup:]
            self.total_duplicate_bytes += dup
            self._next_expected += len(fresh)
            return DedupeResult(
                accepted=fresh, duplicate_bytes=dup, gap_rejected=False
            )

        # Exact match: offset == self._next_expected
        self._next_expected += len(data)
        return DedupeResult(accepted=data, duplicate_bytes=0, gap_rejected=False)
