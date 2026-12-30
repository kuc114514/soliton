#!/usr/bin/env bash
# WindRush L2: generate sing-box.json + credentials.txt + nodes.json via python3 (safe JSON escaping).
# Inputs via environment: MODE BASE_PORT COUNT TARGET_BASE TARGET_PROTO TARGET_METHOD
#   TARGET_PASSWORD TARGET_USER PUBLIC_HOST PUBLIC_PORT PROBE_PORT PROBE_PATH NO_UDP VERSION
#   OLD_CREDS_FILE (optional, reuse passwords) ; args: <sing-box.json> <credentials.txt> <nodes.json>
# v1.2 remote chain (optional): REMOTE_TARGETS (newline-separated URIs) and/or
#   REMOTE_TARGETS_FILE (one URI per line, '#' comments), OUTBOUND_STRATEGY=urltest|selector,
#   REMOTE_MUX=on|off, URLTEST_URL, KEEP_LOCAL_DIRECT=0|1.
#   URI forms: ss2022://<method>:<password>@<host>:<port>[#<tag>]
#              socks5://[<user>:<pass>@]<host>:<port>[#<tag>]   (IPv6 host in [brackets])
#              <host>:<port>:ss2022:<password>  (IPv4 shorthand, default aes-128 method)
# No remote targets => generated config is semantically identical to v1.1.
# v1.3 multi-protocol (optional): PROTOCOLS=ss2022,reality,hy2 (default ss2022,
#   backward compatible), REALITY_PORT (default 443/tcp), REALITY_SNI (default
#   www.microsoft.com, a candidate dest - replaceable), HY2_PORT (default
#   443/udp), TLS_CERT/TLS_KEY (existing cert for hy2; else openssl self-signed
#   next to the config + SHA256 pin printed). Reality keypair: sing-box binary
#   first, then python cryptography, then openssl X25519; none available =>
#   hard error, except dry-run which uses clearly-labelled placeholder keys.
# v2.0 speed tuning (optional, all default off/on = v1.3 behavior):
#   HY2_UP_MBPS/HY2_DOWN_MBPS brutal bandwidth from the CLIENT's perspective
#   (server inbound swaps them); HY2_PORT_HOP=START-END (client ports range +
#   hy2-port-hop.sh REDIRECT script written next to the config, apply/rollback);
#   SRS_ROUTING=on|off (default off), CLIENT_MUX=auto|on|off (default auto) recorded
#   in nodes.json for gen_clients.py / windrush share.

