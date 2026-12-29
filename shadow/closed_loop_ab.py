#!/usr/bin/env python3
"""Closed-loop A/B: AlphaController wired into user-space bottleneck.

A  = no control (deep FIFO queue fills)
B0 = fixed alpha=1.0 oracle anchor (cap = true BDP/N, Phase-0 replication)
B1 = dynamic AlphaController, signals estimated WITHOUT peeking at
     bottleneck truth:
     RTTmin/q_delay from pipelined echo probes, C from receiver-side
     delivery-rate max-filter, N = owned bulk flows,
     r_ctrl_owned = controlled delivery rate / C_est.
Cap semantics: per-controlled-flow queued-bytes budget = controller W
(inflight-cap emulation of rwnd clamp, same as phase0-strong exp A).
Blind flow = uncontrolled bulk sharing FIFO, total queue capped 2.5MB
(finite bottleneck buffer). Each run in a subprocess for isolation.
Honest boundary: VM no tc/BBR; mechanism-level, not real-ISP claim.
"""
import socket, threading, time, json, statistics, sys, subprocess, struct
from collections import deque
sys.path.insert(0, __file__.rsplit('/', 1)[0])
from controller import AlphaController, Reading

RATE = 20e6 / 8; BASE_DELAY = 0.040; CHUNK = 8192
BDP = RATE * BASE_DELAY            # 100_000 B (truth, B0 anchor only)
TOTAL_QCAP = 2_500_000             # finite bottleneck buffer
CTRL_DT = 0.1

class Bottleneck:
    def __init__(self):
        self.q = deque(); self.cv = threading.Condition(); self.stop = False
        self.qbytes = 0; self.flow_qbytes = {}
        self.caps = {}             # flow_id -> cap bytes or None (unlimited)
        self.rate = RATE
    def set_cap(self, fid, cap):
        with self.cv:
            self.caps[fid] = cap; self.cv.notify_all()
    def enqueue(self, conn, data, fid, kind):
        with self.cv:
            while not self.stop:
                cap = self.caps.get(fid) if kind == 'bulk' else None
                over_flow = cap is not None and self.flow_qbytes.get(fid, 0) + len(data) > cap
                over_total = kind != 'echo' and self.qbytes + len(data) > TOTAL_QCAP
                if not over_flow and not over_total:
                    break
                self.cv.wait(0.02)
            self.qbytes += len(data)
            self.flow_qbytes[fid] = self.flow_qbytes.get(fid, 0) + len(data)
            self.q.append((time.monotonic() + BASE_DELAY, conn, data, fid))
            self.cv.notify_all()
    def run(self):
        next_free = time.monotonic()
        while not self.stop:
            with self.cv:
                while not self.q and not self.stop:
                    self.cv.wait(0.05)
                if self.stop:
                    return
                release, conn, data, fid = self.q.popleft()
                self.qbytes -= len(data)
                self.flow_qbytes[fid] -= len(data)
                self.cv.notify_all()
            send_at = max(release, next_free); now = time.monotonic()
            if send_at > now:
                time.sleep(send_at - now)
            try:
                conn.sendall(data)
            except OSError:
                pass
            next_free = max(next_free, time.monotonic()) + len(data) / self.rate

def serve(port, ready):
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', port)); srv.listen(32); ready.set()
    def handle(c):
        try:
            mode = c.recv(16).decode().strip()
            if mode in ('bulk', 'blind'):
                buf = b'x' * 65536
                while True:
                    c.sendall(buf)
            else:
                while True:
                    d = c.recv(4096)
                    if not d:
                        break
                    c.sendall(d)
        except OSError:
            pass
    while True:
        c, _ = srv.accept()
        threading.Thread(target=handle, args=(c,), daemon=True).start()

