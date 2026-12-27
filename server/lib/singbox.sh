#!/usr/bin/env bash
# WindRush L2: generate sing-box.json + credentials.txt + nodes.json via python3 (safe JSON escaping).
# Inputs via environment: MODE BASE_PORT COUNT TARGET_BASE TARGET_PROTO TARGET_METHOD
#   TARGET_PASSWORD TARGET_USER PUBLIC_HOST PUBLIC_PORT PROBE_PORT PROBE_PATH NO_UDP VERSION
#   OLD_CREDS_FILE (optional, reuse passwords) ; args: <sing-box.json> <credentials.txt> <nodes.json>

wr_build_singbox() {
  WR_OUT_CFG="$1" WR_OUT_CREDS="$2" WR_OUT_NODES="$3" python3 - <<'PYEOF'
import base64, json, os, secrets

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

inbounds, outbounds, rules, nodes, cred_lines = [], [{"type": "direct", "tag": "direct"}], [], [], []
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

cfg = {"log": {"level": "warn"}, "inbounds": inbounds, "outbounds": outbounds,
       "route": {"rules": rules, "final": "direct"}}
meta = {"version": version, "mode": mode, "host": public_host,
        "probe_port": probe_port, "probe_path": probe_path, "udp": udp, "nodes": nodes}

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
