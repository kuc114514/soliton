#!/usr/bin/env python3
"""WindRush v3.1.0 read-only environment & existing-node detector.

Design invariants (zero-leakage, read-only):
  1. Never modifies any file, never restarts any service, never sends network
     requests or telemetry.
  2. Never reads or emits credentials: uuid, password, privateKey, shortIds,
     key, secret, token, auth, etc. are dropped at parser ingress and stripped
     again before serialization.
  3. Never opens panel SQLite databases (3x-ui / x-ui / s-ui / marzban); marks
     detected panel nodes with managed_by_panel=True.
  4. Never calls `docker inspect` (env vars may contain secrets).
  5. Supports `--fixture FILE` for deterministic offline testing.
"""
import argparse
import json
import os
import platform
import re
import shutil
import subprocess
import sys

try:
    import tomllib  # Python 3.11+
except ImportError:  # pragma: no cover
    tomllib = None


# Known proxy engines (lowercase canonical names) and matching process/image tokens.
ENGINE_PATTERNS = {
    "xray": ("xray",),
    "v2ray": ("v2ray",),
    "sing-box": ("sing-box", "singbox"),
    "hysteria2": ("hysteria", "hysteria2"),
    "ssserver": ("ssserver", "ss-server", "shadowsocks-rust", "sslocal"),
    "trojan": ("trojan", "trojan-go"),
    "mihomo": ("mihomo", "clash", "clash-meta"),
    "snell": ("snell-server", "snell"),
    "naive": ("naive", "caddy-naive"),
}

PANEL_PATTERNS = {
    "3x-ui": ("3x-ui",),
    "x-ui": ("x-ui",),
    "s-ui": ("s-ui",),
    "marzban": ("marzban",),
    "hiddify": ("hiddify",),
    "v2ray-agent": ("v2ray-agent",),
    "baota": ("bt-panel", "baota"),
    "1panel": ("1panel",),
}

# Flags whose next argument may hold an inline secret on the command line.
CMDLINE_SECRET_FLAGS = {
    "-k", "--password", "--passwd", "--pass", "--auth", "--token",
    "--secret", "--key", "-w", "--psk", "--uuid",
}

# Strict key blacklist for recursive post-sanitization.
SENSITIVE_KEY_TOKENS = (
    "uuid", "password", "passwd", "privatekey", "private_key", "privkey",
    "shortid", "short_id", "secret", "token", "auth", "psk", "credential",
    "obfs-password", "obfs_password", "alterid", "alter_id", "decryption",
    "encryption", "username", "users", "clients", "key_path", "private",
)

NODE_ALLOWED_FIELDS = (
    "engine", "protocol", "transport", "security", "l4", "port", "listen",
    "managed_by_panel",
)

PANEL_DB_EXTS = (".db", ".sqlite", ".sqlite3")


def _run_cmd(cmd, timeout=2):
    try:
        res = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, check=False
        )
        return res.stdout or ""
    except Exception:
        return ""


def _match_engine(text):
    low = (text or "").lower()
    # Check specific tokens before generic ones (e.g. 3x-ui before x-ui).
    for eng, tokens in ENGINE_PATTERNS.items():
        for tok in tokens:
            if re.search(rf"(?:^|[^a-z0-9]){re.escape(tok)}(?:$|[^a-z0-9])", low):
                return eng
    return None


def _match_panels(text):
    low = (text or "").lower()
    found = []
    if re.search(r"(?:^|[^a-z0-9])3x-ui(?:$|[^a-z0-9])", low):
        found.append("3x-ui")
    elif re.search(r"(?:^|[^a-z0-9])x-ui(?:$|[^a-z0-9])", low):
        found.append("x-ui")
    for panel in ("s-ui", "marzban", "hiddify", "v2ray-agent", "1panel"):
        if re.search(rf"(?:^|[^a-z0-9]){re.escape(panel)}(?:$|[^a-z0-9])", low):
            found.append(panel)
    if re.search(r"(?:^|[^a-z0-9])(bt-panel|baota)(?:$|[^a-z0-9])", low):
        found.append("baota")
    for panel in ():
        if re.search(rf"(?:^|[^a-z0-9]){re.escape(panel)}(?:$|[^a-z0-9])", low):
            found.append(panel)
    return found