class Proxy:
    def __init__(self, port, server_port, bn, ready):
        self.bn = bn; self.server_port = server_port; self.next_fid = 0
        self.lock = threading.Lock(); self.flow_kind = {}
        srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(('127.0.0.1', port)); srv.listen(32); ready.set()
        self.srv = srv
    def run(self):
        while True:
            c, _ = self.srv.accept()
            threading.Thread(target=self.handle, args=(c,), daemon=True).start()
    def handle(self, client):
        try:
            mode = client.recv(16).decode().strip()
        except OSError:
            return
        with self.lock:
            fid = self.next_fid; self.next_fid += 1
            self.flow_kind[fid] = mode
        client.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 16384)
        upstream = socket.create_connection(('127.0.0.1', self.server_port))
        upstream.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 16384)
        upstream.sendall(mode.ljust(16).encode())
        closed = threading.Event()
        def up():
            try:
                while True:
                    d = client.recv(65536)
                    if not d:
                        break
                    upstream.sendall(d)
            except OSError:
                pass
            closed.set()
            try:
                upstream.close()   # source stops: no new blind bytes enter
            except OSError:
                pass
        def down():
            try:
                while not closed.is_set():
                    d = upstream.recv(CHUNK)
                    if not d:
                        break
                    if not closed.is_set():
                        self.bn.enqueue(client, d, fid, mode)
            except OSError:
                pass
        threading.Thread(target=up, daemon=True).start()
        threading.Thread(target=down, daemon=True).start()

class Client:
    """N controlled bulk drains + pipelined echo probes + optional blind."""
    def __init__(self, proxy_port, n_bulk):
        self.proxy_port = proxy_port; self.n_bulk = n_bulk
        self.bulk_bytes = [0] * n_bulk; self.blind_bytes = 0
        self.errors = 0; self.probes = []          # (recv_t, rtt_ms)
        self.blind_stopped = False
        self.probe_lock = threading.Lock(); self.stop = False
        self.bulk_fids_hint = n_bulk               # fids assigned in connect order after echo
    def _drain(self, sock, idx, blind=False):
        try:
            while not self.stop:
                d = sock.recv(262144)
                if not d:
                    if not (blind and self.blind_stopped):
                        self.errors += 1
                    return
                if blind:
                    self.blind_bytes += len(d)
                else:
                    self.bulk_bytes[idx] += len(d)
        except OSError:
            if not self.stop and not (blind and self.blind_stopped):
                self.errors += 1
    def start_echo(self):
        ic = socket.create_connection(('127.0.0.1', self.proxy_port))
        ic.sendall(b'echo'.ljust(16)); ic.settimeout(20)
        self.echo_sock = ic
        def sender():
            seq = 0
            while not self.stop:
                payload = struct.pack('>Id', seq, time.monotonic()).ljust(64, b'p')
                try:
                    ic.sendall(payload)
                except OSError:
                    self.errors += 1; return
                seq += 1; time.sleep(0.05)
        def receiver():
            buf = b''
            try:
                while not self.stop:
                    d = ic.recv(65536)
                    if not d:
                        self.errors += 1; return
                    buf += d
                    while len(buf) >= 64:
                        seq, t0 = struct.unpack('>Id', buf[:12]); buf = buf[64:]
                        with self.probe_lock:
                            self.probes.append((time.monotonic(), (time.monotonic() - t0) * 1000))
            except OSError:
                if not self.stop:
                    self.errors += 1
        threading.Thread(target=sender, daemon=True).start()
        threading.Thread(target=receiver, daemon=True).start()
    def start_bulk(self):
        self.bulk_socks = []
        for i in range(self.n_bulk):
            bs = socket.create_connection(('127.0.0.1', self.proxy_port))
            bs.sendall(b'bulk'.ljust(16)); self.bulk_socks.append(bs)
            threading.Thread(target=self._drain, args=(bs, i), daemon=True).start()
    def start_blind(self):
        bs = socket.create_connection(('127.0.0.1', self.proxy_port))
        bs.sendall(b'blind'.ljust(16)); self.blind_sock = bs
        threading.Thread(target=self._drain, args=(bs, 0, True), daemon=True).start()
    def stop_blind(self):
        self.blind_stopped = True
        try:
            self.blind_sock.close()
        except Exception:
            pass

def pct(rs, p):
    return rs[min(len(rs) - 1, int(p * len(rs)))] if rs else None

