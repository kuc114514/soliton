#!/usr/bin/env python3
"""Soliton L3: render all client configs from canonical nodes.json (stdlib only).

Accepts v1.1 nodes.json (no schema_version/chain/endpoints), v1.2
(schema_version "1.2" with chain/endpoints) and v1.3 (schema_version "1.3"
with protocols: ss2022 entries + optional VLESS-Reality / Hysteria2 nodes)
and v2.0 (schema_version "2.0": client_mux / srs_routing switches, hy2
brutal up_mbps/down_mbps + port_hop). Old nodes.json renders as before.
With multiple entry nodes, mihomo/sing-box outputs gain a url-test group.
Surge/Loon/QX fragments do not export Reality/Hysteria2 (noted in-file).

Usage: gen_clients.py <nodes.json> <out_dir> [--clients all|flclash,verge,mihomo,singbox,surge,shadowrocket,loon,qx,uris,sub]
"""
import base64
import copy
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
    cm = meta.get("client_mux", "auto")
    if isinstance(cm, bool):  # legacy boolean: true was old installer default -> auto (relay off, stop-loss)
        import sys as _s; print("WARN legacy boolean client_mux mapped to auto/off; set string 'on' to force mux on relay", file=_s.stderr)
        cm = "auto" if cm else "off"
    elif cm is None:
        cm = "auto"
    elif isinstance(cm, str) and cm.strip().lower() in ("auto", "on", "off", "true", "false"):
        cm = {"true": "auto", "false": "off"}.get(cm.strip().lower(), cm.strip().lower())
    else:
        raise SystemExit(f"bad client_mux: {cm!r} (auto|on|off)")
    meta["client_mux"] = cm
    meta.setdefault("srs_routing", False)
    for n in meta.get("nodes", []):
        n.setdefault("method", "2022-blake3-aes-128-gcm")
    return meta


def effective_mux(meta):
    cm = meta.get("client_mux", "auto")
    if cm == "auto":
        return meta.get("mode") != "relay"
    return cm == "on"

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
    # port hopping rides in the authority: host:443,20000-30000
    # (brutal bandwidth has no standard URI field; mihomo/sing-box files carry it)
    ports = f"{h['port']},{h['port_hop']}" if h.get("port_hop") else str(h["port"])
    return (f"hysteria2://{pw}@{fmt_host_url(host)}:{ports}/?{q}"
            f"#{urllib.parse.quote(h['name'], safe='')}")


