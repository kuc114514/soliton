"""Unit and end-to-end tests for the Soliton Step 1 Hot-Swap Engine MVP.

Run with either:
    python3 -m unittest continuity/test_continuity.py -v
    python3 -m pytest continuity/test_continuity.py -v
"""

from __future__ import annotations

import hashlib
import os
import socket
import threading
import time
import unittest

from continuity.comparator import A3Comparator, CarrierMetrics
from continuity.engine import ContinuityReceiver, ContinuitySender
from continuity.protocol import Frame, FrameType, ProtocolError, write_frame
from continuity.ring import ReplayBufferFull, ReplayRing, StreamReassembler


class FakeClock:
    def __init__(self, start: float = 1000.0) -> None:
        self.t = start

    def __call__(self) -> float:
        return self.t

    def advance(self, seconds: float) -> None:
        self.t += seconds


class TestProtocol(unittest.TestCase):
    def test_frame_roundtrip_all_types(self) -> None:
        cases = [
            Frame(FrameType.DATA, stream_id=7, epoch=1, offset=4096, payload=b"hello world"),
            Frame(FrameType.ACK, stream_id=7, epoch=2, offset=4107),
            Frame(FrameType.HANDOVER, stream_id=7, epoch=3, offset=4107),
            Frame(FrameType.HANDOVER_ACK, stream_id=7, epoch=3, offset=4107),
            Frame(FrameType.FIN, stream_id=7, epoch=3, offset=8192),
        ]
        for frame in cases:
            raw = frame.encode()
            decoded = Frame.decode(raw)
            self.assertEqual(decoded, frame)

    def test_protocol_errors(self) -> None:
        with self.assertRaises(ProtocolError):
            Frame.decode(b"short")
        bad_ver = Frame(FrameType.DATA, 1, 1, 0, b"abc", version=99).encode()
        with self.assertRaises(ProtocolError):
            Frame.decode(bad_ver)
        good = Frame(FrameType.DATA, 1, 1, 0, b"abcdef").encode()
        with self.assertRaises(ProtocolError):
            Frame.decode(good[:-2])


class TestReplayRingAndReassembler(unittest.TestCase):
    def test_ring_bounded_eviction_and_partial_ack(self) -> None:
        ring = ReplayRing(max_bytes=16)
        self.assertEqual(ring.push(b"01234567"), 0)
        self.assertEqual(ring.push(b"89abcdef"), 8)
        self.assertEqual(ring.unacked_bytes, 16)
        self.assertEqual(ring.available_space(), 0)

        with self.assertRaises(ReplayBufferFull):
            ring.push(b"x")

        # Partial ACK in the middle of the first chunk.
        self.assertEqual(ring.ack(5), 5)
        self.assertEqual(ring.acked_offset, 5)
        self.assertEqual(ring.unacked_bytes, 11)
        self.assertEqual(ring.unacked_slices(), [(5, b"567"), (8, b"89abcdef")])

        # Stale ACK is ignored.
        self.assertEqual(ring.ack(3), 0)
        self.assertEqual(ring.acked_offset, 5)

        # Slice starting later than acked_offset.
        self.assertEqual(ring.unacked_slices(from_offset=10), [(10, b"abcdef")])

        # Full ACK frees all space.
        self.assertEqual(ring.ack(16), 11)
        self.assertEqual(ring.unacked_bytes, 0)
        self.assertEqual(ring.available_space(), 16)

    def test_reassembler_prefix_truncation_and_gap_rejection(self) -> None:
        r = StreamReassembler()
        res1 = r.ingest(0, b"hello ")
        self.assertEqual(res1.accepted, b"hello ")
        self.assertEqual(res1.duplicate_bytes, 0)

        # Full duplicate
        res2 = r.ingest(0, b"hello ")
        self.assertEqual(res2.accepted, b"")
        self.assertEqual(res2.duplicate_bytes, 6)

        # Overlapping prefix (replayed bytes + fresh tail)
        res3 = r.ingest(3, b"lo world")
        self.assertEqual(res3.accepted, b"world")
        self.assertEqual(res3.duplicate_bytes, 3)
        self.assertEqual(r.next_expected_offset, 11)

        # Out-of-order gap rejected
        res4 = r.ingest(15, b"gap")
        self.assertTrue(res4.gap_rejected)
        self.assertEqual(res4.accepted, b"")
        self.assertEqual(r.next_expected_offset, 11)