def one(cond, n_bulk, dur, warmup, blind_at=None, blind_dur=0.0, seed_port=0, step=False):
    bn = Bottleneck(); threading.Thread(target=bn.run, daemon=True).start()
    base = 26000 + (seed_port % 400)
    r1, r2 = threading.Event(), threading.Event()
    threading.Thread(target=serve, args=(base, r1), daemon=True).start(); r1.wait()
    proxy = Proxy(base + 1, base, bn, r2); r2.wait()
    threading.Thread(target=proxy.run, daemon=True).start()
    cli = Client(base + 1, n_bulk)
    cli.start_echo(); time.sleep(1.0)              # idle baseline probes
    # echo fid=0, bulk fids 1..N (connect order)
    bulk_fids = list(range(1, n_bulk + 1))
    if cond == 'B0':
        for fid in bulk_fids:
            bn.set_cap(fid, int(BDP / n_bulk))
    cli.start_bulk()
    t_bulk = time.monotonic()
    ctrl = AlphaController() if cond == 'B1' else None
    transitions = []; state_time = {}; applied_cap = None
    snap = deque()                                  # (t, controlled_bytes, blind_bytes)
    rate_hist = deque()                             # (t, delivery_Bps)
    ewma_rtt = None; last_probe_idx = 0
    blind_start = blind_end = fallback_at = None
    recovery_mark = None
    c_est_log = []
    t_end = t_bulk + warmup + dur + (blind_dur + 6 if blind_at else 0) + (18 if step else 0)
    step_marks = {}
    bytes_at_measure = None; blind_bytes_at_measure = 0
    per_flow_at_measure = None
    while time.monotonic() < t_end:
        now = time.monotonic(); t_rel = now - t_bulk
        if step:
            if t_rel >= 6 and 'down' not in step_marks:
                bn.rate = 10e6/8; step_marks['down'] = (now, sum(cli.bulk_bytes))
            if t_rel >= 14 and 'down_end' not in step_marks:
                step_marks['down_end'] = (now, sum(cli.bulk_bytes))
            if t_rel >= 16 and 'up' not in step_marks:
                bn.rate = RATE; step_marks['up'] = (now, sum(cli.bulk_bytes))
            if t_rel >= 24 and 'up_end' not in step_marks:
                step_marks['up_end'] = (now, sum(cli.bulk_bytes))
        if blind_at is not None and blind_start is None and t_rel >= blind_at:
            cli.start_blind(); blind_start = now
        if blind_start is not None and blind_end is None and now - blind_start >= blind_dur:
            cli.stop_blind(); blind_end = now
        if blind_end is not None and recovery_mark is None and now - blind_end >= 3.0:
            recovery_mark = (now, sum(cli.bulk_bytes))
        if bytes_at_measure is None and t_rel >= warmup:
            bytes_at_measure = sum(cli.bulk_bytes)
            per_flow_at_measure = list(cli.bulk_bytes)
            blind_bytes_at_measure = cli.blind_bytes
            t_measure = now
        if ctrl is not None:
            with cli.probe_lock:
                new = cli.probes[last_probe_idx:]; last_probe_idx = len(cli.probes)
                recent = [r for (t, r) in cli.probes if now - t <= 30]
            for _, r in new:
                ewma_rtt = r if ewma_rtt is None else 0.7 * ewma_rtt + 0.3 * r
            rtt_min = min(recent) if recent else BASE_DELAY * 1000
            q_delay = max(0.0, (ewma_rtt or rtt_min) - rtt_min)
            total_ctrl = sum(cli.bulk_bytes)
            snap.append((now, total_ctrl, cli.blind_bytes))
            while snap and now - snap[0][0] > 0.5:
                snap.popleft()
            if len(snap) >= 2 and now - snap[0][0] > 0.05:
                dt_s = now - snap[0][0]
                ctrl_rate = (total_ctrl - snap[0][1]) / dt_s
                blind_rate = (cli.blind_bytes - snap[0][2]) / dt_s
            else:
                ctrl_rate = blind_rate = 0.0
            rate_hist.append((now, ctrl_rate + blind_rate))
            while rate_hist and now - rate_hist[0][0] > 2.0:
                rate_hist.popleft()
            c_est = max((r for _, r in rate_hist), default=0.0)
            c_est_log.append(round(c_est * 8 / 1e6, 2))
            r_ctrl = min(1.0, ctrl_rate / c_est) if c_est > 0 else 0.0
            prev_state = ctrl.state
            state, w = ctrl.step(Reading(
                q_delay_ms=q_delay, rtt_min_ms=rtt_min, capacity_Bps=max(c_est, 1.0),
                n_bulk=n_bulk, r_ctrl_owned=r_ctrl,
                total_Bps=ctrl_rate + blind_rate), now, dt=CTRL_DT)
            state_time[state] = state_time.get(state, 0) + CTRL_DT
            if state != prev_state:
                transitions.append(dict(t=round(t_rel, 2), **{'from': prev_state, 'to': state},
                                        alpha=round(ctrl.alpha, 3), q_ms=round(q_delay, 1),
                                        c_est_mbps=round(c_est * 8 / 1e6, 2),
                                        r_ctrl=round(r_ctrl, 3), reason=ctrl.reason))
                if state == 'BYPASS_FALLBACK' and fallback_at is None:
                    fallback_at = now
            # apply cap with slew limit +-10%/cycle (agy guardrail)
            if w is None:
                new_cap = None
            elif applied_cap is None:
                new_cap = w
            else:
                new_cap = int(min(max(w, applied_cap * 0.9), applied_cap * 1.1))
            if new_cap != applied_cap:
                applied_cap = new_cap
                for fid in bulk_fids:
                    bn.set_cap(fid, applied_cap)
        time.sleep(CTRL_DT)
    cli.stop = True
    elapsed_measure = (t_bulk + warmup + dur) - t_measure if bytes_at_measure is not None else dur
    # goodput over measure window: bytes counted to end incl. blind tail -> recompute capped
    total_bulk = sum(cli.bulk_bytes)
    goodput = (total_bulk - (bytes_at_measure or 0)) / max(elapsed_measure, 0.1) * 8 / 1e6 \
        if not blind_at else None
    per_flow = [round((cli.bulk_bytes[i] - per_flow_at_measure[i]) / max(elapsed_measure, 0.1) * 8 / 1e6, 3)
                for i in range(n_bulk)] if per_flow_at_measure else []
    with cli.probe_lock:
        meas = sorted(r for (t, r) in cli.probes
                      if t_bulk + warmup <= t <= t_bulk + warmup + dur)
        all_r = sorted(r for _, r in cli.probes)
    out = dict(condition=cond, n_bulk=n_bulk, dur=dur, warmup=warmup,
               probes_measure=len(meas),
               rtt_p50=round(statistics.median(meas), 2) if meas else None,
               rtt_p95=round(pct(meas, .95), 2) if meas else None,
               rtt_p99=round(pct(meas, .99), 2) if meas else None,
               bulk_mbps=round(goodput, 3) if goodput is not None else None,
               per_flow_mbps=per_flow, errors=cli.errors,
               transitions=transitions,
               state_time_s={k: round(v, 1) for k, v in state_time.items()},
               final_alpha=round(ctrl.alpha, 3) if ctrl else None,
               c_est_mbps_max=max(c_est_log) if c_est_log else None)
    if step:
        def win_rtt(a, b):
            rs = sorted(r for (t, r) in cli.probes if t_bulk + a <= t <= t_bulk + b)
            return round(statistics.median(rs), 2) if rs else None
        def win_rate(k1, k2):
            (t1, b1), (t2, b2) = step_marks[k1], step_marks[k2]
            return round((b2 - b1) * 8 / 1e6 / (t2 - t1), 3)
        out.update(step_down_mbps_6_14=win_rate('down', 'down_end'),
                   step_up_mbps_16_24=win_rate('up', 'up_end'),
                   rtt_median_down_settled_12_16=win_rtt(12, 16),
                   rtt_median_up_settled_22_28=win_rtt(22, 28))
    if blind_at is not None:
        out.update(blind_inject_t=round(blind_start - t_bulk, 2) if blind_start else None,
                   fallback_after_inject_s=round(fallback_at - blind_start, 2)
                   if (fallback_at and blind_start) else None,
                   blind_mbps_total=round(cli.blind_bytes * 8 / 1e6 / max(blind_dur, 1), 2),
                   recovery_mbps=round((sum(cli.bulk_bytes) - recovery_mark[1]) * 8 / 1e6
                                       / max(time.monotonic() - recovery_mark[0], 0.1), 3)
                   if recovery_mark else None)
    print(json.dumps(out))