def strip_cmdline_secrets(argv):
    """Return a sanitized copy of argv with secret flags and their values removed."""
    cleaned = []
    skip_next = False
    for arg in argv:
        if skip_next:
            skip_next = False
            continue
        low = arg.lower()
        if low in CMDLINE_SECRET_FLAGS:
            skip_next = True
            continue
        if "=" in arg:
            flag, _ = arg.split("=", 1)
            if flag.lower() in CMDLINE_SECRET_FLAGS or any(
                tok in flag.lower() for tok in ("pass", "secret", "token", "auth", "key", "uuid")
            ):
                continue
        cleaned.append(arg)
    return cleaned


def extract_config_paths_from_argv(argv):
    """Extract only -c / --config / -config paths after stripping inline secrets."""
    safe_argv = strip_cmdline_secrets(argv)
    paths = []
    i = 0
    while i < len(safe_argv):
        tok = safe_argv[i]
        if tok in ("-c", "--config", "-config", "--config-file") and i + 1 < len(safe_argv):
            paths.append(safe_argv[i + 1])
            i += 2
            continue
        for prefix in ("--config=", "-config=", "-c="):
            if tok.startswith(prefix) and len(tok) > len(prefix):
                paths.append(tok[len(prefix):])
                break
        i += 1
    return paths


# ---------------------------------------------------------------------------
# L1: Processes, systemd units, Docker containers (read-only, no inspect)
# ---------------------------------------------------------------------------

def probe_processes(fixture=None):
    """Return list of {pid, engine, config_paths} and detected panel names."""
    procs = []
    panels = set()
    if fixture is not None:
        raw_procs = fixture.get("processes", [])
    else:
        raw_procs = []
        if os.path.isdir("/proc"):
            for entry in os.listdir("/proc"):
                if not entry.isdigit():
                    continue
                pid = int(entry)
                try:
                    with open(f"/proc/{pid}/comm", encoding="utf-8", errors="ignore") as f:
                        comm = f.read().strip()
                    with open(f"/proc/{pid}/cmdline", "rb") as f:
                        raw_cmd = f.read()
                    argv = [
                        part.decode("utf-8", errors="ignore")
                        for part in raw_cmd.split(b"\x00")
                        if part
                    ]
                    raw_procs.append({"pid": pid, "comm": comm, "argv": argv})
                except OSError:
                    continue

    for p in raw_procs:
        pid = p.get("pid")
        comm = str(p.get("comm", ""))
        argv = p.get("argv") or []
        if isinstance(argv, str):
            argv = argv.split()
        exe_name = os.path.basename(argv[0]) if argv else comm
        combined = f"{comm} {exe_name}"
        for pan in _match_panels(combined):
            panels.add(pan)
        eng = _match_engine(combined)
        if eng:
            cfg_paths = extract_config_paths_from_argv(argv)
            # Also check if config path hints at a panel (e.g., /usr/local/x-ui/bin/config.json)
            for cp in cfg_paths:
                for pan in _match_panels(cp):
                    panels.add(pan)
            procs.append({
                "pid": pid,
                "engine": eng,
                "config_paths": cfg_paths,
            })
    return procs, sorted(panels)


def probe_systemd_units(fixture=None):
    """Return detected engines and panels from running systemd services."""
    engines = set()
    panels = set()
    if fixture is not None:
        lines = fixture.get("systemd_units", [])
        if isinstance(lines, str):
            lines = lines.splitlines()
    else:
        if not shutil.which("systemctl"):
            return [], []
        out = _run_cmd([
            "systemctl", "list-units", "--type=service", "--state=running",
            "--no-pager", "--no-legend",
        ])
        lines = out.splitlines()

    for line in lines:
        unit = line.strip().split()[0] if line.strip() else ""
        if not unit:
            continue
        eng = _match_engine(unit)
        if eng:
            engines.add(eng)
        for pan in _match_panels(unit):
            panels.add(pan)
    return sorted(engines), sorted(panels)


