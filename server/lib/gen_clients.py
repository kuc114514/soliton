#!/usr/bin/env python3
"""WindRush L3: render all client configs from canonical nodes.json (stdlib only).

Accepts v1.1 nodes.json (no schema_version/chain/endpoints), v1.2
(schema_version "1.2" with chain/endpoints) and v1.3 (schema_version "1.3"
with protocols: ss2022 entries + optional VLESS-Reality / Hysteria2 nodes).
With multiple entry nodes, mihomo/sing-box outputs gain a url-test group.
Surge/Loon/QX fragments do not export Reality/Hysteria2 (noted in-file).

Usage: gen_clients.py <nodes.json> <out_dir> [--clients all|flclash,verge,mihomo,singbox,surge,shadowrocket,loon,qx,uris,sub]
"""
import base64
import json
import os
import sys
import urllib.parse


def fmt_host_url(host):
    return f"[{host}]" if (":" in host and not host.startswith("[")) else host


def normalize(meta):
    """Fill defaults so v1.1 and v1.2 nodes.json render identically."""
    meta.setdefault("schema_version", "1.1")
    meta.setdefault("version", "dev")
    meta.setdefault("mode", "direct")
    meta.setdefault("host", "__VPS_IP__")
    meta.setdefault("probe_port", 0)
    meta.setdefault("probe_path", "/generate_204")
    meta.setdefault("udp", True)
    meta.setdefault("chain", {"enabled": False, "remotes": []})
    meta.setdefault("endpoints", [])
    meta.setdefault("protocols", {})
    for n in meta.get("nodes", []):
        n.setdefault("method", "2022-blake3-aes-128-gcm")
    return meta


def probe_url(meta):
    if meta.get("probe_port"):
        return f"http://{fmt_host_url(meta['host'])}:{meta['probe_port']}{meta['probe_path']}"
    return "http://www.gstatic.com/generate_204"


def reality_node(meta):
    r = (meta.get("protocols") or {}).get("reality") or {}
    return r if r.get("enabled") else None


def hy2_node(meta):
    h = (meta.get("protocols") or {}).get("hysteria2") or {}
    return h if h.get("enabled") else None


def all_names(meta):
    names = [n["name"] for n in meta["nodes"]]
    if reality_node(meta):
        names.append(reality_node(meta)["name"])
    if hy2_node(meta):
        names.append(hy2_node(meta)["name"])
    return names


def extra_note(meta):
    """Honest in-file note when a client fragment skips reality/hy2."""
    skipped = [x["name"] for x in (reality_node(meta), hy2_node(meta)) if x]
    if not skipped:
        return ""
    return ("# [注意] 本片段不导出 " + " / ".join(skipped) +
            "（该客户端的 Reality/Hysteria2 支持因版本而异，为避免生成不可用配置而明说跳过；"
            "请改用 mihomo-proxies.yaml / sing-box-client.json / uris.txt 导入这两个节点）\n")


def reality_uri(host, r):
    q = urllib.parse.urlencode({
        "encryption": "none", "flow": r.get("flow", "xtls-rprx-vision"),
        "security": "reality", "sni": r["server_name"],
        "fp": r.get("fingerprint", "chrome"), "pbk": r["public_key"],
        "sid": r["short_id"], "type": "tcp",
    })
    return (f"vless://{r['uuid']}@{fmt_host_url(host)}:{r['port']}?{q}"
            f"#{urllib.parse.quote(r['name'], safe='')}")


def hy2_uri(host, h):
    params = {"sni": h["server_name"]}
    if h.get("insecure"):
        params["insecure"] = "1"
    if h.get("cert_sha256"):
        params["pinSHA256"] = h["cert_sha256"]
    q = urllib.parse.urlencode(params)
    pw = urllib.parse.quote(h["password"], safe="")
    return (f"hysteria2://{pw}@{fmt_host_url(host)}:{h['port']}/?{q}"
            f"#{urllib.parse.quote(h['name'], safe='')}")


