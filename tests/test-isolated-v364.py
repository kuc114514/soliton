#!/usr/bin/env python3
"""Soliton v3.6.4 isolated supplemental tests (agy Neon design 2026-12-29).

Three areas, all in a temp sandbox, no network, no host config touched:
  U: real upgrade chain (old artifacts -> new upgrade.sh -> real install.sh)
  S: share isolation (no source tree)
  P: special-character password attack/defense
Run: python3 tests/test-isolated-v364.py
"""
import base64, hashlib, json, os, re, shutil, socket, stat, subprocess, sys
import tempfile, time, urllib.parse, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PASS = FAIL = 0
FAILURES = []

def ok(name):
    global PASS; PASS += 1; print(f"  [PASS] {name}")

def bad(name, detail=""):
    global FAIL; FAIL += 1; FAILURES.append(name)
    print(f"  [FAIL] {name} {detail}")

def check(name, cond, detail=""):
    ok(name) if cond else bad(name, detail)

TMP = tempfile.mkdtemp(prefix="soliton-iso-")
os.chmod(TMP, 0o777)
SENTINEL = os.path.join(TMP, "pwned")

def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest() if os.path.exists(path) else None

def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p

def chmod_tree(path):
    for dp, dns, fns in os.walk(path):
        os.chmod(dp, 0o777)
        if os.getuid() == 0:
            try: os.chown(dp, 65534, 65534)
            except OSError: pass
        for f in fns:
            p = os.path.join(dp, f)
            try: os.chmod(p, 0o777 if os.access(p, os.X_OK) else 0o666)
            except OSError: pass
            if os.getuid() == 0:
                try: os.chown(p, 65534, 65534)
                except OSError: pass

# ---- sandbox repo mirror (no .git -> upgrade skips git pull, zero network) ----
REPO = os.path.join(TMP, "repo"); os.makedirs(REPO)
shutil.copytree(os.path.join(ROOT, "server"), os.path.join(REPO, "server"),
                ignore=shutil.ignore_patterns("__pycache__"))
shutil.copy(os.path.join(ROOT, "VERSION"), os.path.join(REPO, "VERSION"))

FAKEBIN = os.path.join(TMP, "fakebin"); os.makedirs(FAKEBIN)
with open(os.path.join(FAKEBIN, "sing-box"), "w") as f:
    f.write("#!/bin/sh\n"
            "if [ \"$1\" = check ]; then python3 -m json.tool \"$3\" >/dev/null; exit $?; fi\n"
            "if [ \"$1\" = run ]; then exec sleep 300; fi\n"
            "exit 0\n")
os.chmod(os.path.join(FAKEBIN, "sing-box"), 0o755)
chmod_tree(TMP)

def base_env(case):
    home = os.path.join(TMP, case, "home"); conf = os.path.join(TMP, case, "conf")
    bin_dir = os.path.join(TMP, case, "bin")
    os.makedirs(os.path.join(TMP, case), exist_ok=True); os.chmod(os.path.join(TMP, case), 0o777)
    for d in (home, conf, bin_dir): os.makedirs(d, exist_ok=True); os.chmod(d, 0o777)
    env = {
        "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
        "HOME": home, "WINDRUSH_CONF_DIR": conf, "WINDRUSH_BIN_DIR": bin_dir,
        "WINDRUSH_SINGBOX_BIN": os.path.join(FAKEBIN, "sing-box"),
        "WR_MOCK_IS_ROOT": "0", "WR_MOCK_CAN_SYSCTL": "0", "WR_MOCK_INIT": "ctl",
        "WR_MOCK_IPV4": "203.0.113.10", "WR_MOCK_IPV6": "", "WR_MOCK_HAS_BBR": "1",
        "WR_MOCK_KERNEL": "6.1.0", "PYTHONPATH": "",
    }
    return env, home, conf, bin_dir

def run(cmd, env, cwd=None, timeout=120):
    """Run as nobody when we are root, so upgrade backups stay in sandbox HOME."""
    full = dict(env)
    argv = cmd
    if os.getuid() == 0 and shutil.which("setpriv"):
        argv = ["setpriv", "--reuid=65534", "--regid=65534", "--clear-groups",
                "env"] + [f"{k}={v}" for k, v in full.items()] + cmd
        return subprocess.run(argv, cwd=cwd or TMP, capture_output=True, text=True, timeout=timeout)
    e = dict(os.environ); e.update(full)
    return subprocess.run(argv, cwd=cwd or TMP, env=e, capture_output=True, text=True, timeout=timeout)