class TestA3Comparator(unittest.TestCase):
    def test_hysteresis_min_25ms_and_18_percent(self) -> None:
        clock = FakeClock()
        comp = A3Comparator(now_fn=clock)

        # Active 80ms -> max(25ms, 14.4ms) = 25ms required.
        d1 = comp.evaluate(CarrierMetrics(80.0), CarrierMetrics(60.0))
        self.assertFalse(d1.should_switch)
        self.assertAlmostEqual(d1.required_margin_ms, 25.0)
        self.assertEqual(d1.reason, "symmetric_congestion_no_switch")

        # Advance past 15s backoff; scout=55ms (improvement=25ms >= 25ms) -> switch!
        clock.advance(16.0)
        d2 = comp.evaluate(CarrierMetrics(80.0), CarrierMetrics(55.0))
        self.assertTrue(d2.should_switch)
        self.assertEqual(d2.reason, "scout_significantly_better")

        # Active 200ms -> max(25ms, 36ms) = 36ms required.
        d3 = comp.evaluate(CarrierMetrics(200.0), CarrierMetrics(170.0))
        self.assertFalse(d3.should_switch)
        self.assertAlmostEqual(d3.required_margin_ms, 36.0)

        clock.advance(16.0)
        d4 = comp.evaluate(CarrierMetrics(200.0), CarrierMetrics(160.0))
        self.assertTrue(d4.should_switch)

    def test_symmetric_congestion_exponential_backoff(self) -> None:
        clock = FakeClock()
        comp = A3Comparator(initial_backoff_s=15.0, max_backoff_s=300.0, now_fn=clock)

        # Both carriers degraded symmetrically (250ms vs 240ms) -> no switch, 15s backoff.
        d1 = comp.evaluate(CarrierMetrics(250.0), CarrierMetrics(240.0))
        self.assertFalse(d1.should_switch)
        self.assertEqual(comp.current_backoff_s, 15.0)

        # During backoff window, even a better scout is suppressed (not stalled).
        clock.advance(5.0)
        d2 = comp.evaluate(CarrierMetrics(250.0), CarrierMetrics(100.0))
        self.assertFalse(d2.should_switch)
        self.assertEqual(d2.reason, "symmetric_congestion_backoff")

        # After backoff expires, another symmetric probe doubles backoff to 30s.
        clock.advance(11.0)
        d3 = comp.evaluate(CarrierMetrics(260.0), CarrierMetrics(250.0))
        self.assertFalse(d3.should_switch)
        self.assertEqual(comp.current_backoff_s, 30.0)

        # Hard gray-failure stall overrides symmetric backoff immediately.
        d4 = comp.evaluate(
            CarrierMetrics(260.0, alive=True, stalled=True),
            CarrierMetrics(120.0, alive=True, stalled=False),
        )
        self.assertTrue(d4.should_switch)
        self.assertEqual(d4.reason, "active_stalled_or_dead")