def hy2_mihomo_extra(h):
    """mihomo/clash hysteria2 tuning fields (brutal + port hopping)."""
    extra = {}
    if h.get("up_mbps"):
        extra["up"] = f"{h['up_mbps']} Mbps"
    if h.get("down_mbps"):
        extra["down"] = f"{h['down_mbps']} Mbps"
    if h.get("port_hop"):
        extra["ports"] = h["port_hop"]
        extra["hop-interval"] = 30
    return extra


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
        proxy.update(hy2_mihomo_extra(h))
        extra.append(proxy)
    extra_js = json.dumps(extra, ensure_ascii=False, indent=2)
    return f"""// ===== Soliton 孤波 v{meta['version']} 配置区 =====
var MODE = {json.dumps(meta['mode'])};
var VPS = {json.dumps(meta['host'])};
var PROBE_URL = {json.dumps(probe_url)};
var UDP = {udp_js};
var CLIENT_MUX = {json.dumps(meta["client_mux"])}; // auto: relay关smux direct开
var LAMINAR_MODE = "safe"; // Soliton Laminar v3.6.4: safe=默认纯SS防负优化; laminar3=鼠象分层实验
var QUIC_MODE = "allow"; // allow / reject-media(流媒体UDP443回退TCP)
var NODES = [
{nodes_js}
];
var EXTRA = {extra_js};
// =================================================

{sig}
  var names = NODES.map(function (n) {{ return n.name; }}).concat(EXTRA.map(function (n) {{ return n.name; }}));
  config["unified-delay"] = true;
  config["tcp-concurrent"] = true;
  config["keep-alive-interval"] = 15;
  config["keep-alive-idle"] = 15;
  config.proxies = config.proxies || [];
  config["proxy-groups"] = config["proxy-groups"] || [];
  var effectiveMux = CLIENT_MUX === "auto" ? MODE !== "relay" : CLIENT_MUX === "on";
  var laminar3 = LAMINAR_MODE === "laminar3";
  var generatedNames = {{}};
  NODES.forEach(function (n) {{
    generatedNames[n.name] = 1;
    for (var k = 1; k <= 3; k++) generatedNames[n.name + " ·" + k] = 1;
  }});
  var original = config.proxies.filter(function (p) {{ return !generatedNames[p.name]; }});
  // Soliton Laminar v3.6.4 鼠象分层: 主节点默认纯SS(relay)/单池4槽(direct),象流直通;
  // laminar3 首节点派生鼠流预热池,仅精确交互白名单经开关组入池。宽槽位克隆已废弃。
  var nodes = [], mousePoolName = null;
  NODES.forEach(function (n) {{
    var p = {{ name: n.name, type: "ss", server: VPS, port: n.port, cipher: "2022-blake3-aes-128-gcm", password: n.password, udp: UDP, smux: effectiveMux ? {{ enabled: true, protocol: "h2mux", "max-connections": 4, "min-streams": 1, padding: false, "only-tcp": true }} : {{ enabled: false }} }};
    if (MODE === "relay") p["dialer-proxy"] = "🔗 前置中转";
    nodes.push(p);
  }});
  if (laminar3 && NODES.length) {{
    var mn = NODES[0]; mousePoolName = mn.name + " ·鼠流池";
    var mp = {{ name: mousePoolName, type: "ss", server: VPS, port: mn.port, cipher: "2022-blake3-aes-128-gcm", password: mn.password, udp: false, smux: {{ enabled: true, protocol: "h2mux", "max-connections": 4, "min-streams": 1, padding: false, "only-tcp": true }} }};
    if (MODE === "relay") mp["dialer-proxy"] = "🔗 前置中转";
    nodes.push(mp);
  }}
  // 通用多机场：过滤信息节点、跨机场重名去重、香港优先、亚太含香港、否则全部自动选池
  var INFO_PATTERN = "剩余|到期|过期|官网|套餐|流量|重置|客服|群组|公告|订阅|expire|traffic|remaining|official|website|notice";
  var infoRe = new RegExp(INFO_PATTERN, "i");
  var hkRe = /香港|港|HK|Hong\\s?Kong|🇭🇰/i;
  var nearRe = /日本|东京|大阪|JP|Japan|Tokyo|Osaka|新加坡|狮城|SG|Singapore|台湾|台北|TW|Taiwan|Taipei|韩国|首尔|KR|Korea|Seoul|🇯🇵|🇸🇬|🇹🇼|🇰🇷/i;
  var seen = {{}}, transitNames = [], hkNames = [], nearNames = [];
  for (var gn in generatedNames) seen[gn] = 1;
  original.forEach(function (p) {{
    var nm = p.name;
    if (!nm || infoRe.test(nm)) return;
    if (seen[nm]) {{ var k = 2; while (seen[nm + " #" + k]) k++; nm = nm + " #" + k; p.name = nm; }}
    seen[nm] = 1; transitNames.push(nm);
    if (hkRe.test(nm)) hkNames.push(nm); else if (nearRe.test(nm)) nearNames.push(nm);
  }});
  var asiaNear = hkNames.concat(nearNames);
  var poolNames = hkNames.length >= 2 ? hkNames : (asiaNear.length >= 2 ? asiaNear : transitNames);
  if (poolNames.length === 0) poolNames = ["DIRECT"];
  config.proxies = nodes.concat(EXTRA).concat(original);
  // proxy-providers 型订阅（v3.4.0）：节点不在 proxies 里、靠分组 use 引用；
  // 不注入 use 时前置池只剩 DIRECT、中转被静默绕过。收集被原分组 use 引用的
  // provider（过滤悬空引用），include-all* 或无任何引用时取全部已定义 provider。
  var providerNames = [];
  var pp = config["proxy-providers"];
  if (pp && typeof pp === "object") {{
    var allProviders = [], seenProvider = {{}};
    for (var pk in pp) {{
      if (Object.prototype.hasOwnProperty.call(pp, pk) && pp[pk] && typeof pp[pk] === "object") allProviders.push(pk);
    }}
    var includeAll = false;
    config["proxy-groups"].forEach(function (og) {{
      if (!og) return;
      if (og["include-all-providers"] || og["include-all"]) includeAll = true;
      if (Array.isArray(og.use)) og.use.forEach(function (u) {{
        if (allProviders.indexOf(u) !== -1 && !seenProvider[u]) {{ seenProvider[u] = 1; providerNames.push(u); }}
      }});
    }});
    if (includeAll || providerNames.length === 0) providerNames = allProviders;
  }}
  var excludeFilter = "(?i)" + INFO_PATTERN;
  // 只留两个可见组：🚀 节点选择（全部节点）+ 🔗 前置中转（⚡自动/手动）
  // exclude-filter 只作用于 use 引用的 provider 节点，不影响 proxies 里的Soliton/内联节点；
  // ⚡ 自动对 provider 不做地区 filter（看不到节点名，filter 为空会成空组），
  // url-test 测到 VPS 探针的真实延迟选最快；有 provider 且无内联节点时不放 DIRECT。
  var mainGroup = {{ name: "🚀 节点选择", type: "select", proxies: names.concat(MODE === "relay" ? ["🔗 前置中转", "DIRECT"] : ["DIRECT"]) }};
  if (providerNames.length) {{ mainGroup.use = providerNames; mainGroup["exclude-filter"] = excludeFilter; }}
  var groups = [mainGroup];
  if (laminar3 && mousePoolName) groups.push({{ name: "⚡ 鼠流实验", type: "select", proxies: ["🚀 节点选择", mousePoolName] }});
  if (MODE === "relay") {{
    var frontGroup = {{ name: "🔗 前置中转", type: "select", proxies: ["⚡ 自动"].concat(transitNames) }};
    var autoGroup = {{ name: "⚡ 自动", type: "url-test", url: PROBE_URL, interval: 180, tolerance: 40, timeout: 2500, lazy: false, hidden: true, proxies: poolNames }};
    if (providerNames.length) {{
      frontGroup.use = providerNames; frontGroup["exclude-filter"] = excludeFilter;
      autoGroup.use = providerNames; autoGroup["exclude-filter"] = excludeFilter;
      if (transitNames.length === 0) delete autoGroup.proxies;
    }}
    groups.push(frontGroup);
    groups.push(autoGroup);
  }}
  // 订阅原分组移除：直连组->DIRECT、拦截组->REJECT、其余->主组，避免国内绕海外/广告走住宅
  var groupMap = {{}};
  var builtins = {{ "DIRECT": 1, "REJECT": 1, "REJECT-DROP": 1, "PASS": 1, "COMPATIBLE": 1 }};
  // 嵌套分组递归判定本质（agy 设计 v3.3.1）：拓扑优先，不按组名猜、不因含 DIRECT 判直连；
  // 非组名=真实节点判 PROXY 不顺延；环/超深 fail-safe 回主组，宁走代理不误放直连。
  var groupByName = {{}}, memo = {{}};
  config["proxy-groups"].forEach(function (og) {{ if (og && og.name) groupByName[og.name] = og; }});
  function hasOwn(o, k) {{ return Object.prototype.hasOwnProperty.call(o, k); }}
  function normBuiltin(nm) {{
    var u = String(nm).toUpperCase().split(" ").join("");
    if (u === "DIRECT") return "DIRECT";
    if (u === "REJECT" || u === "REJECT-DROP") return "REJECT";
    if (u === "PASS") return "PASS";
    return null;
  }}
  function resolveTarget(nm, depth, visiting) {{
    var b = normBuiltin(nm);
    if (b) return b;
    if (!hasOwn(groupByName, nm)) return "PROXY";
    if (hasOwn(memo, nm)) return memo[nm];
    if (depth >= 8 || hasOwn(visiting, nm)) return "PROXY";
    var grp = groupByName[nm];
    var list = Array.isArray(grp.proxies) ? grp.proxies : [];
    var hasUse = Array.isArray(grp.use) && grp.use.length > 0;
    var gType = String(grp.type || "select").toLowerCase();
    if (list.length === 0) {{ var er = hasUse ? "PROXY" : "EMPTY"; memo[nm] = er; return er; }}
    visiting[nm] = 1;
    var res = "EMPTY", hitCycle = false, j, sub, unified = null;
    if (gType === "url-test" || gType === "load-balance") {{
      if (hasUse) res = "PROXY";
      else {{
        for (j = 0; j < list.length; j++) {{
          if (!list[j] || list[j] === nm) continue;
          if (hasOwn(visiting, list[j])) {{ hitCycle = true; res = "PROXY"; break; }}
          sub = resolveTarget(list[j], depth + 1, visiting);
          if (sub === "EMPTY") continue;
          if (sub === "PROXY") {{ res = "PROXY"; break; }}
          if (unified === null) unified = sub;
          else if (unified !== sub) {{ res = "PROXY"; break; }}
        }}
        if (res === "EMPTY" && unified !== null) res = unified;
      }}
    }} else {{
      for (j = 0; j < list.length; j++) {{
        if (!list[j] || list[j] === nm) continue;
        if (hasOwn(visiting, list[j])) {{ hitCycle = true; res = "PROXY"; break; }}
        sub = resolveTarget(list[j], depth + 1, visiting);
        if (sub === "EMPTY") continue;
        res = sub; break;
      }}
      if (res === "EMPTY" && hasUse) res = "PROXY";
    }}
    delete visiting[nm];
    if (!hitCycle) memo[nm] = res;
    return res;
  }}
  config["proxy-groups"].forEach(function (og) {{
    if (!og || !og.name) return;
    if (og.name === "🚀 节点选择" || og.name === "🔗 前置中转" || og.name === "⚡ 自动" || og.name === "⚡ 鼠流实验" || og.name === "WindRush-KeepWarm" || generatedNames[og.name]) return;
    var kind = resolveTarget(og.name, 0, {{}});
    groupMap[og.name] = (kind === "DIRECT" || kind === "REJECT" || kind === "PASS") ? kind : "🚀 节点选择";
  }});
  original.forEach(function (p) {{
    if (p["dialer-proxy"] && groupMap[p["dialer-proxy"]]) delete p["dialer-proxy"];
  }});
  function fixRule(rule) {{
    var parts = String(rule).split(",");
    if (parts[0] === "SUB-RULE") return rule;
    var idx = parts.length - 1;
    while (idx > 0 && (parts[idx] === "no-resolve" || parts[idx] === "src")) idx--;
    if (parts[0] === "MATCH") idx = 1;
    if (idx >= 0 && groupMap[parts[idx]] && !builtins[parts[idx]]) parts[idx] = groupMap[parts[idx]];
    return parts.join(",");
  }}
  if (config.rules) config.rules = config.rules.map(fixRule);
  // 不屏蔽 QUIC：only-tcp 已让 UDP/QUIC 原生放行；顺手清除旧版注入的 UDP443 拒绝规则
  var quicRule = "AND,((NETWORK,UDP),(DST-PORT,443)),REJECT";
  config.rules = (config.rules || []).filter(function (r) {{ return r !== quicRule; }});
  if (config["sub-rules"]) {{
    for (var key in config["sub-rules"]) {{
      if (config["sub-rules"][key]) config["sub-rules"][key] = config["sub-rules"][key].map(fixRule);
    }}
  }}
  config["proxy-groups"] = groups;
  config.rules = (config.rules || []).filter(function (r) {{
    var rs = String(r);
    return rs.indexOf(",⚡ 鼠流实验") < 0 && rs.indexOf("·鼠流池") < 0 &&
      !(rs.indexOf("AND,((NETWORK,UDP),(DST-PORT,443),(OR,") === 0 && rs.slice(-7) === ",REJECT");
  }});
  var head = [];
  if (QUIC_MODE === "reject-media") head.push("AND,((NETWORK,UDP),(DST-PORT,443),(OR,((DOMAIN-SUFFIX,googlevideo.com),(DOMAIN-SUFFIX,youtube.com),(DOMAIN-SUFFIX,ytimg.com),(DOMAIN-SUFFIX,ggpht.com),(DOMAIN,youtubei.googleapis.com),(DOMAIN-SUFFIX,youtu.be)))),REJECT");
  if (laminar3 && mousePoolName) {{
    var mouseExact = ["github.com", "api.github.com", "news.ycombinator.com", "stackoverflow.com"];
    for (var mi = 0; mi < mouseExact.length; mi++) head.push("AND,((NETWORK,TCP),(DOMAIN," + mouseExact[mi] + ")),⚡ 鼠流实验");
  }}
  config.rules = head.concat(config.rules);
  if (!config.rules.some(function (r) {{ return String(r).indexOf("MATCH,") === 0; }})) config.rules.push("MATCH,🚀 节点选择");
  return config;
}};
"""


