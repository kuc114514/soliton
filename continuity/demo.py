"""Runnable CLI demo for the Soliton Step 1 Hot-Swap Engine MVP.

Usage:
    python3 -m continuity.demo
"""

from __future__ import annotations

import hashlib
import os
import threading
import time

from .engine import ContinuityReceiver, ContinuitySender
from .protocol import Frame, FrameType, write_frame


def run_demo(total_bytes: int = 1024 * 1024) -> None:
    payload = os.urandom(total_bytes)
    sent_sha = hashlib.sha256(payload).hexdigest()

    receiver = ContinuityReceiver(stream_id=1, carrier_names=("carrier-a", "carrier-b"))
    receiver.start()
    addr_a = receiver.carriers["carrier-a"].address
    addr_b = receiver.carriers["carrier-b"].address

    sender = ContinuitySender(
        carriers=[addr_a, addr_b],
        stream_id=1,
        max_replay_bytes=256 * 1024,
        chunk_size=16 * 1024,
        stall_timeout_s=0.15,
        auto_recover=True,
    )

    try:
        sender.connect()
        print(f"[demo] started dual loopback carriers: A={addr_a}, B={addr_b}")
        print(f"[demo] streaming {total_bytes // 1024} KiB (SHA256={sent_sha[:16]}...)")

        half = total_bytes // 2
        t_start = time.monotonic()

        # Stream first half, then inject gray failure (silent blackhole: TCP stays open, drops frames & ACKs).
        sender.send(payload[:half])
        assert sender.wait_all_acked(timeout=5.0)
        print("[demo] injecting gray failure (silent blackhole) on carrier-a mid-transfer...")
        receiver.carriers["carrier-a"].fault.drop_all = True

        # Stream second half; monitor detects stall and performs make-before-break handover.
        send_err: list[Exception] = []

        def _send_rest() -> None:
            try:
                sender.send(payload[half:])
            except Exception as exc:  # pragma: no cover
                send_err.append(exc)

        t = threading.Thread(target=_send_rest)
        t.start()
        t.join(timeout=10.0)
        if send_err:
            raise send_err[0]

        assert sender.finish(timeout=10.0), "sender failed to finish"
        assert receiver.wait_fin(timeout=10.0), "receiver did not observe FIN"
        elapsed_ms = (time.monotonic() - t_start) * 1000.0

        # Also demonstrate epoch fencing with a stale-epoch frame on carrier-a.
        receiver.carriers["carrier-a"].fault.drop_all = False
        import socket

        stale_sock = socket.create_connection(addr_a, timeout=2.0)
        try:
            write_frame(
                stale_sock,
                Frame(
                    frame_type=FrameType.DATA,
                    stream_id=1,
                    epoch=1,  # stale epoch (< active_epoch=2)
                    offset=0,
                    payload=b"CORRUPTION_ATTEMPT",
                ),
            )
            time.sleep(0.05)
        finally:
            stale_sock.close()

        recv_bytes = receiver.received_bytes
        recv_sha = hashlib.sha256(recv_bytes).hexdigest()

        print(f"[demo] completed in {elapsed_ms:.1f} ms")
        print(f"[demo] handovers={len(sender.handovers)}, active_epoch={receiver.active_epoch}")
        for idx, h in enumerate(sender.handovers, 1):
            print(
                f"       #{idx}: {h.old_addr} -> {h.new_addr} "
                f"(epoch {h.old_epoch}->{h.new_epoch}, replayed={h.replayed_bytes}B, "
                f"freeze={h.freeze_ms:.2f}ms, reason={h.reason})"
            )
        print(
            f"[demo] bytes: sent={len(payload)}, recv={len(recv_bytes)}, "
            f"deduped={receiver.duplicate_bytes}B, stale_epoch_drops={receiver.stale_epoch_drops}"
        )
        print(f"[demo] SHA256 sent: {sent_sha}")
        print(f"[demo] SHA256 recv: {recv_sha}")
        assert recv_sha == sent_sha, "SHA256 MISMATCH!"
        print("[demo] PASS: zero corruption, zero duplicates, lossless handover verified.")
    finally:
        sender.close()
        receiver.stop()


if __name__ == "__main__":
    run_demo()