class TestContinuityEndToEnd(unittest.TestCase):
    def setUp(self) -> None:
        self.receiver = ContinuityReceiver(
            stream_id=42, carrier_names=("carrier-a", "carrier-b")
        )
        self.receiver.start()
        self.addr_a = self.receiver.carriers["carrier-a"].address
        self.addr_b = self.receiver.carriers["carrier-b"].address

    def tearDown(self) -> None:
        self.receiver.stop()

    def test_hard_kill_old_carrier_mid_transfer(self) -> None:
        """Kill active carrier TCP socket mid-transfer; verify lossless migration & SHA256."""
        payload = os.urandom(512 * 1024)
        expected_sha = hashlib.sha256(payload).hexdigest()

        sender = ContinuitySender(
            carriers=[self.addr_a, self.addr_b],
            stream_id=42,
            max_replay_bytes=128 * 1024,
            chunk_size=8 * 1024,
            stall_timeout_s=0.15,
            auto_recover=True,
        )
        try:
            sender.connect()
            err: list[Exception] = []

            def _stream() -> None:
                try:
                    # Send in small slices so the kill happens strictly mid-stream.
                    step = 32 * 1024
                    for i in range(0, len(payload), step):
                        sender.send(payload[i : i + step])
                        if i == 128 * 1024:
                            self.receiver.carriers["carrier-a"].fault.kill_active_connections()
                except Exception as exc:
                    err.append(exc)

            t = threading.Thread(target=_stream)
            t.start()
            t.join(timeout=10.0)
            self.assertFalse(err, f"sender error: {err}")
            self.assertTrue(sender.finish(timeout=10.0))
            self.assertTrue(self.receiver.wait_fin(timeout=10.0))

            received = self.receiver.received_bytes
            self.assertEqual(len(received), len(payload))
            self.assertEqual(hashlib.sha256(received).hexdigest(), expected_sha)
            self.assertGreaterEqual(len(sender.handovers), 1)
            self.assertTrue(sender.handovers[0].success)
            self.assertEqual(sender.active_addr, self.addr_b)
            self.assertLess(sender.handovers[0].freeze_ms, 150.0)
        finally:
            sender.close()

    def test_gray_failure_ack_stall_triggers_migration(self) -> None:
        """Gray failure: old carrier stays TCP-connected but stops sending ACKs."""
        payload = os.urandom(512 * 1024)
        expected_sha = hashlib.sha256(payload).hexdigest()

        sender = ContinuitySender(
            carriers=[self.addr_a, self.addr_b],
            stream_id=42,
            max_replay_bytes=128 * 1024,
            chunk_size=8 * 1024,
            stall_timeout_s=0.12,
            auto_recover=True,
        )
        try:
            sender.connect()
            # Send first 160 KiB cleanly, then induce gray failure (ACK stall, no FIN/RST).
            sender.send(payload[: 160 * 1024])
            self.receiver.carriers["carrier-a"].fault.stall_ack = True

            # Send remaining bytes; sender must detect stall and hot-swap to carrier-b.
            sender.send(payload[160 * 1024 :], timeout=10.0)
            self.assertTrue(sender.finish(timeout=10.0))
            self.assertTrue(self.receiver.wait_fin(timeout=10.0))

            received = self.receiver.received_bytes
            self.assertEqual(len(received), len(payload))
            self.assertEqual(hashlib.sha256(received).hexdigest(), expected_sha)
            self.assertGreaterEqual(len(sender.handovers), 1)
            self.assertTrue(sender.handovers[0].success)
            self.assertEqual(sender.handovers[0].reason, "gray_failure_stall")
            self.assertEqual(sender.active_addr, self.addr_b)
            self.assertLess(sender.handovers[0].freeze_ms, 150.0)
        finally:
            sender.close()

    def test_gray_failure_blackhole_replays_unacked_bytes(self) -> None:
        """Gray blackhole: old carrier silently drops frames (no ACK, no data delivered)."""
        payload = os.urandom(256 * 1024)
        expected_sha = hashlib.sha256(payload).hexdigest()

        sender = ContinuitySender(
            carriers=[self.addr_a, self.addr_b],
            stream_id=42,
            max_replay_bytes=128 * 1024,
            chunk_size=8 * 1024,
            stall_timeout_s=0.12,
            auto_recover=True,
        )
        try:
            sender.connect()
            sender.send(payload[: 64 * 1024])
            self.assertTrue(sender.wait_all_acked(timeout=5.0))

            # Enable full silent blackhole on carrier-a.
            self.receiver.carriers["carrier-a"].fault.drop_all = True
            sender.send(payload[64 * 1024 :], timeout=10.0)
            self.assertTrue(sender.finish(timeout=10.0))
            self.assertTrue(self.receiver.wait_fin(timeout=10.0))

            received = self.receiver.received_bytes
            self.assertEqual(len(received), len(payload))
            self.assertEqual(hashlib.sha256(received).hexdigest(), expected_sha)
            self.assertGreaterEqual(len(sender.handovers), 1)
            self.assertGreater(sender.handovers[0].replayed_bytes, 0)
            self.assertLess(sender.handovers[0].freeze_ms, 150.0)
        finally:
            sender.close()

    def test_symmetric_congestion_does_not_switch_and_asymmetric_does(self) -> None:
        """A3 comparator must not switch under symmetric congestion, and must switch when scout is significantly better."""
        clock = FakeClock()
        comp = A3Comparator(initial_backoff_s=15.0, now_fn=clock)
        sender = ContinuitySender(
            carriers=[self.addr_a, self.addr_b],
            stream_id=42,
            auto_recover=False,
            comparator=comp,
        )
        try:
            sender.connect()
            part1 = os.urandom(64 * 1024)
            sender.send(part1)
            self.assertTrue(sender.wait_all_acked(timeout=5.0))

            # Symmetric congestion: active=180ms, scout=165ms (only 15ms < max(25ms, 32.4ms)).
            dec1, rec1 = sender.evaluate_and_maybe_switch(
                self.addr_b, active_rtt_ms=180.0, scout_rtt_ms=165.0
            )
            self.assertFalse(dec1.should_switch)
            self.assertIsNone(rec1)
            self.assertEqual(sender.epoch, 1)
            self.assertEqual(sender.active_addr, self.addr_a)
            self.assertEqual(len(sender.handovers), 0)

            # Advance past backoff; now scout is significantly better (180ms vs 100ms, diff 80ms >= 32.4ms).
            clock.advance(20.0)
            dec2, rec2 = sender.evaluate_and_maybe_switch(
                self.addr_b, active_rtt_ms=180.0, scout_rtt_ms=100.0
            )
            self.assertTrue(dec2.should_switch)
            self.assertIsNotNone(rec2)
            assert rec2 is not None
            self.assertTrue(rec2.success)
            self.assertEqual(sender.epoch, 2)
            self.assertEqual(sender.active_addr, self.addr_b)

            part2 = os.urandom(64 * 1024)
            sender.send(part2)
            self.assertTrue(sender.finish(timeout=5.0))
            self.assertTrue(self.receiver.wait_fin(timeout=5.0))

            expected = part1 + part2
            self.assertEqual(
                hashlib.sha256(self.receiver.received_bytes).hexdigest(),
                hashlib.sha256(expected).hexdigest(),
            )
        finally:
            sender.close()

    def test_epoch_fencing_rejects_stale_old_carrier_frames(self) -> None:
        """Late frames arriving on old carrier with stale epoch < active_epoch must be dropped."""
        part1 = os.urandom(32 * 1024)
        part2 = os.urandom(32 * 1024)
        expected = part1 + part2
        expected_sha = hashlib.sha256(expected).hexdigest()

        sender = ContinuitySender(
            carriers=[self.addr_a, self.addr_b],
            stream_id=42,
            auto_recover=False,
        )
        old_sock: socket.socket | None = None
        try:
            sender.connect()
            sender.send(part1)
            self.assertTrue(sender.wait_all_acked(timeout=5.0))

            # Handover to carrier-b (epoch 1 -> 2), keeping old socket open to inject stale frame.
            rec = sender.handover_to(self.addr_b, reason="test_fencing", keep_old_sock=True)
            self.assertTrue(rec.success)
            self.assertEqual(rec.new_epoch, 2)
            self.assertEqual(self.receiver.active_epoch, 2)
            old_sock = rec.kept_old_sock
            self.assertIsNotNone(old_sock)
            assert old_sock is not None

            # Inject a late/corrupted frame with stale epoch=1 at the exact next expected offset!
            poison = b"STALE_EPOCH_POISON_DATA"
            write_frame(
                old_sock,
                Frame(
                    frame_type=FrameType.DATA,
                    stream_id=42,
                    epoch=1,
                    offset=len(part1),
                    payload=poison,
                ),
            )
            # Wait briefly for receiver to process and drop the stale frame.
            deadline = time.monotonic() + 2.0
            while self.receiver.stale_epoch_drops == 0 and time.monotonic() < deadline:
                time.sleep(0.01)

            self.assertGreaterEqual(self.receiver.stale_epoch_drops, 1)

            # Continue sending valid part2 on epoch=2; stream must remain uncorrupted.
            sender.send(part2)
            self.assertTrue(sender.finish(timeout=5.0))
            self.assertTrue(self.receiver.wait_fin(timeout=5.0))

            received = self.receiver.received_bytes
            self.assertNotIn(poison, received)
            self.assertEqual(len(received), len(expected))
            self.assertEqual(hashlib.sha256(received).hexdigest(), expected_sha)
        finally:
            if old_sock is not None:
                try:
                    old_sock.close()
                except OSError:
                    pass
            sender.close()

    def test_handover_rollback_when_new_carrier_unreachable(self) -> None:
        """If new carrier fails to connect while old carrier is healthy, rollback cleanly."""
        # Reserve and immediately close a local port so connect is deterministically refused.
        tmp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        tmp.bind(("127.0.0.1", 0))
        dead_addr = tmp.getsockname()
        tmp.close()

        part1 = os.urandom(32 * 1024)
        part2 = os.urandom(32 * 1024)
        expected_sha = hashlib.sha256(part1 + part2).hexdigest()

        sender = ContinuitySender(
            carriers=[self.addr_a, dead_addr],
            stream_id=42,
            auto_recover=False,
        )
        try:
            sender.connect()
            sender.send(part1)
            self.assertTrue(sender.wait_all_acked(timeout=5.0))

            rec = sender.handover_to(dead_addr, reason="test_rollback", timeout=0.5)
            self.assertFalse(rec.success)
            self.assertEqual(sender.epoch, 1)
            self.assertEqual(sender.active_addr, self.addr_a)

            # Old carrier remains intact and finishes the stream cleanly.
            sender.send(part2)
            self.assertTrue(sender.finish(timeout=5.0))
            self.assertTrue(self.receiver.wait_fin(timeout=5.0))

            self.assertEqual(
                hashlib.sha256(self.receiver.received_bytes).hexdigest(), expected_sha
            )
        finally:
            sender.close()


if __name__ == "__main__":
    unittest.main()