def render_mihomo_yaml(meta):
    lines = [f"# Soliton v{meta['version']} Mihomo/ClashMeta/Stash/OpenClash proxies",
             "# Soliton Laminar v3.6.4 鼠象分层：默认safe纯SS、鼠流池默认关且不生成（实测关掉就好）；--laminar on 才生成鼠流预热池+⚡鼠流实验开关组(默认跟随主组)",
             "proxies:"]
    udp_s = "true" if meta["udp"] else "false"
    laminar = bool(meta.get("laminar", False))  # laminar3 鼠流池实验,默认关
    yaml_nodes = list(meta["nodes"])
    if laminar and yaml_nodes:
        mn = dict(yaml_nodes[0]); mn["name"] = mn["name"] + " ·鼠流池"; mn["_mouse"] = True
        yaml_nodes.append(mn)
    for n in yaml_nodes:
      for clone_idx in [0]:
        cname = n["name"]
        lines.append(f"  - name: {json.dumps(cname, ensure_ascii=False)}")
        lines.append("    type: ss")
        lines.append(f"    server: {json.dumps(meta['host'])}")
        lines.append(f"    port: {n['port']}")
        lines.append(f"    cipher: {n['method']}")
        lines.append(f"    password: {json.dumps(n['password'])}")
        lines.append(f"    udp: {'false' if n.get('_mouse') else udp_s}")
        if n.get("_mouse") or effective_mux(meta):
            lines.append("    smux: { enabled: true, protocol: h2mux, max-connections: 4, min-streams: 1, padding: false, only-tcp: true }")
        else:
            lines.append("    smux: { enabled: false }  # 高丢包关 mux（--client-mux off），避免队头阻塞")
        if meta["mode"] == "relay":
            lines.append('    dialer-proxy: "🔗 前置中转"')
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
        if h.get("up_mbps"):
            lines.append(f'    up: "{h["up_mbps"]} Mbps"  # brutal 客户端上行，填真实带宽 80-90%，填虚高反降速')
        if h.get("down_mbps"):
            lines.append(f'    down: "{h["down_mbps"]} Mbps"  # brutal 客户端下行，同上')
        if h.get("port_hop"):
            lines.append(f'    ports: "{h["port_hop"]}"  # 端口跳跃，服务端需 REDIRECT 全段到 hy2 端口')
            lines.append("    hop-interval: 30")
    # 两分组（agy 设计 v3.3.1）：可见组只有 🚀 节点选择 + 🔗 前置中转；
    # ⚡ 自动恒为前置池（relay）或Soliton 出口池（direct），relay 多节点另加隐藏 ⚡ 节点自动，绝不重名。
    names = ", ".join(json.dumps(n, ensure_ascii=False) for n in all_names(meta))
    multi = len(all_names(meta)) > 1
    relay = meta["mode"] == "relay"
    auto_name = "⚡ 节点自动" if relay else "⚡ 自动"
    main_proxies = f'["{auto_name}", {names}]' if multi else f"[{names}]"
    groups = [
        '  - name: "🚀 节点选择"',
        "    type: select",
        f"    proxies: {main_proxies}",
    ]
    if relay:
        groups += [
            '  - name: "🔗 前置中转"',
            "    type: select",
            '    proxies: ["⚡ 自动"]  # 手动选前置时把节点名加到 ⚡ 自动 后面',
            '  - name: "⚡ 自动"',
            "    type: url-test",
            f"    url: {json.dumps(probe_url(meta))}",
            "    interval: 180",
            "    tolerance: 40",
            "    timeout: 2500",
            "    lazy: false",
            "    hidden: true",
            "    proxies: []  # 填入你的前置中转节点名，或改用 use: [provider]",
        ]
    if multi:
        groups += [
            f'  - name: "{auto_name}"',
            "    type: url-test",
            '    url: "https://www.gstatic.com/generate_204"',
            "    interval: 180",
            "    tolerance: 40",
            "    timeout: 2500",
            "    lazy: false",
            "    hidden: true",
            f"    proxies: [{names}]",
        ]
    if laminar and meta["nodes"]:
        mouse = json.dumps(meta["nodes"][0]["name"] + " ·鼠流池", ensure_ascii=False)
        groups += [
            '  - name: "⚡ 鼠流实验"',
            "    type: select",
            f'    proxies: ["🚀 节点选择", {mouse}]  # 默认跟随主组零撕裂,手动切池才实验',
        ]
    lines += ["proxy-groups:"] + groups
    if meta["srs_routing"]:
        final = "🚀 节点选择"
        lines += [
            "",
            "# ===== SRS 分流片段（--srs-routing on）：国内直连、其余走 Soliton =====",
            "# 本文件是 proxies 片段，不直接覆盖你的 rules；把下面注释行取消注释",
            "# 合并进主配置（需 geodata: geodata-mode: true 并备好 geoip/geosite 数据），",
            "# 或用 rule-providers 订阅 .mrs 规则集后把 GEOSITE/GEOIP 换成 RULE-SET。",
            "# rules:",
            "#   - GEOSITE,cn,DIRECT",
            "#   - GEOIP,cn,DIRECT,no-resolve",
            "#   - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
            f"#   - MATCH,{final}",
        ]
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
        }
        if effective_mux(meta):
            ob["multiplex"] = {"enabled": True, "protocol": "h2mux",
                               "max_connections": 4, "min_streams": 1, "padding": False}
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
        ob = {"type": "hysteria2", "tag": h["name"], "server": meta["host"],
              "server_port": h["port"], "password": h["password"], "tls": tls}
        if h.get("up_mbps"):
            ob["up_mbps"] = h["up_mbps"]      # brutal, client perspective
        if h.get("down_mbps"):
            ob["down_mbps"] = h["down_mbps"]
        if h.get("port_hop"):
            lo, hi = h["port_hop"].split("-", 1)
            ob["server_ports"] = [f"{lo}:{hi}"]
            ob["hop_interval"] = h.get("hop_interval") or "30s"
        outbounds.append(ob)
    if len(all_names(meta)) > 1:
        names = all_names(meta)
        outbounds = [
            {"type": "selector", "tag": "windrush-select",
             "outbounds": ["windrush-auto"] + names, "default": "windrush-auto"},
            {"type": "urltest", "tag": "windrush-auto", "outbounds": names,
             "url": probe_url(meta), "interval": "3m", "tolerance": 40},
        ] + outbounds
    doc = {
        "_comment": f"Soliton v{meta['version']} sing-box/Nekoray/HomeProxy outbounds "
                    "(relay mode: define your transit outbound with tag 'transit-select')",
        "outbounds": outbounds,
    }
    if meta["srs_routing"]:
        final = "windrush-select" if len(all_names(meta)) > 1 else all_names(meta)[0]
        doc["outbounds"] = outbounds + [{"type": "direct", "tag": "direct"}]
        doc["_comment"] += ("; SRS routing on: geosite-cn/geoip-cn direct + fakeip DNS "
                            "(sing-box >= 1.12 dns format; replace the DoH placeholder "
                            "server below with your preferred resolver)")
        doc["dns"] = {
            "servers": [
                {"type": "https", "tag": "remote-doh", "server": "dns.google",
                 "detour": final},
                {"type": "local", "tag": "local"},
                {"type": "fakeip", "tag": "fakeip",
                 "inet4_range": "198.18.0.0/15", "inet6_range": "fc00::/18"},
            ],
            "rules": [
                {"rule_set": ["geosite-cn"], "server": "local"},
                {"query_type": ["A", "AAAA"], "server": "fakeip"},
            ],
            "final": "remote-doh",
            "strategy": "prefer_ipv4",
        }
        doc["route"] = {
            "rule_set": [
                {"type": "remote", "tag": "geosite-cn", "format": "binary",
                 "url": "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-cn.srs",
                 "download_detour": final, "update_interval": "1d"},
                {"type": "remote", "tag": "geoip-cn", "format": "binary",
                 "url": "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs",
                 "download_detour": final, "update_interval": "1d"},
            ],
            "rules": [
                {"ip_is_private": True, "outbound": "direct"},
                {"rule_set": ["geosite-cn", "geoip-cn"], "outbound": "direct"},
            ],
            "final": final,
            "auto_detect_interface": True,
        }
    return json.dumps(doc, ensure_ascii=False, indent=2) + "\n"