wr_build_singbox() {
  WR_OUT_CFG="$1" WR_OUT_CREDS="$2" WR_OUT_NODES="$3" python3 - <<'PYEOF'
import base64, hashlib, ipaddress, json, os, re, secrets, shutil, subprocess, sys, uuid
from urllib.parse import unquote

def fail(msg):
    print(f"[ERR] {msg}", file=sys.stderr)
    sys.exit(1)

mode = os.environ.get("MODE", "relay")
base = int(os.environ.get("BASE_PORT", "9080"))
count = int(os.environ.get("COUNT", "8"))
target_base = int(os.environ.get("TARGET_BASE", "8080"))
target_proto = os.environ.get("TARGET_PROTO", "ss")
target_method = os.environ.get("TARGET_METHOD", "aes-256-gcm")
target_password = os.environ.get("TARGET_PASSWORD", "") or "CHANGE_ME_TARGET_PASSWORD"
target_user = os.environ.get("TARGET_USER", "")
public_host = os.environ.get("PUBLIC_HOST", "") or "__VPS_IP__"
public_port = os.environ.get("PUBLIC_PORT", "")
probe_port = int(os.environ.get("PROBE_PORT", "0") or 0)
probe_path = os.environ.get("PROBE_PATH", "/generate_204")
udp = os.environ.get("NO_UDP", "0") != "1"
version = os.environ.get("VERSION", "dev")
strategy = os.environ.get("OUTBOUND_STRATEGY", "urltest") or "urltest"
remote_mux = (os.environ.get("REMOTE_MUX", "off") or "off").strip().lower() == "on"
urltest_url = os.environ.get("URLTEST_URL", "") or "http://www.gstatic.com/generate_204"
keep_local = os.environ.get("KEEP_LOCAL_DIRECT", "0") == "1"
dry_run = os.environ.get("DRY_RUN", "0") == "1"
# v1.3 protocols
protocols_raw = (os.environ.get("PROTOCOLS", "") or "ss2022").strip().lower()
protocols = []
for _p in protocols_raw.split(","):
    _p = _p.strip()
    if _p in ("hysteria2", "hy2"):
        _p = "hy2"
    if _p and _p not in protocols:
        protocols.append(_p)
for _p in protocols:
    if _p not in ("ss2022", "reality", "hy2"):
        fail(f"bad --protocols entry: {_p} (choose from ss2022,reality,hy2)")
if not protocols:
    fail("--protocols must name at least one of ss2022,reality,hy2")
if mode == "kernel-only" and protocols != ["ss2022"]:
    fail("--protocols reality/hy2 needs relay/direct mode (kernel-only has no sing-box)")
def _port_env(name, default):
    raw = os.environ.get(name, "") or str(default)
    try:
        v = int(raw)
    except ValueError:
        fail(f"bad {name}: not a number")
    if not 1 <= v <= 65535:
        fail(f"bad {name}: port out of range")
    return v
reality_port = _port_env("REALITY_PORT", 443)
hy2_port = _port_env("HY2_PORT", 443)
reality_sni = (os.environ.get("REALITY_SNI", "") or "www.microsoft.com").strip()
if not re.match(r"^(?=.{1,253}$)[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$", reality_sni):
    fail(f"bad --reality-sni: {reality_sni} (expected a domain like www.microsoft.com)")
def _mbps_env(name):
    raw = (os.environ.get(name, "") or "").strip()
    if not raw:
        return None
    try:
        v = int(raw)
    except ValueError:
        fail(f"bad {name}: expected a positive integer Mbps")
    if not 1 <= v <= 100000:
        fail(f"bad {name}: Mbps out of range (1-100000)")
    return v
hy2_up_mbps = _mbps_env("HY2_UP_MBPS")      # client uplink (brutal)
hy2_down_mbps = _mbps_env("HY2_DOWN_MBPS")  # client downlink (brutal)
hy2_port_hop = (os.environ.get("HY2_PORT_HOP", "") or "").strip() or None
hop_range = None
if hy2_port_hop:
    m = re.match(r"^(\d+)-(\d+)$", hy2_port_hop)
    if not m:
        fail("bad --hy2-port-hop: expected START-END like 20000-30000")
    hop_range = (int(m.group(1)), int(m.group(2)))
    if not (1 <= hop_range[0] < hop_range[1] <= 65535):
        fail("bad --hy2-port-hop: need 1 <= START < END <= 65535")
    if hop_range[1] - hop_range[0] > 10000:
        fail("bad --hy2-port-hop: range too wide (max 10000 ports)")
srs_routing = (os.environ.get("SRS_ROUTING", "off") or "off").strip().lower()
if srs_routing not in ("on", "off"):
    fail("bad --srs-routing: on|off")
client_mux = (os.environ.get("CLIENT_MUX", "auto") or "auto").strip().lower()
if client_mux not in ("auto", "on", "off"):
    fail("bad --client-mux: auto|on|off")
tls_cert = os.environ.get("TLS_CERT", "")
tls_key = os.environ.get("TLS_KEY", "")
if bool(tls_cert) != bool(tls_key):
    fail("--tls-cert and --tls-key must be given together")
if tls_cert and "hy2" not in protocols:
    print("[WARN] --tls-cert/--tls-key given but hy2 not in --protocols; ignoring", file=sys.stderr)
for _label, _path in (("--tls-cert", tls_cert), ("--tls-key", tls_key)):
    if _path and "hy2" in protocols and not os.path.isfile(_path):
        fail(f"{_label} not found: {_path}")
# port conflict detection, per transport (reality tcp/443 + hy2 udp/443 coexist)
if count < 1 or base < 1 or base + count - 1 > 65535:
    fail("bad --port/--count: ss2022 port range out of bounds")
_tcp, _udp = {}, {}
def _claim(table, proto, port, owner):
    if port in table:
        fail(f"port conflict: {proto}/{port} wanted by both {table[port]} and {owner}; "
             "change --port/--reality-port/--hy2-port/--probe-port")
    table[port] = owner
if "ss2022" in protocols:
    for _i in range(count):
        _claim(_tcp, "tcp", base + _i, "ss2022")
        _claim(_udp, "udp", base + _i, "ss2022")
if "reality" in protocols:
    _claim(_tcp, "tcp", reality_port, "reality")
if "hy2" in protocols:
    _claim(_udp, "udp", hy2_port, "hysteria2")
if probe_port:
    _claim(_tcp, "tcp", probe_port, "204 probe")
if hop_range and "ss2022" in protocols:
    _ss_udp = range(base, base + count)
    if hop_range[0] <= _ss_udp.stop - 1 and hop_range[1] >= _ss_udp.start:
        fail("bad --hy2-port-hop: range overlaps the ss2022 UDP port range "
             f"({base}-{base + count - 1}); REDIRECT would steal ss2022 UDP traffic")
if (hy2_up_mbps or hy2_down_mbps or hy2_port_hop) and "hy2" not in protocols:
    print("[WARN] --hy2-up-mbps/--hy2-down-mbps/--hy2-port-hop given but hy2 not in "
          "--protocols; ignoring", file=sys.stderr)
    hy2_up_mbps = hy2_down_mbps = hy2_port_hop = hop_range = None
if strategy not in ("urltest", "selector"):
    fail(f"bad --outbound-strategy: {strategy} (urltest|selector)")

# ---- v1.2: parse remote chain targets -------------------------------------
RESERVED_TAGS = {"direct", "block", "remote-auto", "remote-select"}
TAG_RE = re.compile(r"^[a-zA-Z0-9_-]{1,32}$")
SS2022_METHODS = {
    "2022-blake3-aes-128-gcm",
    "2022-blake3-aes-256-gcm",
    "2022-blake3-chacha20-poly1305",
}

def split_host_port(authority, desc):
    """authority = host:port or [ipv6]:port -> (host, port)"""
    if authority.startswith("["):
        end = authority.find("]")
        if end < 0 or authority[end + 1:end + 2] != ":":
            fail(f"bad remote target ({desc}): IPv6 host must be [addr]:port")
        host, port_s = authority[1:end], authority[end + 2:]
    else:
        if authority.count(":") != 1:
            fail(f"bad remote target ({desc}): expected host:port "
                 "(IPv6 must use [addr]:port URI form)")
        host, port_s = authority.split(":", 1)
    host = unquote(host).strip()
    if not host:
        fail(f"bad remote target ({desc}): empty host")
    try:
        port = int(port_s)
    except ValueError:
        fail(f"bad remote target ({desc}): port not a number")
    if not 1 <= port <= 65535:
        fail(f"bad remote target ({desc}): port out of range")
    return host, port

def parse_remote(raw, index):
    """Parse one remote URI. Never echoes the password in errors."""
    uri = raw.strip()
    desc = f"remote target #{index + 1}"
    tag = None
    if "#" in uri:
        uri, tag = uri.rsplit("#", 1)
        tag = unquote(tag).strip() or None
    if tag is not None:
        if not TAG_RE.match(tag):
            fail(f"bad remote target ({desc}): tag must match [a-zA-Z0-9_-]{{1,32}}")
        if tag in RESERVED_TAGS:
            fail(f"bad remote target ({desc}): tag '{tag}' is reserved")
    if "://" not in uri:
        # shorthand host:port:ss2022:password (IPv4/hostname only)
        parts = uri.split(":", 3)
        if len(parts) == 4 and parts[2] == "ss2022" and parts[3]:
            host, port = split_host_port(f"{parts[0]}:{parts[1]}", desc)
            return {"kind": "ss2022", "method": "2022-blake3-aes-128-gcm",
                    "password": parts[3], "host": host, "port": port, "tag": tag}
        fail(f"bad remote target ({desc}): use ss2022://method:password@host:port "
             "or socks5://[user:pass@]host:port")
    scheme, rest = uri.split("://", 1)
    scheme = scheme.lower()
    if scheme not in ("ss2022", "socks5"):
        fail(f"bad remote target ({desc}): scheme must be ss2022:// or socks5://")
    if "@" in rest:
        userinfo, authority = rest.rsplit("@", 1)
    else:
        userinfo, authority = "", rest
    host, port = split_host_port(authority, desc)
    if scheme == "ss2022":
        if ":" not in userinfo:
            fail(f"bad remote target ({desc}): ss2022 needs method:password@")
        method, password = userinfo.split(":", 1)
        method, password = unquote(method), unquote(password)
        if method not in SS2022_METHODS:
            fail(f"bad remote target ({desc}): unknown ss2022 method '{method}' "
                 f"(choose from {', '.join(sorted(SS2022_METHODS))})")
        if not password:
            fail(f"bad remote target ({desc}): empty ss2022 password")
        return {"kind": "ss2022", "method": method, "password": password,
                "host": host, "port": port, "tag": tag}
    user = pw = ""
    if userinfo:
        if ":" in userinfo:
            user, pw = userinfo.split(":", 1)
        else:
            user = userinfo
        user, pw = unquote(user), unquote(pw)
    return {"kind": "socks5", "username": user, "password": pw,
            "host": host, "port": port, "tag": tag}

remote_lines = []
for line in os.environ.get("REMOTE_TARGETS", "").splitlines():
    line = line.strip()
    if line and not line.startswith("#"):
        remote_lines.append(line)
targets_file = os.environ.get("REMOTE_TARGETS_FILE", "")
if targets_file:
    if not os.path.isfile(targets_file):
        fail(f"--remote-targets-file not found: {targets_file}")
    with open(targets_file, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#"):
                remote_lines.append(line)

remotes = [parse_remote(u, i) for i, u in enumerate(remote_lines)]
used_tags = set()
for i, r in enumerate(remotes):
    if not r["tag"]:
        n = i + 1
        while f"remote-{n}" in used_tags:
            n += 1
        r["tag"] = f"remote-{n}"
    if r["tag"] in used_tags:
        fail(f"duplicate remote tag: {r['tag']}")
    used_tags.add(r["tag"])
if remotes and mode == "kernel-only":
    fail("--remote-target needs relay/direct mode (kernel-only has no sing-box)")

# ---- inbound entries (v1.1 semantics) --------------------------------------
old = {}
old_kv = {}
old_file = os.environ.get("OLD_CREDS_FILE", "")
if old_file and os.path.isfile(old_file):
    for line in open(old_file, encoding="utf-8"):
        line = line.strip()
        if line.startswith("port=") and " password=" in line:
            p, pw = line[5:].split(" password=", 1)
            old[int(p)] = pw
        elif "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            old_kv[k.strip()] = v.strip()

def gen_pw():
    return base64.b64encode(secrets.token_bytes(16)).decode()

inbounds, nodes, cred_lines = [], [], []
for i in range(count if "ss2022" in protocols else 0):
    port = base + i
    pw = old.get(port) or gen_pw()
    cred_lines.append(f"port={port} password={pw}")
    inbounds.append({
        "type": "shadowsocks", "tag": f"windrush-{port}", "listen": "::",
        "listen_port": port, "method": "2022-blake3-aes-128-gcm",
        "password": pw, "multiplex": {"enabled": True, "padding": False},
        # QUIC大包经双重封装超MTU: 不开udp_fragment会EMSGSIZE静默丢包(YouTube卡飞根因链, 2026-12-29)
        "udp_fragment": True,
    })
    pub = int(public_port) + i if public_port else port
    name = "⚡ 风驰落地" if i == 0 else f"⚡ 风驰出口{i + 1}"
    nodes.append({"name": name, "port": pub, "method": "2022-blake3-aes-128-gcm", "password": pw})

# ---- v1.3: reality / hysteria2 inbounds ------------------------------------
def b64url(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")

def reality_keypair():
    """(private, public, placeholder). sing-box > cryptography > openssl."""
    if os.environ.get("WR_MOCK_NO_KEYGEN") != "1":
        binary = (os.environ.get("WINDRUSH_SINGBOX_BIN") or os.environ.get("WR_SINGBOX_BIN")
                  or shutil.which("sing-box"))
        if binary and os.path.isfile(binary):
            try:
                out = subprocess.run([binary, "generate", "reality-keypair"],
                                     capture_output=True, text=True, timeout=15).stdout
                priv = pub = None
                for line in out.splitlines():
                    if line.startswith("PrivateKey:"):
                        priv = line.split(":", 1)[1].strip()
                    elif line.startswith("PublicKey:"):
                        pub = line.split(":", 1)[1].strip()
                if priv and pub:
                    return priv, pub, False
            except Exception:
                pass
        try:
            from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
            from cryptography.hazmat.primitives import serialization
            key = X25519PrivateKey.generate()
            priv = key.private_bytes(serialization.Encoding.Raw,
                                     serialization.PrivateFormat.Raw,
                                     serialization.NoEncryption())
            pub = key.public_key().public_bytes(serialization.Encoding.Raw,
                                                serialization.PublicFormat.Raw)
            return b64url(priv), b64url(pub), False
        except ImportError:
            pass
        openssl = shutil.which("openssl") if os.environ.get("WR_MOCK_NO_OPENSSL") != "1" else None
        if openssl:
            try:
                pem = subprocess.run([openssl, "genpkey", "-algorithm", "X25519"],
                                     capture_output=True, timeout=15, check=True).stdout
                der = base64.b64decode(b"".join(
                    ln for ln in pem.splitlines() if ln and not ln.startswith(b"-----")))
                priv = der[-32:]  # PKCS8 tail is the raw X25519 private key
                spki = subprocess.run([openssl, "pkey", "-pubout", "-outform", "DER"],
                                      input=pem, capture_output=True, timeout=15, check=True).stdout
                pub = spki[-32:]  # SPKI tail is the raw X25519 public key
                if len(priv) == 32 and len(pub) == 32:
                    return b64url(priv), b64url(pub), False
            except Exception:
                pass
    if dry_run:
        print("[WARN] no sing-box binary / cryptography / openssl to generate a Reality "
              "keypair: dry-run uses PLACEHOLDER keys (marked in nodes.json); "
              "a real install will refuse until one is available", file=sys.stderr)
        return b64url(b"\x00" * 32), b64url(b"\x00" * 32), True
    fail("cannot generate Reality X25519 keypair: need the sing-box binary "
         "(normally installed by install.sh), python3-cryptography, or openssl; "
         "install one and retry (no placeholder keys are ever used for a real install)")

def cert_pin(cert_path):
    """SHA256 of the cert DER, hex - the pin clients verify against."""
    try:
        data = open(cert_path, "rb").read()
        body = b"".join(ln.strip() for ln in data.splitlines()
                        if ln.strip() and not ln.startswith(b"-----"))
        der = base64.b64decode(body)
    except Exception:
        return None
    return hashlib.sha256(der).hexdigest()

PORT_HOP_SCRIPT = """#!/usr/bin/env bash
# WindRush Hysteria2 port hopping: UDP {start}-{end} -> {port} (REDIRECT).
# Usage: sudo bash hy2-port-hop.sh apply|rollback
# Rules are NOT persistent across reboot; re-run apply after boot
# (or hook it into your own boot scripts). Rollback removes exactly
# the rules apply added.
set -u
START={start}; END={end}; PORT={port}
if [ "$(id -u)" != "0" ]; then echo "[ERR] need root to change firewall rules" >&2; exit 1; fi
case "${{1:-apply}}" in
  apply)
    if command -v iptables >/dev/null 2>&1; then
      iptables -t nat -C PREROUTING -p udp --dport "$START:$END" -j REDIRECT --to-ports "$PORT" 2>/dev/null || \
        iptables -t nat -A PREROUTING -p udp --dport "$START:$END" -j REDIRECT --to-ports "$PORT"
      if command -v ip6tables >/dev/null 2>&1; then
        ip6tables -t nat -C PREROUTING -p udp --dport "$START:$END" -j REDIRECT --to-ports "$PORT" 2>/dev/null || \
          ip6tables -t nat -A PREROUTING -p udp --dport "$START:$END" -j REDIRECT --to-ports "$PORT"
      fi
      echo "applied: iptables REDIRECT udp $START:$END -> $PORT"
    elif command -v nft >/dev/null 2>&1; then
      nft list table inet windrush >/dev/null 2>&1 || {{
        nft add table inet windrush
        nft add chain inet windrush prerouting '{{ type nat hook prerouting priority -100; }}'
        nft add rule inet windrush prerouting udp dport "$START-$END" redirect to :"$PORT"
      }}
      echo "applied: nftables REDIRECT udp $START-$END -> $PORT"
    else
      echo "[ERR] neither iptables nor nft found; add the REDIRECT rule manually" >&2; exit 1
    fi ;;
  rollback)
    if command -v iptables >/dev/null 2>&1; then
      iptables -t nat -D PREROUTING -p udp --dport "$START:$END" -j REDIRECT --to-ports "$PORT" 2>/dev/null || true
      command -v ip6tables >/dev/null 2>&1 && \
        ip6tables -t nat -D PREROUTING -p udp --dport "$START:$END" -j REDIRECT --to-ports "$PORT" 2>/dev/null || true
    fi
    command -v nft >/dev/null 2>&1 && nft delete table inet windrush 2>/dev/null || true
    echo "rolled back: port-hop REDIRECT udp $START:$END -> $PORT removed" ;;
  *) echo "usage: $0 apply|rollback" >&2; exit 64 ;;
esac
"""

protocols_meta = {"ss2022": {"enabled": "ss2022" in protocols,
                             "count": count if "ss2022" in protocols else 0}}
cfg_dir = os.path.dirname(os.path.abspath(os.environ["WR_OUT_CFG"]))

if "reality" in protocols:
    if old_kv.get("reality_private_key") and old_kv.get("reality_public_key"):
        r_priv, r_pub = old_kv["reality_private_key"], old_kv["reality_public_key"]
        r_placeholder = old_kv.get("reality_placeholder") == "1"
    else:
        r_priv, r_pub, r_placeholder = reality_keypair()
    r_uuid = old_kv.get("reality_uuid") or str(uuid.uuid4())
    r_sid = old_kv.get("reality_short_id") or secrets.token_hex(8)
    inbounds.append({
        "type": "vless", "tag": "windrush-reality", "listen": "::",
        "listen_port": reality_port,
        "users": [{"uuid": r_uuid, "flow": "xtls-rprx-vision"}],
        "tls": {"enabled": True, "server_name": reality_sni,
                "reality": {"enabled": True,
                            "handshake": {"server": reality_sni, "server_port": 443},
                            "private_key": r_priv, "short_id": [r_sid]}},
    })
    cred_lines += [f"reality_uuid={r_uuid}", f"reality_private_key={r_priv}",
                   f"reality_public_key={r_pub}", f"reality_short_id={r_sid}",
                   f"reality_placeholder={'1' if r_placeholder else '0'}"]
    # nodes.json carries client fields only - never the private key.
    protocols_meta["reality"] = {
        "enabled": True, "name": "⚡ 风驰 Reality", "port": reality_port,
        "listen_port": reality_port, "uuid": r_uuid, "public_key": r_pub,
        "short_id": r_sid, "server_name": reality_sni,
        "flow": "xtls-rprx-vision", "fingerprint": "chrome",
        "placeholder": r_placeholder,
    }
    print(f"[reality] tcp/{reality_port} sni={reality_sni} public_key={r_pub}"
          + (" (PLACEHOLDER - dry-run only)" if r_placeholder else ""))

if "hy2" in protocols:
    hy2_pw = old_kv.get("hy2_password") or base64.urlsafe_b64encode(
        secrets.token_bytes(24)).decode().rstrip("=")
    try:
        ipaddress.ip_address(public_host)
        hy2_sni = "windrush.local"
        san = f"DNS:windrush.local,IP:{public_host}"
    except ValueError:
        hy2_sni = public_host if public_host != "__VPS_IP__" else "windrush.local"
        san = f"DNS:{hy2_sni}"
    if tls_cert:
        cert_path, key_path, self_signed = tls_cert, tls_key, False
    else:
        cert_path = os.path.join(cfg_dir, "hy2-cert.pem")
        key_path = os.path.join(cfg_dir, "hy2-key.pem")
        self_signed = True
        reuse = bool(old_file) and os.path.isfile(cert_path) and os.path.isfile(key_path)
        if not reuse and old_file:
            # upgrade: previous self-signed cert sits next to credentials.txt;
            # copy it over so the pin clients already trust stays valid.
            _src_dir = os.path.dirname(os.path.abspath(old_file))
            _src_c = os.path.join(_src_dir, "hy2-cert.pem")
            _src_k = os.path.join(_src_dir, "hy2-key.pem")
            if os.path.isfile(_src_c) and os.path.isfile(_src_k):
                os.makedirs(cfg_dir, exist_ok=True)
                for _src, _dst in ((_src_c, cert_path), (_src_k, key_path)):
                    with open(_src, "rb") as _f:
                        _data = _f.read()
                    with open(_dst, "wb") as _f:
                        _f.write(_data)
                reuse = True
        if not reuse:
            openssl = shutil.which("openssl") if os.environ.get("WR_MOCK_NO_OPENSSL") != "1" else None
            if not openssl:
                fail("hysteria2 needs a TLS certificate: openssl not found to self-sign one; "
                     "install openssl or pass --tls-cert/--tls-key with an existing cert")
            os.makedirs(cfg_dir, exist_ok=True)
            r = subprocess.run(
                [openssl, "req", "-x509", "-newkey", "ec", "-pkeyopt",
                 "ec_paramgen_curve:P-256", "-keyout", key_path, "-out", cert_path,
                 "-days", "3650", "-nodes", "-subj", f"/CN={hy2_sni}",
                 "-addext", f"subjectAltName={san}"],
                capture_output=True, text=True, timeout=30)
            if r.returncode != 0:
                fail("openssl self-signed cert generation failed: "
                     + (r.stderr.strip().splitlines() or ["unknown error"])[-1])
        for _p in (cert_path, key_path):
            os.chmod(_p, 0o600)
    pin = cert_pin(cert_path)
    hy2_inbound = {
        "type": "hysteria2", "tag": "windrush-hy2", "listen": "::",
        "listen_port": hy2_port, "users": [{"password": hy2_pw}],
        "tls": {"enabled": True, "server_name": hy2_sni, "alpn": ["h3"],
                "certificate_path": cert_path, "key_path": key_path},
    }
    # brutal bandwidth is configured from the client's perspective; the
    # server's up is the client's down and vice versa, so swap on inbound.
    if hy2_down_mbps:
        hy2_inbound["up_mbps"] = hy2_down_mbps
    if hy2_up_mbps:
        hy2_inbound["down_mbps"] = hy2_up_mbps
    inbounds.append(hy2_inbound)
    cred_lines += [f"hy2_password={hy2_pw}", f"hy2_cert_sha256={pin or ''}"]
    protocols_meta["hysteria2"] = {
        "enabled": True, "name": "⚡ 风驰 Hysteria2", "port": hy2_port,
        "listen_port": hy2_port, "password": hy2_pw, "server_name": hy2_sni,
        "alpn": ["h3"], "cert_sha256": pin, "self_signed": self_signed,
        "insecure": self_signed,
        "up_mbps": hy2_up_mbps, "down_mbps": hy2_down_mbps,
        "port_hop": hy2_port_hop, "hop_interval": "30s" if hy2_port_hop else None,
    }
    if hy2_up_mbps or hy2_down_mbps:
        print(f"[hy2] brutal bandwidth (client perspective): up={hy2_up_mbps}Mbps "
              f"down={hy2_down_mbps}Mbps - fill 80-90% of real bandwidth, "
              "inflated values slow you down")
    if hy2_port_hop:
        _script = os.path.join(cfg_dir, "hy2-port-hop.sh")
        os.makedirs(cfg_dir, exist_ok=True)
        with open(_script, "w", encoding="utf-8") as _f:
            _f.write(PORT_HOP_SCRIPT.format(start=hop_range[0], end=hop_range[1],
                                            port=hy2_port))
        os.chmod(_script, 0o755)
        print(f"[hy2] port hopping udp/{hy2_port_hop} -> udp/{hy2_port}: "
              f"REDIRECT script {_script} (apply|rollback); "
              "remember to allow the whole UDP range in your firewall/security group")
    print(f"[hy2] udp/{hy2_port} sni={hy2_sni} cert_sha256_pin={pin}"
          + (" (self-signed: clients must skip verify / pin this hash)" if self_signed else ""))

# P0 defense-in-depth at the generator choke point (install also validates):
if mode == "egress" and not remotes:
    fail("--mode egress requires a remote target (--remote-targets-file); refusing silent direct via VPS IP")
if (mode == "relay" and count > 1 and target_proto == "ss" and not remotes
        and target_password in ("", "CHANGE_ME_TARGET_PASSWORD")):
    fail("relay count>1 loopback ss exits need target password (WINDRUSH_TARGET_PASSWORD); refusing placeholder-password exits")

outbounds = [{"type": "direct", "tag": "direct", "connect_timeout": "5s",
              "domain_strategy": "prefer_ipv4"}]  # 防劣质IPv6解析拖慢YouTube子域冷开
rules = []

if not remotes:
    # v1.1 path, unchanged: relay loopback outbounds + first entry direct.
    for i in range(count if "ss2022" in protocols else 0):
        port = base + i
        if mode == "relay" and i >= 1:
            target = target_base + i
            if target_proto == "socks":
                ob = {"type": "socks", "tag": f"loop-{port}", "server": "127.0.0.1",
                      "server_port": target, "version": "5", "connect_timeout": "5s"}
                if target_user: ob["username"] = target_user
                if target_password != "CHANGE_ME_TARGET_PASSWORD": ob["password"] = target_password
            elif target_proto == "http":
                ob = {"type": "http", "tag": f"loop-{port}", "server": "127.0.0.1",
                      "server_port": target}
                if target_user: ob["username"] = target_user
                if target_password != "CHANGE_ME_TARGET_PASSWORD": ob["password"] = target_password
            else:
                ob = {"type": "shadowsocks", "tag": f"loop-{port}", "server": "127.0.0.1",
                      "server_port": target, "method": target_method, "password": target_password}
            outbounds.append(ob)
            rules.append({"inbound": f"windrush-{port}", "outbound": f"loop-{port}"})
    if "ss2022" in protocols:
        rules.append({"inbound": f"windrush-{base}", "outbound": "direct"})
    final = "direct"
    chain = {"enabled": False, "strategy": None, "keep_local_direct": False, "remotes": []}
else:
    # v1.2 chain: inbound traffic -> remote aggregate (replaces loopback).
    remote_obs = []
    for r in remotes:
        if r["kind"] == "ss2022":
            ob = {"type": "shadowsocks", "tag": r["tag"], "server": r["host"],
                  "server_port": r["port"], "method": r["method"], "password": r["password"]}
            if remote_mux:
                ob["multiplex"] = {"enabled": True, "protocol": "h2mux",
                                   "max_connections": 4, "min_streams": 1,
                                   "padding": False}  # never max_streams (peak-negative)
        else:
            ob = {"type": "socks", "tag": r["tag"], "server": r["host"],
                  "server_port": r["port"], "version": "5", "connect_timeout": "5s"}
            if r["username"]: ob["username"] = r["username"]
            if r["password"]: ob["password"] = r["password"]
        remote_obs.append(ob)

    tags = [r["tag"] for r in remotes]
    aggregate = None
    if len(remotes) > 1 or (keep_local and strategy == "selector"):
        members = list(tags)
        if keep_local and strategy == "selector":
            members.append("direct")  # local direct as manual fallback, never in urltest
        if strategy == "urltest":
            aggregate = {"type": "urltest", "tag": "remote-auto", "outbounds": members,
                         "url": urltest_url, "interval": "3m", "tolerance": 50,
                         "interrupt_exist_connections": False}
        else:
            aggregate = {"type": "selector", "tag": "remote-select",
                         "outbounds": members, "default": tags[0]}
        remote_target_tag = aggregate["tag"]
    else:
        remote_target_tag = tags[0]

    egress_mode = (os.environ.get("EGRESS_MODE", "split") or "split").strip().lower()
    if mode == "egress" and egress_mode == "split":
        final = "direct"
    else:
        final = remote_target_tag

    # anti-loop: private ranges and the remotes themselves must go direct,
    # otherwise chain dialing would recurse into the chain.
    rules.append({"ip_is_private": True, "outbound": "direct"})
    cidrs, domains = [], []
    for r in remotes:
        try:
            ip = ipaddress.ip_address(r["host"])
            cidrs.append(f"{ip}/{32 if ip.version == 4 else 128}")
        except ValueError:
            domains.append(r["host"])
    if cidrs:
        rules.append({"ip_cidr": sorted(set(cidrs)), "outbound": "direct"})
    if domains:
        rules.append({"domain": sorted(set(domains)), "outbound": "direct"})
    if keep_local and "ss2022" not in protocols:
        print("[WARN] --keep-local-direct has no ss2022 entry to keep local; "
              "reality/hy2 traffic chains to remotes", file=sys.stderr)
    if keep_local and "ss2022" in protocols:
        # first entry stays a local-direct node; the rest chain to remotes.
        rules.append({"inbound": f"windrush-{base}", "outbound": "direct"})
        if count == 1 and strategy == "urltest":
            print("[WARN] --keep-local-direct with a single entry: that entry stays "
                  "local-direct; add --count 2+ for a chained entry", file=sys.stderr)
    if mode == "egress" and egress_mode == "split":
        # Default residential egress split routing: AI / streaming / risk domains go via
        # residential outbound; all other traffic stays direct to avoid residential bottleneck.
        rules.append({
            "domain_suffix": [
                "openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com",
                "claude.ai", "anthropic.com", "gemini.google.com", "aistudio.google.com",
                "netflix.com", "nflxvideo.net", "disneyplus.com", "hulu.com", "tiktok.com",
            ],
            "outbound": remote_target_tag,
        })
    outbounds = ([aggregate] if aggregate else []) + remote_obs + outbounds
    # chain metadata for nodes.json: whitelist only, NEVER remote passwords.
    chain = {
        "enabled": True,
        "strategy": strategy if aggregate else "single",
        "mux": remote_mux,
        "urltest_url": urltest_url,
        "keep_local_direct": keep_local,
        "final": final,
        "remotes": [{"tag": r["tag"],
                     "type": "shadowsocks" if r["kind"] == "ss2022" else "socks",
                     "server": r["host"], "port": r["port"]} for r in remotes],
    }

cfg = {"log": {"level": "warn"}, "inbounds": inbounds, "outbounds": outbounds,
       "route": {"rules": rules, "final": final}}

def fmt_host(h):
    return f"[{h}]" if (":" in h and not h.startswith("[")) else h

endpoints = []
if probe_port:
    endpoints.append({"name": "probe-204",
                      "target": f"http://{fmt_host(public_host)}:{probe_port}{probe_path}"})
for n in nodes:
    endpoints.append({"name": n["name"],
                      "target": f"tcp://{fmt_host(public_host)}:{n['port']}"})
if "reality" in protocols:
    endpoints.append({"name": protocols_meta["reality"]["name"],
                      "target": f"tcp://{fmt_host(public_host)}:{reality_port}"})
# hy2 is UDP: no honest connect-probe, so it stays out of endpoints[];
# `windrush status` checks its UDP listen socket instead.

meta = {"schema_version": "2.0", "version": version, "mode": mode, "host": public_host,
        "probe_port": probe_port, "probe_path": probe_path, "udp": udp, "nodes": nodes,
        "protocols": protocols_meta, "chain": chain, "endpoints": endpoints,
        "client_mux": client_mux, "srs_routing": srs_routing == "on"}

for path, content in [
    (os.environ["WR_OUT_CFG"], json.dumps(cfg, ensure_ascii=False, indent=2) + "\n"),
    (os.environ["WR_OUT_CREDS"], "\n".join(cred_lines) + "\n"),
    (os.environ["WR_OUT_NODES"], json.dumps(meta, ensure_ascii=False, indent=2) + "\n"),
]:
    with open(path, "w", encoding="utf-8") as f:
        f.write(content)
    os.chmod(path, 0o600)
PYEOF
}
