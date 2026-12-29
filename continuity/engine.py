"""Dual-carrier make-before-break hot-swap engine (Python stdlib only).

Simulates two independent physical carriers over local TCP loopback sockets
with fault injection (hard kill, gray-failure ACK stall, blackhole, RTT delay)
and implements lossless make-before-break handover:
    1. Establish new carrier (Make)
    2. Bump monotonic epoch and exchange HANDOVER / HANDOVER_ACK (Epoch Fencing)
    3. Replay unacknowledged bytes from ReplayRing
    4. Atomically switch active stream to new carrier and close old carrier (Break)
"""

from __future__ import annotations

import socket
import threading
import time
from dataclasses import dataclass
from typing import Callable

from .comparator import A3Comparator, A3Decision, CarrierMetrics
from .protocol import Frame, FrameType, read_frame, write_frame
from .ring import ReplayRing, StreamReassembler


@dataclass
class CarrierFaultController:
    """Fault-injection knobs for a simulated TCP carrier."""

    stall_ack: bool = False  # Gray failure: receive frames but stop sending ACKs
    drop_all: bool = False  # Gray blackhole: keep TCP open, silently drop all frames
    delay_ms: float = 0.0  # Artificial one-way/RTT processing delay in ms

    def __post_init__(self) -> None:
        self._lock = threading.Lock()
        self._sockets: list[socket.socket] = []

    def register_socket(self, sock: socket.socket) -> None:
        with self._lock:
            self._sockets.append(sock)

    def unregister_socket(self, sock: socket.socket) -> None:
        with self._lock:
            if sock in self._sockets:
                self._sockets.remove(sock)

    def kill_active_connections(self) -> int:
        """Abruptly close all active TCP sockets on this carrier (simulates hard kill)."""
        with self._lock:
            socks = list(self._sockets)
        killed = 0
        for s in socks:
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                s.close()
                killed += 1
            except OSError:
                pass
        return killed


class TCPCarrierListener:
    """One local TCP loopback endpoint representing a single physical carrier."""

    def __init__(
        self,
        name: str,
        receiver: ContinuityReceiver,
        host: str = "127.0.0.1",
        port: int = 0,
    ) -> None:
        self.name = name
        self.receiver = receiver
        self.fault = CarrierFaultController()
        self._server_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._server_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._server_sock.bind((host, port))
        self._server_sock.listen(16)
        self._server_sock.settimeout(0.1)
        self.address: tuple[str, int] = self._server_sock.getsockname()
        self._stop_event = threading.Event()
        self._accept_thread = threading.Thread(
            target=self._accept_loop, name=f"carrier-{name}-accept", daemon=True
        )
        self._client_threads: list[threading.Thread] = []

    def start(self) -> None:
        self._accept_thread.start()

    def stop(self) -> None:
        self._stop_event.set()
        self.fault.kill_active_connections()
        try:
            self._server_sock.close()
        except OSError:
            pass
        self._accept_thread.join(timeout=2.0)
        for t in self._client_threads:
            t.join(timeout=1.0)

    def _accept_loop(self) -> None:
        while not self._stop_event.is_set():
            try:
                conn, _ = self._server_sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            self.fault.register_socket(conn)
            t = threading.Thread(
                target=self.receiver._handle_carrier_conn,
                args=(conn, self.fault, self.name),
                name=f"carrier-{self.name}-conn",
                daemon=True,
            )
            t.start()
            self._client_threads.append(t)