def render_surge(meta):
    probe_url = f"http://{fmt_host_url(meta['host'])}:{meta['probe_port']}{meta['probe_path']}"
    udp_s = "true" if meta["udp"] else "false"
    lines = [
        f"# Soliton v{meta['version']} Surge 5+ 片段（注：Surge 不支持 h2mux，仍享受内核调优与 204 真实 RTT 优选）",
    ] + ([extra_note(meta).rstrip("\n")] if extra_note(meta) else []) + [
        "[Proxy]",
    ]
    for n in meta["nodes"]:
        # Surge fields are comma-separated with no documented escaping:
        # a comma/newline password would inject fields. Skip + say so.
        if any(c in n["password"] for c in (",", "\n", "\r")) or n["password"] != n["password"].strip():
            lines.append(f"# [跳过] {n['name']}: 密码含逗号/换行/首尾空格，Surge 片段无法安全表达，请改用其他客户端或换密码")
            continue
        extra = ", underlying-proxy=🔗 前置中转" if meta["mode"] == "relay" else ""
        lines.append(
            f"{n['name']} = ss, {meta['host']}, {n['port']}, encrypt-method={n['method']}, "
            f"password={n['password']}, udp-relay={udp_s}{extra}"
        )
    if meta["mode"] == "relay":
        lines += [
            "",
            "[Proxy Group]",
            f"⚡ 自动 = url-test, policy-path=YOUR_TRANSIT_SUB_URL, url={probe_url}, interval=180, tolerance=40",
            "🔗 前置中转 = select, ⚡ 自动",
        ]
    return "\n".join(lines) + "\n"