def probe_docker_ports(fixture=None):
    """Parse `docker ps --format` only. NEVER runs `docker inspect`."""
    nodes = []
    panels = set()
    occupied_tcp = set()
    occupied_udp = set()

    if fixture is not None:
        lines = fixture.get("docker_ps", [])
        if isinstance(lines, str):
            lines = lines.splitlines()
    else:
        if not shutil.which("docker"):
            return nodes, [], occupied_tcp, occupied_udp
        out = _run_cmd(["docker", "ps", "--format", "{{.Names}}\t{{.Image}}\t{{.Ports}}"])
        lines = out.splitlines()

    port_re = re.compile(r"(?:(?P<listen>[0-9a-fA-F.:*\[\]]+):)?(?P<port>\d+)->\d+/(?P<proto>tcp|udp)")
    for line in lines:
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        cname = parts[0].strip()
        image = parts[1].strip()
        ports_str = parts[2].strip() if len(parts) >= 3 else ""
        label = f"{cname} {image}"
        found_panels = _match_panels(label)
        for pan in found_panels:
            panels.add(pan)
        eng = _match_engine(label) or (found_panels[0] if found_panels else None)
        for m in port_re.finditer(ports_str):
            port = int(m.group("port"))
            l4 = m.group("proto").lower()
            listen = (m.group("listen") or "0.0.0.0").strip("[]")
            if l4 == "tcp":
                occupied_tcp.add(port)
            else:
                occupied_udp.add(port)
            if eng:
                nodes.append({
                    "engine": eng,
                    "protocol": "unknown",
                    "transport": "unknown",
                    "security": "unknown",
                    "l4": l4,
                    "port": port,
                    "listen": listen,
                    "managed_by_panel": bool(found_panels),
                })
    return nodes, sorted(panels), occupied_tcp, occupied_udp


# ---------------------------------------------------------------------------
# L2: Listening sockets (ss -tulnp with /proc/net fallback)
# ---------------------------------------------------------------------------

def _parse_addr_port(raw):
    raw = raw.strip()
    if raw.startswith("["):
        m = re.match(r"^\[([^\]]+)\]:(\d+)$", raw)
        if m:
            return m.group(1), int(m.group(2))
    idx = raw.rfind(":")
    if idx > 0:
        host = raw[:idx].strip("[]")
        port_s = raw[idx + 1:]
        if port_s.isdigit():
            if host == "*":
                host = "0.0.0.0"
            return host, int(port_s)
    return None, None


def _read_proc_net(path, l4):
    ports = set()
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            next(f, None)  # header
            for line in f:
                cols = line.split()
                if len(cols) < 4:
                    continue
                # For TCP, state 0A = LISTEN; for UDP, 07 = CLOSE/UNCONN bound
                state = cols[3].upper()
                if l4 == "tcp" and state != "0A":
                    continue
                local = cols[1]
                if ":" in local:
                    _, port_hex = local.split(":", 1)
                    try:
                        p = int(port_hex, 16)
                        if 1 <= p <= 65535:
                            ports.add(p)
                    except ValueError:
                        pass
    except OSError:
        pass
    return ports