class ContinuityReceiver:
    """Logical stream receiver listening on multiple simulated TCP carriers."""

    def __init__(
        self,
        stream_id: int = 1,
        carrier_names: tuple[str, ...] = ("carrier-a", "carrier-b"),
        on_data: Callable[[bytes], None] | None = None,
    ) -> None:
        self.stream_id = stream_id
        self._on_data = on_data
        self._lock = threading.Lock()
        self._active_epoch = 1
        self._reassembler = StreamReassembler(initial_offset=0)
        self._received = bytearray()
        self._fin_received = False
        self._fin_event = threading.Event()
        self._stale_epoch_drops = 0
        self._handover_count = 0
        self._frames_received = 0

        self.carriers: dict[str, TCPCarrierListener] = {
            name: TCPCarrierListener(name=name, receiver=self)
            for name in carrier_names
        }

    def start(self) -> None:
        for carrier in self.carriers.values():
            carrier.start()

    def stop(self) -> None:
        for carrier in self.carriers.values():
            carrier.stop()

    @property
    def active_epoch(self) -> int:
        with self._lock:
            return self._active_epoch

    @property
    def stale_epoch_drops(self) -> int:
        with self._lock:
            return self._stale_epoch_drops

    @property
    def handover_count(self) -> int:
        with self._lock:
            return self._handover_count

    @property
    def duplicate_bytes(self) -> int:
        with self._lock:
            return self._reassembler.total_duplicate_bytes

    @property
    def received_bytes(self) -> bytes:
        with self._lock:
            return bytes(self._received)

    @property
    def next_expected_offset(self) -> int:
        with self._lock:
            return self._reassembler.next_expected_offset

    def wait_fin(self, timeout: float = 10.0) -> bool:
        return self._fin_event.wait(timeout=timeout)

    def _handle_carrier_conn(
        self, sock: socket.socket, fault: CarrierFaultController, carrier_name: str
    ) -> None:
        try:
            sock.settimeout(0.2)
            while True:
                try:
                    frame = read_frame(sock)
                except socket.timeout:
                    continue
                except (OSError, EOFError):
                    break
                if frame is None:
                    break

                # Simulate gray blackhole: read from TCP so connection stays open,
                # but silently discard without processing or ACKing.
                if fault.drop_all:
                    continue

                if fault.delay_ms > 0:
                    time.sleep(fault.delay_ms / 1000.0)

                reply: Frame | None = None
                accepted_chunk = b""

                with self._lock:
                    self._frames_received += 1

                    # Epoch fencing: drop any frame from a superseded epoch.
                    if frame.epoch < self._active_epoch:
                        self._stale_epoch_drops += 1
                        continue

                    if frame.frame_type == FrameType.HANDOVER:
                        if frame.epoch > self._active_epoch:
                            self._active_epoch = frame.epoch
                            self._handover_count += 1
                        reply = Frame(
                            frame_type=FrameType.HANDOVER_ACK,
                            stream_id=frame.stream_id,
                            epoch=self._active_epoch,
                            offset=self._reassembler.next_expected_offset,
                        )

                    elif frame.frame_type == FrameType.DATA:
                        if frame.epoch != self._active_epoch:
                            # Reject un-handshaked future epoch DATA frames.
                            continue
                        res = self._reassembler.ingest(frame.offset, frame.payload)
                        if res.accepted:
                            self._received.extend(res.accepted)
                            accepted_chunk = res.accepted
                        if not fault.stall_ack:
                            reply = Frame(
                                frame_type=FrameType.ACK,
                                stream_id=frame.stream_id,
                                epoch=self._active_epoch,
                                offset=self._reassembler.next_expected_offset,
                            )

                    elif frame.frame_type == FrameType.FIN:
                        if frame.epoch != self._active_epoch:
                            continue
                        if frame.offset <= self._reassembler.next_expected_offset:
                            self._fin_received = True
                            self._fin_event.set()
                        if not fault.stall_ack:
                            reply = Frame(
                                frame_type=FrameType.ACK,
                                stream_id=frame.stream_id,
                                epoch=self._active_epoch,
                                offset=self._reassembler.next_expected_offset,
                            )

                if accepted_chunk and self._on_data is not None:
                    self._on_data(accepted_chunk)

                if reply is not None:
                    try:
                        write_frame(sock, reply)
                    except OSError:
                        break
        finally:
            fault.unregister_socket(sock)
            try:
                sock.close()
            except OSError:
                pass


@dataclass
class HandoverRecord:
    success: bool
    old_epoch: int
    new_epoch: int
    old_addr: tuple[str, int]
    new_addr: tuple[str, int]
    replayed_bytes: int
    freeze_ms: float
    reason: str
    kept_old_sock: socket.socket | None = None