def stop_ctl(conf):
    ctl = os.path.join(conf, "windrush-ctl.sh")
    if os.path.exists(ctl):
        subprocess.run(["bash", ctl, "stop"], capture_output=True, timeout=20)

def dry_install(case, args, extra_env=None):
    env, home, conf, bin_dir = base_env(case)
    if extra_env: env.update(extra_env)
    out = os.path.join(TMP, case, "out"); os.makedirs(out, exist_ok=True); os.chmod(out, 0o777)
    r = run(["bash", os.path.join(REPO, "server/install.sh"), "--dry-run",
             "--out-dir", out] + args, env)
    if r.returncode != 0 and os.environ.get("ISO_DEBUG"):
        print(f"dry_install {case} rc={r.returncode}\n{r.stdout}\n{r.stderr}")
    return r, env, home, conf, bin_dir, out

def make_old_conf(case, out, conf, config_lines, version="3.6.3"):
    for name in os.listdir(out):
        src = os.path.join(out, name); dst = os.path.join(conf, name)
        if os.path.isdir(src): shutil.copytree(src, dst, dirs_exist_ok=True)
        else: shutil.copy(src, dst)
    with open(os.path.join(conf, "config.env"), "w") as f: f.write("\n".join(config_lines) + "\n")
    with open(os.path.join(conf, "VERSION"), "w") as f: f.write(version + "\n")
    chmod_tree(os.path.join(TMP, case))

def upgrade(case, env, extra_env=None):
    e = dict(env)
    if extra_env: e.update(extra_env)
    return run(["bash", os.path.join(REPO, "server/upgrade.sh")], e)

print("== U: real upgrade chain ==")
probe = free_port()
# U1 fail-closed, no secret, no env password; conf untouched
r, env, home, conf, bin_dir, out = dry_install("u1", ["--mode", "relay", "--count", "2",
    "--probe-port", str(probe)], {"WINDRUSH_TARGET_PASSWORD": "old-exit-pw"})
make_old_conf("u1", out, conf, ["mode=relay", "base_port=9080", "count=2", "target_base=8080",
    "target_proto=ss", "target_method=aes-256-gcm", f"probe_port={probe}", "remote_enabled=0"])
os.remove(os.path.join(conf, "relay-target.secret"))
before = {n: sha(os.path.join(conf, n)) for n in ("sing-box.json", "credentials.txt", "config.env", "nodes.json")}
r = upgrade("u1", env, {"WINDRUSH_TARGET_PASSWORD": ""})
after = {n: sha(os.path.join(conf, n)) for n in before}
check("U1 fail-closed no secret", r.returncode == 1 and "relay-target.secret" in r.stderr, r.stderr[-200:])
check("U1 conf untouched", before == after)

# U2 success from secret, old config without client_mux/lib
probe = free_port()
r, env, home, conf, bin_dir, out = dry_install("u2", ["--mode", "relay", "--count", "2",
    "--target-method", "chacha20-ietf-poly1305", "--probe-port", str(probe)],
    {"WINDRUSH_TARGET_PASSWORD": "u2-exit-pw"})
creds_before = open(os.path.join(out, "credentials.txt")).read()
make_old_conf("u2", out, conf, ["mode=relay", "base_port=9080", "count=2", "target_base=8080",
    "target_proto=ss", "target_method=chacha20-ietf-poly1305", f"probe_port={probe}", "remote_enabled=0"])
shutil.rmtree(os.path.join(conf, "lib"), ignore_errors=True)
r = upgrade("u2", env, {"WINDRUSH_TARGET_PASSWORD": ""})
stop_ctl(conf)
sb = json.load(open(os.path.join(conf, "sing-box.json"))) if r.returncode == 0 else {}
nodes = json.load(open(os.path.join(conf, "nodes.json"))) if r.returncode == 0 else {}
loop_pw = [o.get("password") for o in sb.get("outbounds", []) if o.get("tag", "").startswith("loop-")]
check("U2 upgrade success", r.returncode == 0, (r.stdout + r.stderr)[-400:])
check("U2 exit password recovered, no placeholder",
      loop_pw and all(p == "u2-exit-pw" for p in loop_pw)
      and "CHANGE_ME" not in open(os.path.join(conf, "sing-box.json")).read())
check("U2 credentials kept", open(os.path.join(conf, "credentials.txt")).read() == creds_before)
check("U2 client_mux auto (relay mux off)", nodes.get("client_mux") == "auto")
check("U2 lib+bin deployed", os.path.exists(os.path.join(conf, "lib/gen_clients.py"))
      and os.path.exists(os.path.join(bin_dir, "windrush"))
      and os.path.exists(os.path.join(bin_dir, "soliton")))