def probe_occupied_ports(fixture=None):
    """Return occupied_ports dict {tcp: [...], udp: [...]} and pid_sockets map."""
    tcp_ports = set()
    udp_ports = set()
    pid_sockets = {}

    if fixture is not None:
        ss_text = fixture.get("ss_output", "")
        if isinstance(ss_text, list):
            ss_text = "\n".join(ss_text)
        extra_occ = fixture.get("occupied_ports") or {}
        tcp_ports.update(int(p) for p in extra_occ.get("tcp", []) if str(p).isdigit())
        udp_ports.update(int(p) for p in extra_occ.get("udp", []) if str(p).isdigit())
    else:
        ss_text = _run_cmd(["ss", "-tulnp"]) if shutil.which("ss") else ""

    if ss_text:
        pid_re = re.compile(r"pid=(\d+)")
        for line in ss_text.splitlines():
            cols = line.split()
            if len(cols) < 5:
                continue
            netid = cols[0].lower()
            if netid.startswith("tcp"):
                l4 = "tcp"
            elif netid.startswith("udp"):
                l4 = "udp"
            else:
                continue
            # ss -tulnp columns: Netid State Recv-Q Send-Q Local_Address:Port Peer_Address:Port [Process]
            local_col = cols[4]
            listen, port = _parse_addr_port(local_col)
            if port is None or not (1 <= port <= 65535):
                continue
            if l4 == "tcp":
                tcp_ports.add(port)
            else:
                udp_ports.add(port)
            for pm in pid_re.finditer(line):
                pid = int(pm.group(1))
                pid_sockets.setdefault(pid, []).append((l4, listen, port))
    elif fixture is None:
        for path, l4 in (
            ("/proc/net/tcp", "tcp"),
            ("/proc/net/tcp6", "tcp"),
            ("/proc/net/udp", "udp"),
            ("/proc/net/udp6", "udp"),
        ):
            found = _read_proc_net(path, l4)
            if l4 == "tcp":
                tcp_ports.update(found)
            else:
                udp_ports.update(found)

    return {"tcp": sorted(tcp_ports), "udp": sorted(udp_ports)}, pid_sockets


# ---------------------------------------------------------------------------
# L3: Whitelist-only config metadata parser (zero credential retention)
# ---------------------------------------------------------------------------

def _strip_json_comments(text):
    """Remove // and /* */ comments outside strings for Xray/sing-box JSONC."""
    out = []
    i = 0
    n = len(text)
    in_str = False
    esc = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _normalize_node(engine, protocol, transport, security, l4, port, listen, managed_by_panel):
    try:
        port_i = int(port)
    except (TypeError, ValueError):
        return None
    if not (1 <= port_i <= 65535):
        return None
    return {
        "engine": str(engine or "unknown"),
        "protocol": str(protocol or "unknown").lower(),
        "transport": str(transport or "tcp").lower(),
        "security": str(security or "none").lower(),
        "l4": str(l4 or "tcp").lower(),
        "port": port_i,
        "listen": str(listen or "0.0.0.0"),
        "managed_by_panel": bool(managed_by_panel),
    }


def _extract_from_json_doc(doc, engine, managed_by_panel):
    """Whitelist-only extraction from Xray/V2Ray/sing-box/ss-rust/trojan JSON."""
    nodes = []
    if not isinstance(doc, dict):
        return nodes

    inbounds = doc.get("inbounds")
    if isinstance(inbounds, list):
        for ib in inbounds:
            if not isinstance(ib, dict):
                continue
            # Xray/V2Ray uses `protocol` + `port`; sing-box uses `type` + `listen_port`.
            proto = ib.get("protocol") or ib.get("type") or "unknown"
            port = ib.get("listen_port") if ib.get("listen_port") is not None else ib.get("port")
            listen = ib.get("listen") or "0.0.0.0"

            # Transport & security (strict whitelist)
            stream = ib.get("streamSettings") if isinstance(ib.get("streamSettings"), dict) else {}
            transport_obj = ib.get("transport") if isinstance(ib.get("transport"), dict) else {}
            tls_obj = ib.get("tls") if isinstance(ib.get("tls"), dict) else {}

            transport = stream.get("network") or transport_obj.get("type")
            if not transport:
                transport = "udp" if str(proto).lower() in ("hysteria2", "hy2", "tuic") else "tcp"

            security = stream.get("security")
            if not security:
                if isinstance(tls_obj.get("reality"), dict) and tls_obj["reality"].get("enabled"):
                    security = "reality"
                elif tls_obj.get("enabled"):
                    security = "tls"
                elif str(proto).lower() in ("hysteria2", "hy2", "tuic"):
                    security = "tls"
                else:
                    security = "none"

            l4 = "udp" if str(proto).lower() in ("hysteria2", "hy2", "tuic", "wireguard") else "tcp"
            if str(transport).lower() in ("quic", "kcp", "udp"):
                l4 = "udp"

            node = _normalize_node(
                engine=engine,
                protocol=proto,
                transport=transport,
                security=security,
                l4=l4,
                port=port,
                listen=listen,
                managed_by_panel=managed_by_panel,
            )
            if node:
                nodes.append(node)
        return nodes

    # Standalone shadowsocks-rust / trojan JSON
    if "server_port" in doc or "local_port" in doc:
        port = doc.get("server_port") or doc.get("local_port")
        listen = doc.get("server") or doc.get("local_addr") or "0.0.0.0"
        proto = "trojan" if engine == "trojan" else "shadowsocks"
        sec = "tls" if proto == "trojan" else "none"
        node = _normalize_node(engine, proto, "tcp", sec, "tcp", port, listen, managed_by_panel)
        if node:
            nodes.append(node)
    return nodes