class ContinuitySender:
    """Logical stream sender with bounded ReplayRing, make-before-break handover,
    and automatic gray-failure / dead-carrier recovery."""

    def __init__(
        self,
        carriers: list[tuple[str, int]],
        stream_id: int = 1,
        max_replay_bytes: int = 2 * 1024 * 1024,
        chunk_size: int = 16 * 1024,
        stall_timeout_s: float = 0.25,
        auto_recover: bool = True,
        comparator: A3Comparator | None = None,
    ) -> None:
        if not carriers:
            raise ValueError("at least one carrier address is required")
        self.carriers = list(carriers)
        self.stream_id = stream_id
        self.chunk_size = chunk_size
        self.stall_timeout_s = stall_timeout_s
        self.auto_recover = auto_recover
        self.comparator = comparator or A3Comparator()
        self.ring = ReplayRing(max_bytes=max_replay_bytes)

        self._state_lock = threading.Lock()
        self._space_cond = threading.Condition(self._state_lock)
        self._send_lock = threading.Lock()
        self._handover_lock = threading.Lock()

        self._epoch = 1
        self._active_idx = 0
        self._active_addr = self.carriers[0]
        self._active_sock: socket.socket | None = None
        self._active_dead = False
        self._unacked_since: float | None = None
        self._last_ack_time: float = time.monotonic()
        self._active_rtt_ms: float = 1.0
        self._send_times: dict[int, float] = {}
        self._closed = False

        self.handovers: list[HandoverRecord] = []
        self._monitor_thread: threading.Thread | None = None

    @property
    def epoch(self) -> int:
        with self._state_lock:
            return self._epoch

    @property
    def active_addr(self) -> tuple[str, int]:
        with self._state_lock:
            return self._active_addr

    @property
    def active_rtt_ms(self) -> float:
        with self._state_lock:
            return self._active_rtt_ms

    def connect(self, timeout: float = 3.0) -> None:
        sock = self._dial(self._active_addr, timeout=timeout)
        with self._state_lock:
            self._active_sock = sock
            self._active_dead = False
            self._last_ack_time = time.monotonic()
        self._start_reader(sock, epoch=self._epoch)
        if self.auto_recover and len(self.carriers) > 1:
            self._monitor_thread = threading.Thread(
                target=self._monitor_loop, name="continuity-monitor", daemon=True
            )
            self._monitor_thread.start()

    def _dial(self, addr: tuple[str, int], timeout: float = 2.0) -> socket.socket:
        sock = socket.create_connection(addr, timeout=timeout)
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        return sock

    def _start_reader(self, sock: socket.socket, epoch: int) -> None:
        t = threading.Thread(
            target=self._reader_loop,
            args=(sock, epoch),
            name=f"sender-reader-ep{epoch}",
            daemon=True,
        )
        t.start()

    def _reader_loop(self, sock: socket.socket, my_epoch: int) -> None:
        sock.settimeout(0.15)
        while True:
            with self._state_lock:
                if self._closed or self._epoch != my_epoch:
                    return
            try:
                frame = read_frame(sock)
            except socket.timeout:
                continue
            except (OSError, EOFError):
                with self._state_lock:
                    if self._epoch == my_epoch and self._active_sock is sock:
                        self._active_dead = True
                        self._space_cond.notify_all()
                return

            if frame is None:
                with self._state_lock:
                    if self._epoch == my_epoch and self._active_sock is sock:
                        self._active_dead = True
                        self._space_cond.notify_all()
                return

            if frame.frame_type in (FrameType.ACK, FrameType.HANDOVER_ACK):
                now = time.monotonic()
                with self._state_lock:
                    if frame.epoch != self._epoch:
                        continue
                    newly = self.ring.ack(frame.offset)
                    self._last_ack_time = now
                    # Update RTT estimate from earliest acknowledged send timestamp.
                    acked_keys = [k for k in self._send_times if k <= frame.offset]
                    if acked_keys:
                        latest_key = max(acked_keys)
                        sample_ms = max(0.05, (now - self._send_times[latest_key]) * 1000.0)
                        self._active_rtt_ms = 0.7 * self._active_rtt_ms + 0.3 * sample_ms
                        for k in acked_keys:
                            del self._send_times[k]
                    if self.ring.unacked_bytes == 0:
                        self._unacked_since = None
                    elif newly > 0:
                        self._unacked_since = now
                    self._space_cond.notify_all()

    def _next_standby_addr(self) -> tuple[str, int] | None:
        if len(self.carriers) <= 1:
            return None
        with self._state_lock:
            nxt = (self._active_idx + 1) % len(self.carriers)
            return self.carriers[nxt]

    def _monitor_loop(self) -> None:
        while True:
            time.sleep(0.02)
            with self._state_lock:
                if self._closed:
                    return
                dead = self._active_dead
                stalled = (
                    self.ring.unacked_bytes > 0
                    and self._unacked_since is not None
                    and (time.monotonic() - self._unacked_since) >= self.stall_timeout_s
                )
                active_rtt = self._active_rtt_ms
            if dead or stalled:
                target = self._next_standby_addr()
                if target is None:
                    continue
                decision = self.comparator.evaluate(
                    active=CarrierMetrics(
                        rtt_ms=active_rtt, alive=not dead, stalled=stalled
                    ),
                    scout=CarrierMetrics(rtt_ms=1.0, alive=True, stalled=False),
                )
                if decision.should_switch:
                    reason = "hard_kill_recovery" if dead else "gray_failure_stall"
                    self.handover_to(target, reason=reason)

    def probe_carrier_rtt_ms(self, addr: tuple[str, int], timeout: float = 1.0) -> float | None:
        """Measure lightweight TCP connect RTT to a scout carrier."""
        t0 = time.monotonic()
        try:
            s = self._dial(addr, timeout=timeout)
            rtt_ms = (time.monotonic() - t0) * 1000.0
            s.close()
            return rtt_ms
        except OSError:
            return None

    def evaluate_and_maybe_switch(
        self,
        scout_addr: tuple[str, int],
        active_rtt_ms: float | None = None,
        scout_rtt_ms: float | None = None,
        active_stalled: bool = False,
    ) -> tuple[A3Decision, HandoverRecord | None]:
        """Run Event-A3 comparator and trigger make-before-break handover only if approved."""
        a_rtt = self.active_rtt_ms if active_rtt_ms is None else active_rtt_ms
        if scout_rtt_ms is None:
            measured = self.probe_carrier_rtt_ms(scout_addr)
            if measured is None:
                scout_metrics = CarrierMetrics(rtt_ms=9999.0, alive=False, stalled=True)
            else:
                scout_metrics = CarrierMetrics(rtt_ms=measured, alive=True, stalled=False)
        else:
            scout_metrics = CarrierMetrics(rtt_ms=scout_rtt_ms, alive=True, stalled=False)

        active_metrics = CarrierMetrics(
            rtt_ms=a_rtt,
            alive=not self._active_dead,
            stalled=active_stalled,
        )
        decision = self.comparator.evaluate(active=active_metrics, scout=scout_metrics)
        if not decision.should_switch:
            return decision, None
        rec = self.handover_to(scout_addr, reason=decision.reason)
        return decision, rec

    def handover_to(
        self,
        new_addr: tuple[str, int],
        reason: str = "manual",
        timeout: float = 2.0,
        keep_old_sock: bool = False,
    ) -> HandoverRecord:
        """Execute make-before-break handover to new_addr with epoch fencing and replay."""
        with self._handover_lock:
            t0 = time.monotonic()
            with self._state_lock:
                old_epoch = self._epoch
                old_addr = self._active_addr
                new_epoch = old_epoch + 1
                current_acked = self.ring.acked_offset

            # Step 1: Make new carrier connection while old remains intact.
            try:
                new_sock = self._dial(new_addr, timeout=timeout)
            except OSError:
                self.comparator.record_switch_event()
                rec = HandoverRecord(
                    success=False,
                    old_epoch=old_epoch,
                    new_epoch=old_epoch,
                    old_addr=old_addr,
                    new_addr=new_addr,
                    replayed_bytes=0,
                    freeze_ms=(time.monotonic() - t0) * 1000.0,
                    reason=f"{reason}:dial_failed",
                )
                self.handovers.append(rec)
                return rec

            # Step 2: Send HANDOVER(new_epoch) and wait for receiver's HANDOVER_ACK.
            try:
                new_sock.settimeout(timeout)
                write_frame(
                    new_sock,
                    Frame(
                        frame_type=FrameType.HANDOVER,
                        stream_id=self.stream_id,
                        epoch=new_epoch,
                        offset=current_acked,
                    ),
                )
                resp = read_frame(new_sock)
                if (
                    resp is None
                    or resp.frame_type != FrameType.HANDOVER_ACK
                    or resp.epoch != new_epoch
                ):
                    raise OSError("invalid HANDOVER_ACK response")
                peer_acked = resp.offset
            except (OSError, EOFError):
                try:
                    new_sock.close()
                except OSError:
                    pass
                self.comparator.record_switch_event()
                rec = HandoverRecord(
                    success=False,
                    old_epoch=old_epoch,
                    new_epoch=old_epoch,
                    old_addr=old_addr,
                    new_addr=new_addr,
                    replayed_bytes=0,
                    freeze_ms=(time.monotonic() - t0) * 1000.0,
                    reason=f"{reason}:handshake_failed",
                )
                self.handovers.append(rec)
                return rec

            # Step 3: Hold send lock, replay all unacked bytes on new_sock, swap active.
            replayed_bytes = 0
            old_sock: socket.socket | None = None
            with self._send_lock:
                with self._state_lock:
                    self.ring.ack(peer_acked)
                    slices = self.ring.unacked_slices(from_offset=peer_acked)

                try:
                    for off, chunk in slices:
                        write_frame(
                            new_sock,
                            Frame(
                                frame_type=FrameType.DATA,
                                stream_id=self.stream_id,
                                epoch=new_epoch,
                                offset=off,
                                payload=chunk,
                            ),
                        )
                        replayed_bytes += len(chunk)
                except OSError:
                    try:
                        new_sock.close()
                    except OSError:
                        pass
                    self.comparator.record_switch_event()
                    rec = HandoverRecord(
                        success=False,
                        old_epoch=old_epoch,
                        new_epoch=old_epoch,
                        old_addr=old_addr,
                        new_addr=new_addr,
                        replayed_bytes=replayed_bytes,
                        freeze_ms=(time.monotonic() - t0) * 1000.0,
                        reason=f"{reason}:replay_failed",
                    )
                    self.handovers.append(rec)
                    return rec

                now = time.monotonic()
                with self._state_lock:
                    old_sock = self._active_sock
                    self._active_sock = new_sock
                    self._active_addr = new_addr
                    if new_addr in self.carriers:
                        self._active_idx = self.carriers.index(new_addr)
                    self._epoch = new_epoch
                    self._active_dead = False
                    self._last_ack_time = now
                    self._unacked_since = now if self.ring.unacked_bytes > 0 else None
                    self._space_cond.notify_all()

                self._start_reader(new_sock, epoch=new_epoch)

            # Step 4: Break old carrier (unless caller asked to retain it for fencing tests).
            kept: socket.socket | None = None
            if keep_old_sock:
                kept = old_sock
            elif old_sock is not None:
                try:
                    old_sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                try:
                    old_sock.close()
                except OSError:
                    pass

            freeze_ms = (time.monotonic() - t0) * 1000.0
            self.comparator.record_switch_event()
            rec = HandoverRecord(
                success=True,
                old_epoch=old_epoch,
                new_epoch=new_epoch,
                old_addr=old_addr,
                new_addr=new_addr,
                replayed_bytes=replayed_bytes,
                freeze_ms=freeze_ms,
                reason=reason,
                kept_old_sock=kept,
            )
            self.handovers.append(rec)
            return rec

    def send(self, data: bytes, timeout: float = 10.0) -> None:
        """Send arbitrary application bytes reliably across carrier handovers."""
        view = memoryview(data)
        pos = 0
        deadline = time.monotonic() + timeout
        while pos < len(view):
            chunk = bytes(view[pos : pos + self.chunk_size])
            with self._space_cond:
                while not self.ring.can_accept(len(chunk)):
                    if self._closed:
                        raise RuntimeError("sender closed")
                    rem = deadline - time.monotonic()
                    if rem <= 0:
                        raise TimeoutError("timed out waiting for replay ring space")
                    self._space_cond.wait(timeout=min(0.05, rem))

            with self._send_lock:
                with self._state_lock:
                    if not self.ring.can_accept(len(chunk)):
                        continue
                    offset = self.ring.push(chunk)
                    now = time.monotonic()
                    if self._unacked_since is None:
                        self._unacked_since = now
                    self._send_times[offset + len(chunk)] = now
                    sock = self._active_sock
                    epoch = self._epoch

                if sock is not None:
                    try:
                        write_frame(
                            sock,
                            Frame(
                                frame_type=FrameType.DATA,
                                stream_id=self.stream_id,
                                epoch=epoch,
                                offset=offset,
                                payload=chunk,
                            ),
                        )
                    except OSError:
                        # Bytes are already safely in ReplayRing; mark dead so handover replays them.
                        with self._state_lock:
                            if self._active_sock is sock:
                                self._active_dead = True
                                self._space_cond.notify_all()
            pos += len(chunk)

    def wait_all_acked(self, timeout: float = 10.0) -> bool:
        deadline = time.monotonic() + timeout
        with self._space_cond:
            while self.ring.unacked_bytes > 0:
                rem = deadline - time.monotonic()
                if rem <= 0:
                    return False
                self._space_cond.wait(timeout=min(0.05, rem))
            return True

    def finish(self, timeout: float = 10.0) -> bool:
        """Wait for all bytes to be ACKed, then send FIN on the active carrier."""
        if not self.wait_all_acked(timeout=timeout):
            return False
        with self._send_lock:
            with self._state_lock:
                sock = self._active_sock
                epoch = self._epoch
                final_offset = self.ring.next_offset
            if sock is not None:
                try:
                    write_frame(
                        sock,
                        Frame(
                            frame_type=FrameType.FIN,
                            stream_id=self.stream_id,
                            epoch=epoch,
                            offset=final_offset,
                        ),
                    )
                except OSError:
                    return False
        return True

    def close(self) -> None:
        with self._state_lock:
            self._closed = True
            sock = self._active_sock
            self._active_sock = None
            self._space_cond.notify_all()
        if sock is not None:
            try:
                sock.close()
            except OSError:
                pass
        if self._monitor_thread is not None:
            self._monitor_thread.join(timeout=1.0)