def all_uris(meta):
    uris = [ss_uri(meta["host"], n) for n in meta["nodes"]]
    if reality_node(meta):
        uris.append(reality_uri(meta["host"], reality_node(meta)))
    if hy2_node(meta):
        uris.append(hy2_uri(meta["host"], hy2_node(meta)))
    return uris


def ss_uri(host, node):
    userinfo = base64.urlsafe_b64encode(
        f"{node['method']}:{node['password']}".encode()
    ).decode().rstrip("=")
    tag = urllib.parse.quote(node["name"], safe="")
    return f"ss://{userinfo}@{fmt_host_url(host)}:{node['port']}#{tag}"


def render_clash_js(meta, is_verge):
    probe_url = f"http://{fmt_host_url(meta['host'])}:{meta['probe_port']}{meta['probe_path']}"
    nodes_js = ",\n".join(
        '  { name: %s, port: %d, password: %s }'
        % (json.dumps(n["name"], ensure_ascii=False), n["port"], json.dumps(n["password"]))
        for n in meta["nodes"]
    )
    sig = "function main(config, profileName) {" if is_verge else "const main = (config) => {"
    udp_js = "true" if meta["udp"] else "false"
    extra = []
    r = reality_node(meta)
    if r:
        extra.append({
            "name": r["name"], "type": "vless", "server": meta["host"],
            "port": r["port"], "uuid": r["uuid"], "network": "tcp", "tls": True,
            "udp": True, "flow": r.get("flow", "xtls-rprx-vision"),
            "servername": r["server_name"],
            "reality-opts": {"public-key": r["public_key"], "short-id": r["short_id"]},
            "client-fingerprint": r.get("fingerprint", "chrome"),
        })
    h = hy2_node(meta)
    if h:
        proxy = {
            "name": h["name"], "type": "hysteria2", "server": meta["host"],
            "port": h["port"], "password": h["password"], "sni": h["server_name"],
            "alpn": h.get("alpn", ["h3"]),
        }
        if h.get("insecure"):
            proxy["skip-cert-verify"] = True
        if h.get("cert_sha256"):
            proxy["fingerprint"] = h["cert_sha256"]
        extra.append(proxy)
    extra_js = json.dumps(extra, ensure_ascii=False, indent=2)
    return f"""// ===== 风驰 WindRush v{meta['version']} 配置区 =====
var MODE = {json.dumps(meta['mode'])};
var VPS = {json.dumps(meta['host'])};
var PROBE_URL = {json.dumps(probe_url)};
var UDP = {udp_js};
var NODES = [
{nodes_js}
];
var EXTRA = {extra_js};
// =================================================

{sig}
  var names = NODES.map(function (n) {{ return n.name; }})
    .concat(EXTRA.map(function (n) {{ return n.name; }}));
  config["unified-delay"] = true;
  config["tcp-concurrent"] = true;
  config["keep-alive-interval"] = 15;
  config["keep-alive-idle"] = 60;
  config.proxies = config.proxies || [];
  config["proxy-groups"] = config["proxy-groups"] || [];
  var original = config.proxies.filter(function (p) {{ return names.indexOf(p.name) === -1; }});
  var nodes = NODES.map(function (n) {{
    var p = {{ name: n.name, type: "ss", server: VPS, port: n.port, cipher: "2022-blake3-aes-128-gcm", password: n.password, udp: UDP, tfo: true, smux: {{ enabled: true, protocol: "h2mux", "max-connections": 4, "min-streams": 4, padding: false, "only-tcp": true }} }};
    if (MODE === "relay") p["dialer-proxy"] = "✈️ 前置中转";
    return p;
  }});
  config.proxies = nodes.concat(EXTRA).concat(original);
  if (MODE === "relay") {{
    var transitNames = original.map(function (p) {{ return p.name; }});
    var groups = [
      {{ name: "⚡ 前置自动优选(到VPS)", type: "url-test", url: PROBE_URL, interval: 180, tolerance: 25, proxies: transitNames }},
      {{ name: "✈️ 前置中转", type: "select", proxies: ["⚡ 前置自动优选(到VPS)"].concat(transitNames) }}
    ];
    config["proxy-groups"] = config["proxy-groups"].filter(function (g) {{
      return g.name !== "✈️ 前置中转" && g.name !== "⚡ 前置自动优选(到VPS)";
    }}).concat(groups);
  }}
  if (config["proxy-groups"].length > 0) {{
    var first = config["proxy-groups"][0];
    first.proxies = names.concat(first.proxies || []);
  }}
  return config;
}};
"""


