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

wr_build_singbox() {
  WR_OUT_CFG="$1" WR_OUT_CREDS="$2" WR_OUT_NODES="$3" python3 - <<'PYEOF'
import base64, ipaddress, json, os, re, secrets, sys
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
remote_mux = (os.environ.get("REMOTE_MUX", "on") or "on") != "off"
urltest_url = os.environ.get("URLTEST_URL", "") or "http://www.gstatic.com/generate_204"
keep_local = os.environ.get("KEEP_LOCAL_DIRECT", "0") == "1"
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
old_file = os.environ.get("OLD_CREDS_FILE", "")
if old_file and os.path.isfile(old_file):
    for line in open(old_file, encoding="utf-8"):
        line = line.strip()
        if line.startswith("port=") and " password=" in line:
            p, pw = line[5:].split(" password=", 1)
            old[int(p)] = pw

def gen_pw():
    return base64.b64encode(secrets.token_bytes(16)).decode()

inbounds, nodes, cred_lines = [], [], []
for i in range(count):
    port = base + i
    pw = old.get(port) or gen_pw()
    cred_lines.append(f"port={port} password={pw}")
    inbounds.append({
        "type": "shadowsocks", "tag": f"windrush-{port}", "listen": "::",
        "listen_port": port, "method": "2022-blake3-aes-128-gcm",
        "password": pw, "multiplex": {"enabled": True},
    })
    pub = int(public_port) + i if public_port else port
    name = "⚡ 风驰落地" if i == 0 else f"⚡ 风驰出口{i + 1}"
    nodes.append({"name": name, "port": pub, "method": "2022-blake3-aes-128-gcm", "password": pw})

outbounds = [{"type": "direct", "tag": "direct"}]
rules = []

if not remotes:
    # v1.1 path, unchanged: relay loopback outbounds + first entry direct.
    for i in range(count):
        port = base + i
        if mode == "relay" and i >= 1:
            target = target_base + i
            if target_proto == "socks":
                ob = {"type": "socks", "tag": f"loop-{port}", "server": "127.0.0.1",
                      "server_port": target, "version": "5"}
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
                                   "max_connections": 4, "min_streams": 4}
        else:
            ob = {"type": "socks", "tag": r["tag"], "server": r["host"],
                  "server_port": r["port"], "version": "5"}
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
        final = aggregate["tag"]
    else:
        final = tags[0]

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
    if keep_local:
        # first entry stays a local-direct node; the rest chain to remotes.
        rules.append({"inbound": f"windrush-{base}", "outbound": "direct"})
        if count == 1 and strategy == "urltest":
            print("[WARN] --keep-local-direct with a single entry: that entry stays "
                  "local-direct; add --count 2+ for a chained entry", file=sys.stderr)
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

meta = {"schema_version": "1.2", "version": version, "mode": mode, "host": public_host,
        "probe_port": probe_port, "probe_path": probe_path, "udp": udp, "nodes": nodes,
        "chain": chain, "endpoints": endpoints}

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