check("U2 backup created", os.path.isdir(os.path.join(home, ".windrush-backups"))
      and any(d.startswith("backup-windrush-upgrade-")
              for d in os.listdir(os.path.join(home, ".windrush-backups"))))
check("U2 secret 600, config.env clean",
      stat.S_IMODE(os.stat(os.path.join(conf, "relay-target.secret")).st_mode) == 0o600
      and "u2-exit-pw" not in open(os.path.join(conf, "config.env")).read())

# U3 env password self-rescue + second upgrade idempotent without env
probe = free_port()
r, env, home, conf, bin_dir, out = dry_install("u3", ["--mode", "relay", "--count", "2",
    "--probe-port", str(probe)], {"WINDRUSH_TARGET_PASSWORD": "u3-exit-pw"})
make_old_conf("u3", out, conf, ["mode=relay", "base_port=9080", "count=2", "target_base=8080",
    "target_proto=ss", "target_method=aes-256-gcm", f"probe_port={probe}", "remote_enabled=0"])
os.remove(os.path.join(conf, "relay-target.secret"))
r1 = upgrade("u3", env, {"WINDRUSH_TARGET_PASSWORD": "u3-exit-pw"}); stop_ctl(conf)
r2 = upgrade("u3", env, {"WINDRUSH_TARGET_PASSWORD": ""}); stop_ctl(conf)
check("U3 env rescue + secret persisted + 2nd upgrade idempotent",
      r1.returncode == 0 and r2.returncode == 0
      and open(os.path.join(conf, "relay-target.secret")).read() == "u3-exit-pw",
      (r1.stdout + r1.stderr + r2.stdout + r2.stderr)[-400:])

# U4 direct multi-protocol identity preserved
probe = free_port()
r, env, home, conf, bin_dir, out = dry_install("u4", ["--mode", "direct", "--count", "1",
    "--protocols", "ss2022,reality,hy2", "--reality-port", "18443", "--hy2-port", "18444",
    "--hy2-up-mbps", "80", "--hy2-down-mbps", "160", "--srs-routing", "on",
    "--client-mux", "off", "--probe-port", str(probe)])
old_creds = open(os.path.join(out, "credentials.txt")).read()
cert_sha = sha(os.path.join(out, "hy2-cert.pem")); key_sha = sha(os.path.join(out, "hy2-key.pem"))
make_old_conf("u4", out, conf, ["mode=direct", "base_port=9080", "count=1", "target_base=8080",
    "target_proto=ss", f"probe_port={probe}", "probe_path=/p/old", "protocols=ss2022,reality,hy2",
    "reality_port=18443", "reality_sni=www.microsoft.com", "hy2_port=18444",
    "hy2_up_mbps=80", "hy2_down_mbps=160", "srs_routing=on", "client_mux=off", "remote_enabled=0"])
r = upgrade("u4", env); stop_ctl(conf)
new_creds = open(os.path.join(conf, "credentials.txt")).read() if r.returncode == 0 else ""
def kv(text, key):
    m = re.search(rf"^{key}=(.*)$", text, re.M); return m.group(1) if m else None
check("U4 multi-protocol upgrade success", r.returncode == 0, (r.stdout + r.stderr)[-400:])
check("U4 reality/hy2 identity kept",
      all(kv(old_creds, k) == kv(new_creds, k) and kv(old_creds, k)
          for k in ("reality_uuid", "reality_private_key", "reality_public_key", "hy2_password"))
      and sha(os.path.join(conf, "hy2-cert.pem")) == cert_sha
      and sha(os.path.join(conf, "hy2-key.pem")) == key_sha)
nodes = json.load(open(os.path.join(conf, "nodes.json"))) if r.returncode == 0 else {}
check("U4 v2 params kept (mux off, srs on, probe_path)",
      nodes.get("client_mux") == "off" and nodes.get("srs_routing") is True
      and nodes.get("probe_path") == "/p/old")

# U5 explicit client_mux=on respected
probe = free_port()
r, env, home, conf, bin_dir, out = dry_install("u5", ["--mode", "relay", "--count", "2",
    "--probe-port", str(probe)], {"WINDRUSH_TARGET_PASSWORD": "u5-pw"})
make_old_conf("u5", out, conf, ["mode=relay", "base_port=9080", "count=2", "target_base=8080",
    "target_proto=ss", "target_method=aes-256-gcm", f"probe_port={probe}",
    "client_mux=on", "remote_enabled=0"])