def render_mihomo_yaml(meta):
    lines = [f"# WindRush v{meta['version']} Mihomo/ClashMeta/Stash/OpenClash proxies", "proxies:"]
    udp_s = "true" if meta["udp"] else "false"
    for n in meta["nodes"]:
        lines.append(f"  - name: {json.dumps(n['name'], ensure_ascii=False)}")
        lines.append("    type: ss")
        lines.append(f"    server: {json.dumps(meta['host'])}")
        lines.append(f"    port: {n['port']}")
        lines.append(f"    cipher: {n['method']}")
        lines.append(f"    password: {json.dumps(n['password'])}")
        lines.append(f"    udp: {udp_s}")
        lines.append("    tfo: true")
        lines.append("    smux: { enabled: true, protocol: h2mux, max-connections: 4, min-streams: 4, padding: false, only-tcp: true }")
        if meta["mode"] == "relay":
            lines.append('    dialer-proxy: "✈️ 前置中转"')
    r = reality_node(meta)
    if r:
        if r.get("placeholder"):
            lines.append("  # [WARN] Reality 占位密钥（dry-run 生成，不可用于真实连接）")
        lines += [
            f"  - name: {json.dumps(r['name'], ensure_ascii=False)}",
            "    type: vless",
            f"    server: {json.dumps(meta['host'])}",
            f"    port: {r['port']}",
            f"    uuid: {json.dumps(r['uuid'])}",
            "    network: tcp",
            "    tls: true",
            "    udp: true",
            f"    flow: {r.get('flow', 'xtls-rprx-vision')}",
            f"    servername: {json.dumps(r['server_name'])}",
            f"    reality-opts: {{ public-key: {json.dumps(r['public_key'])}, short-id: {json.dumps(r['short_id'])} }}",
            f"    client-fingerprint: {r.get('fingerprint', 'chrome')}",
        ]
    h = hy2_node(meta)
    if h:
        lines += [
            f"  - name: {json.dumps(h['name'], ensure_ascii=False)}",
            "    type: hysteria2",
            f"    server: {json.dumps(meta['host'])}",
            f"    port: {h['port']}",
            f"    password: {json.dumps(h['password'])}",
            f"    sni: {json.dumps(h['server_name'])}",
            f"    alpn: [{', '.join(h.get('alpn', ['h3']))}]",
        ]
        if h.get("insecure"):
            lines.append("    skip-cert-verify: true  # 自签证书，靠下方 fingerprint pin 校验")
        if h.get("cert_sha256"):
            lines.append(f"    fingerprint: {json.dumps(h['cert_sha256'])}")
    groups = []
    if len(all_names(meta)) > 1:
        names = ", ".join(json.dumps(n, ensure_ascii=False) for n in all_names(meta))
        groups += [
            '  - name: "⚡ 风驰自动优选"',
            "    type: url-test",
            f"    url: {json.dumps(probe_url(meta))}",
            "    interval: 180",
            "    tolerance: 50",
            f"    proxies: [{names}]",
            '  - name: "⚡ 风驰"',
            "    type: select",
            f'    proxies: ["⚡ 风驰自动优选", {names}]',
        ]
    if meta["mode"] == "relay":
        groups += [
            '  - name: "⚡ 前置自动优选(到VPS)"',
            "    type: url-test",
            f"    url: {json.dumps(probe_url(meta))}",
            "    interval: 180",
            "    tolerance: 25",
            "    proxies: []  # 填入你的前置中转节点名，或改用 use: [provider]",
            '  - name: "✈️ 前置中转"',
            "    type: select",
            '    proxies: ["⚡ 前置自动优选(到VPS)"]',
        ]
    if groups:
        lines += ["proxy-groups:"] + groups
    return "\n".join(lines) + "\n"