def render_shadowrocket(meta, uris):
    lines = [
        f"# Soliton v{meta['version']} Shadowrocket（注：不支持 h2mux；relay 链式需在 App 内手动给节点设置转发）",
        "# 逐条复制下面链接导入（ss:// / vless:// Reality / hysteria2://），或用 sub-base64.txt 订阅导入：",
    ]
    lines += uris
    return "\n".join(lines) + "\n"


def render_loon(meta):
    udp_s = "true" if meta["udp"] else "false"
    lines = [f"# Soliton v{meta['version']} Loon 片段（注：Loon 不支持 h2mux）"]
    if extra_note(meta):
        lines.append(extra_note(meta).rstrip("\n"))
    lines.append("[Proxy]")
    kept = []
    for n in meta["nodes"]:
        # Loon password is a quoted field; quote/backslash/newline would
        # break out of it. Skip + say so instead of emitting a broken line.
        if any(c in n["password"] for c in ('"', "\\", "\n", "\r")):
            lines.append(f"# [跳过] {n['name']}: 密码含引号/反斜杠/换行，Loon 片段无法安全表达，请改用其他客户端或换密码")
            continue
        kept.append(n)
        lines.append(
            f"{n['name']} = Shadowsocks, {meta['host']}, {n['port']}, {n['method']}, "
            f"\"{n['password']}\", udp={udp_s}, fast-open=true"
        )
    names = ", ".join(n["name"] for n in kept)
    if names:
        lines += ["", "[Proxy Group]", f"⚡ Soliton = select, {names}"]
    return "\n".join(lines) + "\n"


def render_qx(meta):
    return (
        f"# Soliton v{meta['version']} Quantumult X 说明\n"
        "# [注意] Quantumult X 当前不支持 Shadowsocks-2022 (2022-blake3-aes-128-gcm) 与 h2mux。\n"
        "# Trojan 兼容入口已明确不做（协议层近天花板，理由见 README 路线图）；iOS 上请改用 Shadowrocket / Surge / Stash / Sing-box。\n"
        + extra_note(meta)
    )


def render_share(nodes, fmt):
    """One-time share rendering: single source of truth (windrush share delegates here).

    fmt: clash|singbox|uri. Returns (body_bytes, content_type).
    """
    meta = normalize(copy.deepcopy(nodes))
    if fmt == "uri":
        return ("\n".join(all_uris(meta)) + "\n").encode(), "text/plain; charset=utf-8"
    if fmt == "singbox":
        return render_singbox_client(meta).encode(), "application/json"
    if fmt == "clash":
        return render_mihomo_yaml(meta).encode(), "text/yaml; charset=utf-8"
    raise ValueError(f"bad share format: {fmt}")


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