def _extract_from_yaml_text(text, engine, managed_by_panel):
    """Minimal whitelist-only YAML line extractor (hysteria2 / mihomo / clash)."""
    nodes = []
    # Never store full lines; extract only port/listen/tproxy metadata.
    listen_m = re.search(r"(?m)^\s*listen\s*:\s*['\"]?([^'\"#\n]+?)['\"]?\s*(?:#.*)?$", text)
    if listen_m and engine in ("hysteria2", "hysteria"):
        raw_listen = listen_m.group(1).strip()
        if raw_listen.startswith(":"):
            listen, port = "0.0.0.0", raw_listen[1:]
        else:
            listen, port = _parse_addr_port(raw_listen)
        node = _normalize_node("hysteria2", "hysteria2", "quic", "tls", "udp", port, listen, managed_by_panel)
        if node:
            nodes.append(node)
        return nodes

    for key, proto in (
        ("mixed-port", "mixed"),
        ("port", "http"),
        ("socks-port", "socks"),
        ("tproxy-port", "tproxy"),
        ("redir-port", "redir"),
    ):
        m = re.search(rf"(?m)^\s*{re.escape(key)}\s*:\s*(\d+)\s*(?:#.*)?$", text)
        if m:
            node = _normalize_node(
                engine or "mihomo", proto, "tcp", "none", "tcp",
                int(m.group(1)), "0.0.0.0", managed_by_panel
            )
            if node:
                nodes.append(node)
    return nodes


def _extract_from_toml_text(text, engine, managed_by_panel):
    """Whitelist-only TOML extractor."""
    nodes = []
    if tomllib is not None:
        try:
            doc = tomllib.loads(text)
            if isinstance(doc, dict):
                listen_val = doc.get("listen")
                if isinstance(listen_val, str):
                    listen, port = _parse_addr_port(listen_val)
                    node = _normalize_node(engine, engine, "tcp", "none", "tcp", port, listen, managed_by_panel)
                    if node:
                        nodes.append(node)
            return nodes
        except Exception:
            pass
    m = re.search(r'(?m)^\s*listen\s*=\s*"([^"]+)"', text)
    if m:
        listen, port = _parse_addr_port(m.group(1))
        node = _normalize_node(engine, engine, "tcp", "none", "tcp", port, listen, managed_by_panel)
        if node:
            nodes.append(node)
    return nodes


def parse_config_metadata_safe(path, engine, managed_by_panel=False, content_override=None):
    """Read-only whitelist parser. Never reads SQLite DBs; never retains credentials."""
    if not path:
        return []
    low_path = path.lower()
    if low_path.endswith(PANEL_DB_EXTS):
        return []
    if any(p in low_path for p in ("3x-ui", "x-ui", "s-ui", "marzban")):
        managed_by_panel = True

    if content_override is not None:
        text = content_override
    else:
        try:
            if not os.path.isfile(path):
                return []
            # Cap read size to 2MB to stay fast (<2s budget) and safe.
            with open(path, encoding="utf-8", errors="ignore") as f:
                text = f.read(2 * 1024 * 1024)
        except OSError:
            return []

    if low_path.endswith((".yaml", ".yml")):
        return _extract_from_yaml_text(text, engine, managed_by_panel)
    if low_path.endswith(".toml"):
        return _extract_from_toml_text(text, engine, managed_by_panel)

    # Default: try JSON (with JSONC comment stripping), then YAML fallback.
    try:
        doc = json.loads(_strip_json_comments(text))
        return _extract_from_json_doc(doc, engine, managed_by_panel)
    except Exception:
        return _extract_from_yaml_text(text, engine, managed_by_panel)