def render_singbox_client(meta):
    outbounds = []
    for n in meta["nodes"]:
        ob = {
            "type": "shadowsocks",
            "tag": n["name"],
            "server": meta["host"],
            "server_port": n["port"],
            "method": n["method"],
            "password": n["password"],
            "multiplex": {"enabled": True, "protocol": "h2mux", "max_connections": 4,
                          "min_streams": 4, "padding": False},
        }
        if not meta["udp"]:
            ob["network"] = "tcp"
        if meta["mode"] == "relay":
            ob["detour"] = "transit-select"
        outbounds.append(ob)
    r = reality_node(meta)
    if r:
        outbounds.append({
            "type": "vless", "tag": r["name"], "server": meta["host"],
            "server_port": r["port"], "uuid": r["uuid"],
            "flow": r.get("flow", "xtls-rprx-vision"),
            "tls": {"enabled": True, "server_name": r["server_name"],
                    "utls": {"enabled": True,
                             "fingerprint": r.get("fingerprint", "chrome")},
                    "reality": {"enabled": True, "public_key": r["public_key"],
                                "short_id": r["short_id"]}},
        })
    h = hy2_node(meta)
    if h:
        tls = {"enabled": True, "server_name": h["server_name"],
               "alpn": h.get("alpn", ["h3"])}
        if h.get("insecure"):
            tls["insecure"] = True  # self-signed; pin is in nodes.json/uris
        outbounds.append({
            "type": "hysteria2", "tag": h["name"], "server": meta["host"],
            "server_port": h["port"], "password": h["password"], "tls": tls,
        })
    if len(all_names(meta)) > 1:
        names = all_names(meta)
        outbounds = [
            {"type": "selector", "tag": "windrush-select",
             "outbounds": ["windrush-auto"] + names, "default": "windrush-auto"},
            {"type": "urltest", "tag": "windrush-auto", "outbounds": names,
             "url": probe_url(meta), "interval": "3m", "tolerance": 50},
        ] + outbounds
    doc = {
        "_comment": f"WindRush v{meta['version']} sing-box/Nekoray/HomeProxy outbounds "
                    "(relay mode: define your transit outbound with tag 'transit-select')",
        "outbounds": outbounds,
    }
    return json.dumps(doc, ensure_ascii=False, indent=2) + "\n"


def render_surge(meta):
    probe_url = f"http://{fmt_host_url(meta['host'])}:{meta['probe_port']}{meta['probe_path']}"
    udp_s = "true" if meta["udp"] else "false"
    lines = [
        f"# WindRush v{meta['version']} Surge 5+ 片段（注：Surge 不支持 h2mux，仍享受内核调优与 204 真实 RTT 优选）",
    ] + ([extra_note(meta).rstrip("\n")] if extra_note(meta) else []) + [
        "[Proxy]",
    ]
    for n in meta["nodes"]:
        extra = ", underlying-proxy=✈️ 前置中转" if meta["mode"] == "relay" else ""
        lines.append(
            f"{n['name']} = ss, {meta['host']}, {n['port']}, encrypt-method={n['method']}, "
            f"password={n['password']}, udp-relay={udp_s}, tfo=true{extra}"
        )
    if meta["mode"] == "relay":
        lines += [
            "",
            "[Proxy Group]",
            f"⚡ 前置自动优选(到VPS) = url-test, policy-path=YOUR_TRANSIT_SUB_URL, url={probe_url}, interval=180, tolerance=25",
            "✈️ 前置中转 = select, ⚡ 前置自动优选(到VPS)",
        ]
    return "\n".join(lines) + "\n"