def run_one_sub(cond, n, dur, warmup, blind_at=None, blind_dur=0.0, seed=0):
    args = [sys.executable, __file__, 'one', cond, str(n), str(dur), str(warmup),
            str(blind_at if blind_at is not None else -1), str(blind_dur), str(seed)]
    out = subprocess.run(args, capture_output=True, text=True, timeout=dur + warmup + blind_dur + 90)
    if out.returncode != 0:
        raise RuntimeError(f"{cond} N={n} failed: {out.stderr[-2000:]}")
    return json.loads(out.stdout.strip().splitlines()[-1])

if __name__ == '__main__':
    cmd = sys.argv[1] if len(sys.argv) > 1 else 'matrix'
    if cmd == 'one':
        ba = float(sys.argv[6])
        one(sys.argv[2], int(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5]),
            blind_at=ba if ba >= 0 else None, blind_dur=float(sys.argv[7]),
            seed_port=int(sys.argv[8]))
    elif cmd == 'pilot':
        for cond in ('A', 'B0', 'B1'):
            print(json.dumps(run_one_sub(cond, 1, 8, 3, seed=hash(cond) % 300)), flush=True)
    elif cmd == 'step':
        # capacity step 20->10 (t=6) ->20 (t=16), B1 N=1, subprocess isolation
        out = subprocess.run([sys.executable, __file__, 'one-step'], capture_output=True, text=True, timeout=120)
        print(out.stdout.strip().splitlines()[-1]); print(out.stderr[-500:], file=sys.stderr)
        json.dump(json.loads(out.stdout.strip().splitlines()[-1]), open('closed_loop_step.json', 'w'), indent=1)
    elif cmd == 'one-step':
        one('B1', 1, 8, 3, seed_port=123, step=True)
    elif cmd == 'blind':
        r = run_one_sub('B1', 1, 8, 3, blind_at=6, blind_dur=15, seed=77)
        print(json.dumps(r, indent=1))
        json.dump(r, open('closed_loop_blind.json', 'w'), indent=1)
    elif cmd == 'matrix':
        dur, warmup, reps = 10.0, 3.0, 2
        results = []; seed = 0
        for rep in range(reps):
            for n in (1, 2, 4):
                conds = ['A', 'B0', 'B1']
                conds = conds[rep % 3:] + conds[:rep % 3]   # rotate order vs drift
                for cond in conds:
                    seed += 37
                    r = run_one_sub(cond, n, dur, warmup, seed=seed)
                    r['rep'] = rep; results.append(r)
                    print(json.dumps({k: r[k] for k in
                          ('condition', 'n_bulk', 'rep', 'rtt_p50', 'rtt_p99',
                           'bulk_mbps', 'per_flow_mbps', 'errors', 'final_alpha')}), flush=True)
        json.dump(results, open('closed_loop_results.json', 'w'), indent=1)
        print('\n=== aggregate median ===')
        for n in (1, 2, 4):
            for cond in ('A', 'B0', 'B1'):
                rs = [r for r in results if r['n_bulk'] == n and r['condition'] == cond]
                print(f"N={n} {cond}: p50={statistics.median(r['rtt_p50'] for r in rs)} "
                      f"p99={statistics.median(r['rtt_p99'] for r in rs)} "
                      f"mbps={statistics.median(r['bulk_mbps'] for r in rs)} "
                      f"errors={sum(r['errors'] for r in rs)}")