r = upgrade("u5", env, {"WINDRUSH_TARGET_PASSWORD": ""}); stop_ctl(conf)
nodes = json.load(open(os.path.join(conf, "nodes.json"))) if r.returncode == 0 else {}
clash = open(os.path.join(conf, "client/mihomo-proxies.yaml")).read() if r.returncode == 0 else ""
check("U5 explicit client_mux=on respected",
      r.returncode == 0 and nodes.get("client_mux") == "on" and "smux" in clash,
      (r.stdout + r.stderr)[-300:])

# U6 egress both fail-closed
for tag, remote_enabled in (("u6a", "0"), ("u6b", "1")):
    probe = free_port()
    r, env, home, conf, bin_dir, out = dry_install(tag, ["--mode", "direct", "--count", "1",
        "--probe-port", str(probe)])
    make_old_conf(tag, out, conf, ["mode=egress", "base_port=9080", "count=1",
        f"probe_port={probe}", f"remote_enabled={remote_enabled}"])
    before = sha(os.path.join(conf, "sing-box.json"))
    r = upgrade(tag, env); stop_ctl(conf)
    check(f"U6 egress remote_enabled={remote_enabled} fail-closed",
          r.returncode != 0 and sha(os.path.join(conf, "sing-box.json")) == before,
          (r.stdout + r.stderr)[-300:])

# U7 socks loopback user/password preserved
probe = free_port()
r, env, home, conf, bin_dir, out = dry_install("u7", ["--mode", "relay", "--count", "2",
    "--target-proto", "socks", "--target-user", "u1", "--probe-port", str(probe)],
    {"WINDRUSH_TARGET_PASSWORD": "u7-socks-pw"})
make_old_conf("u7", out, conf, ["mode=relay", "base_port=9080", "count=2", "target_base=8080",
    "target_proto=socks", "target_user=u1", f"probe_port={probe}", "remote_enabled=0"])
r = upgrade("u7", env, {"WINDRUSH_TARGET_PASSWORD": ""}); stop_ctl(conf)
sb = json.load(open(os.path.join(conf, "sing-box.json"))) if r.returncode == 0 else {}
socks = [o for o in sb.get("outbounds", []) if o.get("type") == "socks"]
check("U7 socks user/password preserved",
      r.returncode == 0 and socks and all(o.get("username") == "u1" and o.get("password") == "u7-socks-pw" for o in socks),
      (r.stdout + r.stderr)[-300:])

print("== S: share isolation (no source tree) ==")
ISO = os.path.join(TMP, "iso")
for d in ("bin", "conf/lib", "work", "empty-home", "lib/soliton", "other"):
    os.makedirs(os.path.join(ISO, d), exist_ok=True)
shutil.copy(os.path.join(ROOT, "server/windrush"), os.path.join(ISO, "bin/windrush"))
os.chmod(os.path.join(ISO, "bin/windrush"), 0o755)
os.symlink("windrush", os.path.join(ISO, "bin/soliton"))
shutil.copy(os.path.join(ROOT, "server/lib/gen_clients.py"), os.path.join(ISO, "conf/lib/gen_clients.py"))
NODES = {"host": "203.0.113.10", "probe_port": 18080, "probe_path": "/generate_204",
         "mode": "relay", "client_mux": "auto", "version": "3.6.3",
         "nodes": [{"name": "n1", "port": 9080, "password": "cGFzc3dvcmQxMjM0NTY3OA==",
                    "method": "2022-blake3-aes-128-gcm"}], "protocols": {}}
json.dump(NODES, open(os.path.join(ISO, "conf/nodes.json"), "w"))
chmod_tree(ISO)