# ---------------------------------------------------------------------------
# L4: Kernel & Network capabilities
# ---------------------------------------------------------------------------

def _read_first_line(path):
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            return f.readline().strip()
    except OSError:
        return ""


def _read_ram_mb():
    try:
        with open("/proc/meminfo", encoding="utf-8", errors="ignore") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    kb = int(line.split()[1])
                    return max(1, kb // 1024)
    except (OSError, ValueError, IndexError):
        pass
    return 0


def probe_kernel_and_network(fixture=None):
    """Detect kernel/BBR/fq/RAM, network stack, virtualization, and host_role."""
    if fixture is not None and isinstance(fixture.get("host_info"), dict):
        hi = fixture["host_info"]
        kernel = str(hi.get("kernel", "6.1.0"))
        virt = str(hi.get("virt", "kvm"))
        can_sysctl = bool(hi.get("can_sysctl", True))
        has_bbr = bool(hi.get("has_bbr", True))
        has_fq = bool(hi.get("has_fq", True))
        ram_mb = int(hi.get("ram_mb", 1024))
        ipv4 = bool(hi.get("ipv4", True))
        ipv6 = bool(hi.get("ipv6", False))
        mtu = int(hi.get("mtu", 1500))
        is_openwrt = bool(hi.get("is_openwrt", False))
        has_tproxy_or_tun = bool(hi.get("has_tproxy_or_tun", False))
        rfc1918_only = bool(hi.get("rfc1918_only", False))
        explicit_role = hi.get("host_role")
        has_warp = bool(hi.get("has_warp", False))
    else:
        kernel = platform.release()
        if os.path.exists("/.dockerenv") or os.path.exists("/run/.containerenv"):
            virt = "container"
        elif os.path.exists("/proc/user_beancounters"):
            virt = "openvz"
        elif shutil.which("systemd-detect-virt"):
            virt = _run_cmd(["systemd-detect-virt"]).strip() or "none"
        else:
            virt = "none"

        is_root = (os.geteuid() == 0) if hasattr(os, "geteuid") else False
        can_sysctl = (
            is_root
            and virt not in ("openvz", "container", "docker", "podman")
            and os.access("/proc/sys/net/ipv4/tcp_congestion_control", os.W_OK)
        )
        avail_cc = _read_first_line("/proc/sys/net/ipv4/tcp_available_congestion_control")
        has_bbr = "bbr" in avail_cc.split()
        default_qdisc = _read_first_line("/proc/sys/net/core/default_qdisc")
        has_fq = default_qdisc == "fq" or os.path.exists("/sys/module/sch_fq")
        ram_mb = _read_ram_mb()

        ipv4 = False
        ipv6 = False
        mtu = 1500
        has_tproxy_or_tun = False
        rfc1918_only = False
        is_openwrt = os.path.exists("/etc/openwrt_release")

        if shutil.which("ip"):
            addr_out = _run_cmd(["ip", "-o", "addr", "show"])
            v4_addrs = re.findall(r"inet\s+(\d+\.\d+\.\d+\.\d+)/", addr_out)
            v6_addrs = re.findall(r"inet6\s+([0-9a-fA-F:]+)/", addr_out)
            non_lo_v4 = [a for a in v4_addrs if not a.startswith("127.")]
            non_lo_v6 = [a for a in v6_addrs if a != "::1" and not a.lower().startswith("fe80:")]
            ipv4 = bool(non_lo_v4)
            ipv6 = bool(non_lo_v6)
            if non_lo_v4:
                def _is_priv(ip):
                    p = [int(x) for x in ip.split(".")]
                    return p[0] == 10 or (p[0] == 172 and 16 <= p[1] <= 31) or (p[0] == 192 and p[1] == 168)
                rfc1918_only = all(_is_priv(a) for a in non_lo_v4)
            if re.search(r"\b(tun\d+|utun\d+|sing-tun|mihomo|Meta|clash)\b", addr_out):
                has_tproxy_or_tun = True
            link_out = _run_cmd(["ip", "-o", "link", "show"])
            mtu_m = re.search(r"mtu\s+(\d+)", link_out)
            if mtu_m:
                mtu = int(mtu_m.group(1))
        explicit_role = None
        has_warp = bool(
            os.path.exists("/sys/class/net/warp")
            or os.path.exists("/sys/class/net/wgcf")
            or shutil.which("warp-cli")
            or shutil.which("wireproxy")
        )

    if explicit_role in ("vps", "router", "restricted_container"):
        host_role = explicit_role
    elif is_openwrt or (has_tproxy_or_tun and rfc1918_only):
        host_role = "router"
    elif not can_sysctl and virt in ("openvz", "lxc", "container", "docker", "podman"):
        host_role = "restricted_container"
    else:
        host_role = "vps"

    return host_role, {
        "kernel": kernel,
        "virt": virt,
        "can_sysctl": can_sysctl,
        "has_bbr": has_bbr,
        "has_fq": has_fq,
        "ram_mb": ram_mb,
    }, {
        "ipv4": ipv4,
        "ipv6": ipv6,
        "mtu": mtu,
        "is_openwrt": is_openwrt,
        "has_tproxy_or_tun": has_tproxy_or_tun,
        "has_warp": has_warp,
    }


# ---------------------------------------------------------------------------
# Sanitization & Top-level detector
# ---------------------------------------------------------------------------

def _is_sensitive_key(k):
    low = str(k).lower()
    return any(tok in low for tok in SENSITIVE_KEY_TOKENS)


def sanitize_profile(obj):
    """Defense-in-depth: recursively strip any sensitive keys before emission."""
    if isinstance(obj, dict):
        return {
            k: sanitize_profile(v)
            for k, v in obj.items()
            if not _is_sensitive_key(k)
        }
    if isinstance(obj, list):
        return [sanitize_profile(v) for v in obj]
    return obj


def detect_environment(fixture=None):
    """Run all 4 read-only detection layers and return sanitized EnvironmentProfile."""
    procs, proc_panels = probe_processes(fixture)
    unit_engines, unit_panels = probe_systemd_units(fixture)
    docker_nodes, docker_panels, docker_tcp, docker_udp = probe_docker_ports(fixture)
    occupied_ports, pid_sockets = probe_occupied_ports(fixture)
    host_role, kernel_caps, network_caps = probe_kernel_and_network(fixture)

    panels = sorted(set(proc_panels) | set(unit_panels) | set(docker_panels))
    has_panel = bool(panels)

    # Merge Docker-mapped ports into occupied_ports
    occ_tcp = set(occupied_ports["tcp"]) | docker_tcp
    occ_udp = set(occupied_ports["udp"]) | docker_udp

    detected_nodes = []
    seen_keys = set()

    def _add_node(node):
        if not isinstance(node, dict):
            return
        clean = {k: node[k] for k in NODE_ALLOWED_FIELDS if k in node}
        key = (clean.get("engine"), clean.get("l4"), clean.get("port"), clean.get("protocol"))
        if key in seen_keys:
            return
        seen_keys.add(key)
        detected_nodes.append(clean)
        if clean.get("l4") == "udp":
            occ_udp.add(clean["port"])
        else:
            occ_tcp.add(clean["port"])

    fixture_configs = (fixture.get("config_files") or {}) if fixture is not None else {}

    for p in procs:
        eng = p["engine"]
        pid = p.get("pid")
        parsed_any = False
        for cp in p.get("config_paths", []):
            override = fixture_configs.get(cp) if fixture is not None else None
            # Only read real filesystem if not in fixture mode, or if fixture provides content/real file.
            if fixture is not None and override is None and not os.path.isfile(cp):
                continue
            nodes = parse_config_metadata_safe(
                cp, eng, managed_by_panel=has_panel, content_override=override
            )
            for n in nodes:
                _add_node(n)
                parsed_any = True
        if not parsed_any and pid in pid_sockets:
            for l4, listen, port in pid_sockets[pid]:
                proto = "hysteria2" if eng == "hysteria2" else "unknown"
                sec = "tls" if eng in ("hysteria2", "trojan") else "unknown"
                n = _normalize_node(eng, proto, l4, sec, l4, port, listen, has_panel)
                if n:
                    _add_node(n)

    for dn in docker_nodes:
        _add_node(dn)

    # If a router/mihomo tproxy/redir node was detected on a non-public host, mark router signal
    if any(n.get("protocol") in ("tproxy", "redir") for n in detected_nodes):
        network_caps["has_tproxy_or_tun"] = True

    profile = {
        "schema_version": "3.1",
        "host_role": host_role,
        "kernel_caps": kernel_caps,
        "network_caps": network_caps,
        "panels": panels,
        "detected_nodes": detected_nodes,
        "occupied_ports": {
            "tcp": sorted(occ_tcp),
            "udp": sorted(occ_udp),
        },
    }
    return sanitize_profile(profile)


def format_summary(profile):
    """Render a concise, human-readable, zero-credential environment summary."""
    kc = profile.get("kernel_caps", {})
    nc = profile.get("network_caps", {})
    panels = profile.get("panels", [])
    nodes = profile.get("detected_nodes", [])
    occ = profile.get("occupied_ports", {})

    lines = [
        "── WindRush v3.1 只读环境探测（零凭据读取） ──",
        f"  主机角色  : {profile.get('host_role', 'vps')}",
        f"  内核能力  : {kc.get('kernel', '?')} | virt={kc.get('virt', '?')} | "
        f"sysctl={kc.get('can_sysctl')} | BBR={kc.get('has_bbr')} | fq={kc.get('has_fq')} | RAM={kc.get('ram_mb', 0)}MB",
        f"  网络栈    : IPv4={nc.get('ipv4')} IPv6={nc.get('ipv6')} MTU={nc.get('mtu', 1500)} "
        f"OpenWrt={nc.get('is_openwrt', False)} WARP={nc.get('has_warp', False)}",
        f"  已有面板  : {', '.join(panels) if panels else '无'}",
    ]
    if nodes:
        lines.append(f"  已有节点  : 发现 {len(nodes)} 个（只读元信息，绝不读取/修改原配置）")
        for n in nodes:
            panel_tag = " [面板托管]" if n.get("managed_by_panel") else ""
            lines.append(
                f"    - {n['engine']} | {n['protocol']} ({n['transport']}/{n['security']}) "
                f"| {n['l4']}/{n['port']} @ {n['listen']}{panel_tag}"
            )
    else:
        lines.append("  已有节点  : 无（干净主机）")
    tcp_s = ",".join(str(p) for p in occ.get("tcp", [])[:20]) or "无"
    udp_s = ",".join(str(p) for p in occ.get("udp", [])[:20]) or "无"
    lines.append(f"  占用端口  : TCP=[{tcp_s}] UDP=[{udp_s}]")
    lines.append("────────────────────────────────────────────")
    return "\n".join(lines)


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="WindRush v3.1 read-only environment & existing-node detector (zero credential leakage)"
    )
    ap.add_argument("--json", action="store_true", dest="as_json", help="output sanitized JSON profile")
    ap.add_argument("--detect-only", action="store_true", help="read-only inspection mode (always read-only)")
    ap.add_argument("--fixture", metavar="FILE", help="load mock system state from JSON fixture file")
    args = ap.parse_args(argv)

    fixture = None
    if args.fixture:
        with open(args.fixture, encoding="utf-8") as f:
            fixture = json.load(f)

    profile = detect_environment(fixture=fixture)
    if args.as_json:
        print(json.dumps(profile, ensure_ascii=False, indent=2))
    else:
        print(format_summary(profile))
    return 0


if __name__ == "__main__":
    sys.exit(main())