def render_shadowrocket(meta, uris):
    lines = [
        f"# WindRush v{meta['version']} Shadowrocket（注：不支持 h2mux；relay 链式需在 App 内手动给节点设置转发）",
        "# 逐条复制下面链接导入（ss:// / vless:// Reality / hysteria2://），或用 sub-base64.txt 订阅导入：",
    ]
    lines += uris
    return "\n".join(lines) + "\n"


def render_loon(meta):
    udp_s = "true" if meta["udp"] else "false"
    lines = [f"# WindRush v{meta['version']} Loon 片段（注：Loon 不支持 h2mux）"]
    if extra_note(meta):
        lines.append(extra_note(meta).rstrip("\n"))
    lines.append("[Proxy]")
    for n in meta["nodes"]:
        lines.append(
            f"{n['name']} = Shadowsocks, {meta['host']}, {n['port']}, {n['method']}, "
            f"\"{n['password']}\", udp={udp_s}, fast-open=true"
        )
    names = ", ".join(n["name"] for n in meta["nodes"])
    if names:
        lines += ["", "[Proxy Group]", f"⚡ 风驰 = select, {names}"]
    return "\n".join(lines) + "\n"


def render_qx(meta):
    return (
        f"# WindRush v{meta['version']} Quantumult X 说明\n"
        "# [注意] Quantumult X 当前不支持 Shadowsocks-2022 (2022-blake3-aes-128-gcm) 与 h2mux。\n"
        "# 如需在 QX 上使用，请等待 v2.0.0 的 Trojan / SS-AEAD 兼容入口，或在 iOS 上改用 Shadowrocket / Surge / Stash / Sing-box。\n"
        + extra_note(meta)
    )


ALL = {
    "flclash": "flclash-override.js",
    "verge": "clash-verge-override.js",
    "mihomo": "mihomo-proxies.yaml",
    "singbox": "sing-box-client.json",
    "surge": "surge.conf",
    "shadowrocket": "shadowrocket.conf",
    "loon": "loon.conf",
    "qx": "qx.conf",
    "uris": "uris.txt",
    "sub": "sub-base64.txt",
}


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--clients")]
    clients = "all"
    for a in sys.argv[1:]:
        if a.startswith("--clients="):
            clients = a.split("=", 1)[1]
    if len(args) != 2:
        sys.exit("usage: gen_clients.py <nodes.json> <out_dir> [--clients=all|flclash,verge,...]")
    with open(args[0], encoding="utf-8") as f:
        meta = normalize(json.load(f))
    out_dir = args[1]
    os.makedirs(out_dir, exist_ok=True)

    uris = all_uris(meta)
    contents = {
        "flclash": lambda: render_clash_js(meta, is_verge=False),
        "verge": lambda: render_clash_js(meta, is_verge=True),
        "mihomo": lambda: render_mihomo_yaml(meta),
        "singbox": lambda: render_singbox_client(meta),
        "surge": lambda: render_surge(meta),
        "shadowrocket": lambda: render_shadowrocket(meta, uris),
        "loon": lambda: render_loon(meta),
        "qx": lambda: render_qx(meta),
        "uris": lambda: "\n".join(uris) + "\n",
        "sub": lambda: base64.b64encode(("\n".join(uris) + "\n").encode()).decode() + "\n",
    }
    wanted = list(ALL) if clients == "all" else [c.strip() for c in clients.split(",") if c.strip()]
    for key in wanted:
        if key not in ALL:
            sys.exit(f"unknown client: {key} (choose from {','.join(ALL)})")
        path = os.path.join(out_dir, ALL[key])
        with open(path, "w", encoding="utf-8") as f:
            f.write(contents[key]())
        os.chmod(path, 0o600)
    print("generated: " + ", ".join(ALL[k] for k in wanted))


if __name__ == "__main__":
    main()