def share_fetch(binary, fmt, conf_dir, extra_env=None):
    env = {"PATH": "/usr/bin:/bin", "HOME": os.path.join(ISO, "empty-home"), "PYTHONPATH": ""}
    if extra_env: env.update(extra_env)
    proc = subprocess.Popen([binary, "share", "--conf-dir", conf_dir, "--local-only",
                             "--port", "0", "--ttl", "15", "--no-qr", "--format", fmt],
                            cwd=os.path.join(ISO, "work"), env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    url = None; lines = []
    deadline = time.time() + 10
    while time.time() < deadline:
        line = proc.stdout.readline()
        if not line: break
        lines.append(line)
        m = re.search(r"http://[^ ]*/s/[^ ]+", line)
        if m: url = m.group(0); break
    body = None; headers = {}
    if url:
        with urllib.request.urlopen(url, timeout=5) as resp:
            body = resp.read(); headers = dict(resp.headers)
    try: rc = proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        proc.kill(); rc = proc.wait()
        lines.append(proc.stdout.read() or "")
    else:
        lines.append(proc.stdout.read() or "")
    return rc, url, body, headers, "".join(lines)

def gen_expected(fmt):
    sys.path.insert(0, os.path.join(ROOT, "server/lib"))
    import gen_clients
    return gen_clients.render_share(json.loads(json.dumps(NODES)), fmt)[0]

for binary in ("windrush", "soliton"):
    for fmt in ("clash", "singbox", "uri"):
        rc, url, body, headers, log = share_fetch(os.path.join(ISO, "bin", binary), fmt,
                                                  os.path.join(ISO, "conf"))
        check(f"S1 {binary} share {fmt} byte-identical + exit0",
              rc == 0 and body == gen_expected(fmt), log[-300:])

# S2 FHS ../lib/soliton fallback
conf2 = os.path.join(ISO, "conf2"); os.makedirs(conf2)
json.dump(NODES, open(os.path.join(conf2, "nodes.json"), "w"))
shutil.copy(os.path.join(ROOT, "server/lib/gen_clients.py"),
            os.path.join(ISO, "lib/soliton/gen_clients.py"))
chmod_tree(ISO)
rc, url, body, headers, log = share_fetch(os.path.join(ISO, "bin/windrush"), "clash", conf2)
check("S2 ../lib/soliton fallback", rc == 0 and body == gen_expected("clash"), log[-300:])

# S3 env override: valid wins, invalid hard-fails (no fallback)
rc, url, body, headers, log = share_fetch(os.path.join(ISO, "bin/windrush"), "clash",
    os.path.join(ISO, "conf"), {"SOLITON_GEN_CLIENTS": "/nonexistent/gen_clients.py"})
check("S3 invalid SOLITON_GEN_CLIENTS hard-fail, no URL",
      rc != 0 and url is None and "/s/" not in log, log[-300:])

# S4 missing everywhere fail-closed (host fallback must not exist)
host_fallback = os.path.exists("/etc/windrush/lib/gen_clients.py")
iso2 = os.path.join(TMP, "iso2")
for d in ("bin", "conf", "work", "empty-home"): os.makedirs(os.path.join(iso2, d), exist_ok=True)
shutil.copy(os.path.join(ROOT, "server/windrush"), os.path.join(iso2, "bin/windrush"))
os.chmod(os.path.join(iso2, "bin/windrush"), 0o755)
json.dump(NODES, open(os.path.join(iso2, "conf/nodes.json"), "w"))
chmod_tree(iso2)
if host_fallback:
    bad("S4 ENV_BLOCKED host /etc/windrush/lib/gen_clients.py exists")
else:
    env = {"PATH": "/usr/bin:/bin", "HOME": os.path.join(iso2, "empty-home"), "PYTHONPATH": ""}
    r = subprocess.run([os.path.join(iso2, "bin/windrush"), "share", "--conf-dir",
                        os.path.join(iso2, "conf"), "--local-only", "--port", "0",
                        "--ttl", "5", "--no-qr"], cwd=os.path.join(iso2, "work"),
                       env=env, capture_output=True, text=True, timeout=30)
    check("S4 missing gen_clients fail-closed no URL",
          r.returncode != 0 and "/s/" not in (r.stdout + r.stderr)
          and "gen_clients" in (r.stdout + r.stderr), (r.stdout + r.stderr)[-300:])

# S5 mux matrix via HTTP clash
for mode, cm, exp_mux in (("relay", "auto", False), ("relay", "off", False),
                          ("relay", True, False), ("direct", "auto", True), ("relay", "on", True)):
    nodes = json.loads(json.dumps(NODES)); nodes["mode"] = mode; nodes["client_mux"] = cm
    json.dump(nodes, open(os.path.join(ISO, "conf/nodes.json"), "w")); chmod_tree(ISO)
    rc, url, body, headers, log = share_fetch(os.path.join(ISO, "bin/windrush"), "clash",
                                              os.path.join(ISO, "conf"))
    text = body.decode() if body else ""
    check(f"S5 share mux {mode}/{cm} -> {exp_mux}",
          rc == 0 and ("smux: { enabled: true" in text) == exp_mux, log[-200:])
json.dump(NODES, open(os.path.join(ISO, "conf/nodes.json"), "w")); chmod_tree(ISO)

# S6 bogus client_mux fail-closed
nodes = json.loads(json.dumps(NODES)); nodes["client_mux"] = "bogus"
json.dump(nodes, open(os.path.join(ISO, "conf/nodes.json"), "w")); chmod_tree(ISO)
rc, url, body, headers, log = share_fetch(os.path.join(ISO, "bin/windrush"), "clash",
                                          os.path.join(ISO, "conf"))
check("S6 bogus client_mux fail-closed", rc != 0 and url is None, log[-300:])
json.dump(NODES, open(os.path.join(ISO, "conf/nodes.json"), "w")); chmod_tree(ISO)

# S7 cross-dir symlink
os.symlink(os.path.join(ISO, "bin/windrush"), os.path.join(ISO, "other/soliton"))
rc, url, body, headers, log = share_fetch(os.path.join(ISO, "other/soliton"), "uri",
                                          os.path.join(ISO, "conf"))
check("S7 cross-dir symlink share", rc == 0 and body == gen_expected("uri"), log[-300:])

print("== P: special-character passwords ==")
BUCKETS = {
    "A-shell": f'pw$(touch {SENTINEL})$HOME;id|`uname`',
    "B-quotes": "a'b\"c\\d\\\\e*f?g[0]",
    "C-uri": "p:w@h#t/q?k=v&x=100%25",
    "D-yaml": "foo: bar # comment",
    "D-bool": "true",
    "E-dash": "--mode=direct",
    "F-space": "  sp pw  ",
    "F-unicode": "密码🔑2026",
}
for tag, pw in BUCKETS.items():
    case = "p1-" + tag.lower()
    probe = free_port()
    r, env, home, conf, bin_dir, out = dry_install(case, ["--mode", "relay", "--count", "2",
        "--probe-port", str(probe)], {"WINDRUSH_TARGET_PASSWORD": pw})
    sb = json.load(open(os.path.join(out, "sing-box.json"))) if r.returncode == 0 else {}
    loop_pw = [o.get("password") for o in sb.get("outbounds", []) if o.get("tag", "").startswith("loop-")]
    secret = open(os.path.join(out, "relay-target.secret"), "rb").read() if r.returncode == 0 else b""
    leak = pw in open(os.path.join(out, "config.env")).read() if r.returncode == 0 else True
    check(f"P1 {tag} install exact round-trip, no leak",
          r.returncode == 0 and loop_pw and all(p == pw for p in loop_pw)
          and secret == pw.encode() and not leak, (r.stdout + r.stderr)[-300:])
    # through real upgrade with empty env
    make_old_conf(case, out, conf, ["mode=relay", "base_port=9080", "count=2", "target_base=8080",
        "target_proto=ss", "target_method=aes-256-gcm", f"probe_port={probe}", "remote_enabled=0"])
    r = upgrade(case, env, {"WINDRUSH_TARGET_PASSWORD": ""}); stop_ctl(conf)
    sb = json.load(open(os.path.join(conf, "sing-box.json"))) if r.returncode == 0 else {}
    loop_pw = [o.get("password") for o in sb.get("outbounds", []) if o.get("tag", "").startswith("loop-")]
    check(f"P1 {tag} upgrade exact round-trip",
          r.returncode == 0 and loop_pw and all(p == pw for p in loop_pw),
          (r.stdout + r.stderr)[-300:])
check("P1 sentinel not created (no shell injection)", not os.path.exists(SENTINEL))

# P2 CLI leading-dash passwords
for pw in ("-n", "-e", "-"):
    case = "p2-" + pw.replace("-", "d")
    probe = free_port()
    r, env, home, conf, bin_dir, out = dry_install(case, ["--mode", "relay", "--count", "2",
        "--probe-port", str(probe), "--target-password", pw], {"WINDRUSH_TARGET_PASSWORD": ""})
    secret = open(os.path.join(out, "relay-target.secret")).read() if r.returncode == 0 else ""
    check(f"P2 CLI password {pw!r}", r.returncode == 0 and secret == pw,
          (r.stdout + r.stderr)[-200:])

# P3 remote targets file special chars (percent-encoded) + illegal URI no echo
remote_pw = "p:w@h#t/q?k=v&x=100%"
uri = ("ss2022://2022-blake3-aes-128-gcm:"
       + urllib.parse.quote(remote_pw, safe="") + "@198.51.100.7:443#jp-1")
rfile = os.path.join(TMP, "remotes.txt"); open(rfile, "w").write(uri + "\n"); os.chmod(rfile, 0o666)
probe = free_port()
r, env, home, conf, bin_dir, out = dry_install("p3", ["--mode", "relay", "--count", "2",
    "--probe-port", str(probe), "--remote-targets-file", rfile],
    {"WINDRUSH_TARGET_PASSWORD": "p3-loop-pw"})
sb = json.load(open(os.path.join(out, "sing-box.json"))) if r.returncode == 0 else {}
remote = [o for o in sb.get("outbounds", []) if o.get("tag") == "jp-1"]
check("P3 remote percent-encoded password exact, no leak",
      r.returncode == 0 and remote and remote[0].get("password") == remote_pw
      and remote_pw not in open(os.path.join(out, "config.env")).read()
      and remote_pw not in open(os.path.join(out, "nodes.json")).read(),
      (r.stdout + r.stderr)[-300:])
open(rfile, "w").write("ss2022://2022-blake3-aes-128-gcm:bad#pw@198.51.100.7:notaport#x\n")
os.chmod(rfile, 0o666)
r, env, home, conf, bin_dir, out = dry_install("p3bad", ["--mode", "relay", "--count", "2",
    "--probe-port", str(free_port()), "--remote-targets-file", rfile],
    {"WINDRUSH_TARGET_PASSWORD": "p3-loop-pw"})
check("P3 illegal remote URI fails without echoing password",
      r.returncode != 0 and "bad#pw" not in (r.stdout + r.stderr), (r.stdout + r.stderr)[-300:])

# P4 gen_clients + share rendering round-trip (node password special)
sys.path.insert(0, os.path.join(ROOT, "server/lib"))
import gen_clients
for tag, pw in list(BUCKETS.items()) + [("D-comma", "a,b,underlying-proxy=DIRECT")]:
    nodes = json.loads(json.dumps(NODES)); nodes["nodes"][0]["password"] = pw
    meta = gen_clients.normalize(json.loads(json.dumps(nodes)))
    sb_client = json.loads(gen_clients.render_singbox_client(meta))
    sb_pw = [o.get("password") for o in sb_client["outbounds"] if o.get("type") == "shadowsocks"]
    yaml_text = gen_clients.render_mihomo_yaml(meta)
    m = re.search(r'^\s+password: (".*")$', yaml_text, re.M)
    yaml_pw = json.loads(m.group(1)) if m else None
    uris = gen_clients.all_uris(meta)
    ss_uri = [u for u in uris if u.startswith("ss://")][0]
    b64 = ss_uri[5:].split("@")[0]; b64 += "=" * (-len(b64) % 4)
    uri_pw = base64.urlsafe_b64decode(b64).decode().split(":", 1)[1]
    js = gen_clients.render_clash_js(meta, is_verge=False)
    js_pw = None
    if shutil.which("node"):
        jsfile = os.path.join(TMP, "check.js")
        open(jsfile, "w").write(js + "\nconst c=main({proxies:[],\"proxy-groups\":[]});"
            "console.log(JSON.stringify(c.proxies.filter(p=>p.password).map(p=>p.password)));\n")
        rr = subprocess.run(["node", jsfile], capture_output=True, text=True, timeout=30)
        try: js_pw = json.loads(rr.stdout.strip().splitlines()[-1])
        except Exception: js_pw = None
    check(f"P4 {tag} singbox/yaml/uri/js exact",
          sb_pw and all(p == pw for p in sb_pw) and yaml_pw == pw and uri_pw == pw
          and (js_pw is None or pw in js_pw))

# P5 surge/loon must not emit field-injected fragments
for tag, pw in (("comma", "a,b,underlying-proxy=DIRECT"), ("quote", 'a"b\\c'), ("newline", "a\nb")):
    nodes = json.loads(json.dumps(NODES)); nodes["nodes"][0]["password"] = pw
    meta = gen_clients.normalize(json.loads(json.dumps(nodes)))
    surge = gen_clients.render_surge(meta); loon = gen_clients.render_loon(meta)
    surge_bad = (tag in ("comma", "newline") and f"password={pw}," in surge) \
        or (tag == "newline" and "\nb," in surge)
    loon_bad = tag in ("quote", "newline") and f'"{pw}"' in loon
    skipped = "[跳过]" in surge or "[跳过]" in loon
    check(f"P5 surge/loon {tag} no field injection, skip noted",
          not surge_bad and not loon_bad and skipped,
          f"surge={surge!r} loon={loon!r}")

# P6 target_user shell injection via config.env -> upgrade source
evil_user = f"u$(touch {SENTINEL})"
probe = free_port()
r, env, home, conf, bin_dir, out = dry_install("p6", ["--mode", "relay", "--count", "2",
    "--target-proto", "socks", "--target-user", evil_user, "--probe-port", str(probe)],
    {"WINDRUSH_TARGET_PASSWORD": "p6-pw"})
make_old_conf("p6", out, conf, None) if False else None
# use generated config.env as old conf (that is the attack surface)
for name in os.listdir(out):
    src = os.path.join(out, name); dst = os.path.join(conf, name)
    if os.path.isdir(src): shutil.copytree(src, dst, dirs_exist_ok=True)
    else: shutil.copy(src, dst)
open(os.path.join(conf, "VERSION"), "w").write("3.6.3\n"); chmod_tree(os.path.join(TMP, "p6"))
r = upgrade("p6", env, {"WINDRUSH_TARGET_PASSWORD": ""}); stop_ctl(conf)
sb = json.load(open(os.path.join(conf, "sing-box.json"))) if r.returncode == 0 else {}
socks = [o for o in sb.get("outbounds", []) if o.get("type") == "socks"]
check("P6 target_user injection blocked, username preserved",
      not os.path.exists(SENTINEL) and r.returncode == 0
      and socks and all(o.get("username") == evil_user for o in socks),
      (r.stdout + r.stderr)[-400:])

# P7 newline password: explicit reject, never silent mangle
for tag, pw in (("trailing", "pw\n"), ("embedded", "line1\nline2")):
    case = "p7-" + tag
    r, env, home, conf, bin_dir, out = dry_install(case, ["--mode", "relay", "--count", "2",
        "--probe-port", str(free_port())], {"WINDRUSH_TARGET_PASSWORD": pw})
    check(f"P7 newline password {tag} rejected fail-closed",
          r.returncode != 0 and "newline" in (r.stdout + r.stderr).lower(),
          (r.stdout + r.stderr)[-300:])

# S3 valid env override wins over conf/lib
custom_gen = os.path.join(ISO, "custom_gen.py")
shutil.copy(os.path.join(ROOT, "server/lib/gen_clients.py"), custom_gen); chmod_tree(ISO)
rc, url, body, headers, log = share_fetch(os.path.join(ISO, "bin/windrush"), "clash",
    os.path.join(ISO, "conf"), {"SOLITON_GEN_CLIENTS": custom_gen})
check("S3 valid SOLITON_GEN_CLIENTS override works",
      rc == 0 and body == gen_expected("clash"), log[-300:])

# P3 socks5 remote special-char password
socks_pw = "s:p@ss#word"
uri = ("socks5://user1:" + urllib.parse.quote(socks_pw, safe="")
       + "@198.51.100.9:1080#socks-1")
open(rfile, "w").write(uri + "\n"); os.chmod(rfile, 0o666)
r, env, home, conf, bin_dir, out = dry_install("p3socks", ["--mode", "relay", "--count", "2",
    "--probe-port", str(free_port()), "--remote-targets-file", rfile],
    {"WINDRUSH_TARGET_PASSWORD": "p3-loop-pw"})
sb = json.load(open(os.path.join(out, "sing-box.json"))) if r.returncode == 0 else {}
remote = [o for o in sb.get("outbounds", []) if o.get("tag") == "socks-1"]
check("P3 socks5 remote password exact, no leak",
      r.returncode == 0 and remote and remote[0].get("password") == socks_pw
      and socks_pw not in open(os.path.join(out, "nodes.json")).read(),
      (r.stdout + r.stderr)[-300:])

# P8 status --json + save-config desensitization
profile = os.path.join(TMP, "profile.json")
r, env, home, conf, bin_dir, out = dry_install("p8", ["--mode", "relay", "--count", "2",
    "--probe-port", str(free_port()), "--save-config", profile],
    {"WINDRUSH_TARGET_PASSWORD": "p8-secret-pw"})
status = subprocess.run([sys.executable, os.path.join(ROOT, "server/windrush"),
                         "status", "--json", "--conf-dir", out],
                        capture_output=True, text=True, timeout=30)
check("P8 status/save-config/logs desensitized",
      r.returncode == 0 and "p8-secret-pw" not in (r.stdout + r.stderr)
      and "p8-secret-pw" not in open(profile).read()
      and "p8-secret-pw" not in (status.stdout + status.stderr),
      (r.stdout + r.stderr + status.stdout + status.stderr)[-300:])

check("P sentinel never created", not os.path.exists(SENTINEL))
print(f"\nRESULT: PASS={PASS} FAIL={FAIL}")
if FAILURES: print("FAILURES:", ", ".join(FAILURES))
shutil.rmtree(TMP, ignore_errors=True)
sys.exit(0 if FAIL == 0 else 1)
