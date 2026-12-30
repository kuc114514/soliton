// ===== Soliton 孤波配置区（仅修改此处） =====
var MODE = "relay"; // "relay"=经前置中转 | "direct"=直连VPS
var VPS = "__VPS_IP__";
var PROBE_PORT = 18080;
var CLIENT_MUX = "auto"; // auto: relay默认关smux(实测170vs210负优化) direct单池4槽; "on"强制开/"off"关
var LAMINAR_MODE = "safe"; // Soliton Laminar 孤波层流 v3.6.4: safe=默认纯SS防负优化; laminar3=鼠象分层实验(鼠流白名单走预热池,象流直通不劫持)
var QUIC_MODE = "allow"; // allow=不屏蔽QUIC; reject-media=仅拒流媒体域UDP443回退TCP(链式UDP黑洞时用)
var NODES = [
  { name: "⚡ Soliton 落地", port: 9080, password: "__PASSWORD_9080__" },
  // , { name: "⚡ Soliton 出口2", port: 9081, password: "__PASSWORD_9081__" }
];
// =================================================

function main(config, profileName) {
  var names = NODES.map(function (n) { return n.name; });
  config["unified-delay"] = true;
  config["tcp-concurrent"] = true;
  config["keep-alive-interval"] = 15;
  config["keep-alive-idle"] = 15;
  config.proxies = config.proxies || [];
  config["proxy-groups"] = config["proxy-groups"] || [];
  var effectiveMux = CLIENT_MUX === "auto" ? MODE !== "relay" : (CLIENT_MUX === "on" || CLIENT_MUX === true);
  var laminar3 = LAMINAR_MODE === "laminar3";
  var generatedNames = {};
  NODES.forEach(function (n) {
    generatedNames[n.name] = 1;
    for (var k = 1; k <= 3; k++) generatedNames[n.name + " ·" + k] = 1;
    generatedNames[n.name + " ·鼠流池"] = 1;
  });
  var original = config.proxies.filter(function (p) { return !generatedNames[p.name]; });
  // Soliton Laminar v3.6.4 鼠象分层: 主节点默认纯SS(relay)/单池4槽(direct),象流直通不劫持;
  // laminar3 时首节点派生鼠流预热池(4槽h2mux,only-tcp),仅精确交互白名单经开关组入池。
  // 宽槽位克隆经中转晚高峰实测负优化已废弃,严禁 max-streams。
  var nodes = [], mousePoolName = null;
  NODES.forEach(function (n) {
    var p = { name: n.name, type: "ss", server: VPS, port: n.port, cipher: "2022-blake3-aes-128-gcm", password: n.password, udp: true, smux: effectiveMux ? { enabled: true, protocol: "h2mux", "max-connections": 4, "min-streams": 1, padding: false, "only-tcp": true } : { enabled: false } };
    if (MODE === "relay") p["dialer-proxy"] = "🔗 前置中转";
    nodes.push(p);
  });
  if (laminar3 && NODES.length) {
    var mn = NODES[0]; mousePoolName = mn.name + " ·鼠流池";
    var mp = { name: mousePoolName, type: "ss", server: VPS, port: mn.port, cipher: "2022-blake3-aes-128-gcm", password: mn.password, udp: false, smux: { enabled: true, protocol: "h2mux", "max-connections": 4, "min-streams": 1, padding: false, "only-tcp": true } };
    if (MODE === "relay") mp["dialer-proxy"] = "🔗 前置中转";
    nodes.push(mp);
  }
  // 通用多机场：过滤信息节点、跨机场重名去重、香港优先、亚太含香港、否则全部自动选池
  var INFO_PATTERN = "剩余|到期|过期|官网|套餐|流量|重置|客服|群组|公告|订阅|expire|traffic|remaining|official|website|notice";
  var infoRe = new RegExp(INFO_PATTERN, "i");
  var hkRe = /香港|港|HK|Hong\s?Kong|🇭🇰/i;
  var nearRe = /日本|东京|大阪|JP|Japan|Tokyo|Osaka|新加坡|狮城|SG|Singapore|台湾|台北|TW|Taiwan|Taipei|韩国|首尔|KR|Korea|Seoul|🇯🇵|🇸🇬|🇹🇼|🇰🇷/i;
  var seen = {}, transitNames = [], hkNames = [], nearNames = [];
  for (var gn in generatedNames) seen[gn] = 1;
  original.forEach(function (p) {
    var nm = p.name;
    if (!nm || infoRe.test(nm)) return;
    if (seen[nm]) { var k = 2; while (seen[nm + " #" + k]) k++; nm = nm + " #" + k; p.name = nm; }
    seen[nm] = 1; transitNames.push(nm);
    if (hkRe.test(nm)) hkNames.push(nm); else if (nearRe.test(nm)) nearNames.push(nm);
  });
  var asiaNear = hkNames.concat(nearNames);
  var poolNames = hkNames.length >= 2 ? hkNames : (asiaNear.length >= 2 ? asiaNear : transitNames);
  if (poolNames.length === 0) poolNames = ["DIRECT"];
  config.proxies = nodes.concat(original);
  // proxy-providers 型订阅（v3.4.0）：节点不在 proxies 里、靠分组 use 引用；
  // 不注入 use 时前置池只剩 DIRECT、中转被静默绕过。收集被原分组 use 引用的
  // provider（过滤悬空引用），include-all* 或无任何引用时取全部已定义 provider。
  var providerNames = [];
  var pp = config["proxy-providers"];
  if (pp && typeof pp === "object") {
    var allProviders = [], seenProvider = {};
    for (var pk in pp) {
      if (Object.prototype.hasOwnProperty.call(pp, pk) && pp[pk] && typeof pp[pk] === "object") allProviders.push(pk);
    }
    var includeAll = false;
    config["proxy-groups"].forEach(function (og) {
      if (!og) return;
      if (og["include-all-providers"] || og["include-all"]) includeAll = true;
      if (Array.isArray(og.use)) og.use.forEach(function (u) {
        if (allProviders.indexOf(u) !== -1 && !seenProvider[u]) { seenProvider[u] = 1; providerNames.push(u); }
      });
    });
    if (includeAll || providerNames.length === 0) providerNames = allProviders;
  }
  var excludeFilter = "(?i)" + INFO_PATTERN;
  // 只留两个可见组：🚀 节点选择（全部节点）+ 🔗 前置中转（⚡自动/手动）
  // exclude-filter 只作用于 use 引用的 provider 节点，不影响 proxies 里的Soliton/内联节点；
  // ⚡ 自动对 provider 不做地区 filter（看不到节点名，filter 为空会成空组），
  // url-test 测到 VPS 探针的真实延迟选最快；有 provider 且无内联节点时不放 DIRECT。
  var mainGroup = { name: "🚀 节点选择", type: "select", proxies: names.concat(MODE === "relay" ? ["🔗 前置中转", "DIRECT"] : ["DIRECT"]) };
  if (providerNames.length) { mainGroup.use = providerNames; mainGroup["exclude-filter"] = excludeFilter; }
  var groups = [mainGroup];
  if (laminar3 && mousePoolName) groups.push({ name: "⚡ 鼠流实验", type: "select", proxies: ["🚀 节点选择", mousePoolName] }); // 默认跟随主组零撕裂,手动切池才实验
  if (MODE === "relay") {
    var frontGroup = { name: "🔗 前置中转", type: "select", proxies: ["⚡ 自动"].concat(transitNames) };
    var autoGroup = { name: "⚡ 自动", type: "url-test", url: "http://" + VPS + ":" + PROBE_PORT + "/generate_204", interval: 180, tolerance: 40, timeout: 2500, lazy: false, hidden: true, proxies: poolNames };
    if (providerNames.length) {
      frontGroup.use = providerNames; frontGroup["exclude-filter"] = excludeFilter;
      autoGroup.use = providerNames; autoGroup["exclude-filter"] = excludeFilter;
      if (transitNames.length === 0) delete autoGroup.proxies;
    }
    groups.push(frontGroup);
    groups.push(autoGroup);
  }
  // 订阅原分组移除：直连组->DIRECT、拦截组->REJECT、其余->主组，避免国内绕海外/广告走住宅
  var groupMap = {};
  var builtins = { "DIRECT": 1, "REJECT": 1, "REJECT-DROP": 1, "PASS": 1, "COMPATIBLE": 1 };
  // 嵌套分组递归判定本质（agy 设计 v3.3.1）：拓扑优先，不按组名猜、不因含 DIRECT 判直连；
  // 非组名=真实节点判 PROXY 不顺延；环/超深 fail-safe 回主组，宁走代理不误放直连。
  var groupByName = {}, memo = {};
  config["proxy-groups"].forEach(function (og) { if (og && og.name) groupByName[og.name] = og; });
  function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
  function normBuiltin(nm) {
    var u = String(nm).toUpperCase().split(" ").join("");
    if (u === "DIRECT") return "DIRECT";
    if (u === "REJECT" || u === "REJECT-DROP") return "REJECT";
    if (u === "PASS") return "PASS";
    return null;
  }
  function resolveTarget(nm, depth, visiting) {
    var b = normBuiltin(nm);
    if (b) return b;
    if (!hasOwn(groupByName, nm)) return "PROXY";
    if (hasOwn(memo, nm)) return memo[nm];
    if (depth >= 8 || hasOwn(visiting, nm)) return "PROXY";
    var grp = groupByName[nm];
    var list = Array.isArray(grp.proxies) ? grp.proxies : [];
    var hasUse = Array.isArray(grp.use) && grp.use.length > 0;
    var gType = String(grp.type || "select").toLowerCase();
    if (list.length === 0) { var er = hasUse ? "PROXY" : "EMPTY"; memo[nm] = er; return er; }
    visiting[nm] = 1;
    var res = "EMPTY", hitCycle = false, j, sub, unified = null;
    if (gType === "url-test" || gType === "load-balance") {
      if (hasUse) res = "PROXY";
      else {
        for (j = 0; j < list.length; j++) {
          if (!list[j] || list[j] === nm) continue;
          if (hasOwn(visiting, list[j])) { hitCycle = true; res = "PROXY"; break; }
          sub = resolveTarget(list[j], depth + 1, visiting);
          if (sub === "EMPTY") continue;
          if (sub === "PROXY") { res = "PROXY"; break; }
          if (unified === null) unified = sub;
          else if (unified !== sub) { res = "PROXY"; break; }
        }
        if (res === "EMPTY" && unified !== null) res = unified;
      }
    } else {
      for (j = 0; j < list.length; j++) {
        if (!list[j] || list[j] === nm) continue;
        if (hasOwn(visiting, list[j])) { hitCycle = true; res = "PROXY"; break; }
        sub = resolveTarget(list[j], depth + 1, visiting);
        if (sub === "EMPTY") continue;
        res = sub; break;
      }
      if (res === "EMPTY" && hasUse) res = "PROXY";
    }
    delete visiting[nm];
    if (!hitCycle) memo[nm] = res;
    return res;
  }
  config["proxy-groups"].forEach(function (og) {
    if (!og || !og.name) return;
    if (og.name === "🚀 节点选择" || og.name === "🔗 前置中转" || og.name === "⚡ 自动" || og.name === "⚡ 鼠流实验" || og.name === "WindRush-KeepWarm" || generatedNames[og.name]) return;
    var kind = resolveTarget(og.name, 0, {});
    groupMap[og.name] = (kind === "DIRECT" || kind === "REJECT" || kind === "PASS") ? kind : "🚀 节点选择";
  });
  original.forEach(function (p) {
    if (p["dialer-proxy"] && groupMap[p["dialer-proxy"]]) delete p["dialer-proxy"];
  });
  function fixRule(rule) {
    var parts = String(rule).split(",");
    if (parts[0] === "SUB-RULE") return rule;
    var idx = parts.length - 1;
    while (idx > 0 && (parts[idx] === "no-resolve" || parts[idx] === "src")) idx--;
    if (parts[0] === "MATCH") idx = 1;
    if (idx >= 0 && groupMap[parts[idx]] && !builtins[parts[idx]]) parts[idx] = groupMap[parts[idx]];
    return parts.join(",");
  }
  if (config.rules) config.rules = config.rules.map(fixRule);
  // 不屏蔽 QUIC：only-tcp 已让 UDP/QUIC 原生放行；顺手清除旧版注入的 UDP443 拒绝规则
  var quicRule = "AND,((NETWORK,UDP),(DST-PORT,443)),REJECT";
  config.rules = (config.rules || []).filter(function (r) { return r !== quicRule; });
  if (config["sub-rules"]) {
    for (var key in config["sub-rules"]) {
      if (config["sub-rules"][key]) config["sub-rules"][key] = config["sub-rules"][key].map(fixRule);
    }
  }
  config["proxy-groups"] = groups;
  // Laminar 规则幂等重建: 清历史注入,再按开关注入(白名单精确域/QUIC开关)
  config.rules = (config.rules || []).filter(function (r) {
    var rs = String(r);
    return rs.indexOf(",⚡ 鼠流实验") < 0 && rs.indexOf("·鼠流池") < 0 &&
      !(rs.indexOf("AND,((NETWORK,UDP),(DST-PORT,443),(OR,") === 0 && rs.slice(-7) === ",REJECT");
  });
  var head = [];
  if (QUIC_MODE === "reject-media") head.push("AND,((NETWORK,UDP),(DST-PORT,443),(OR,((DOMAIN-SUFFIX,googlevideo.com),(DOMAIN-SUFFIX,youtube.com),(DOMAIN-SUFFIX,ytimg.com),(DOMAIN-SUFFIX,ggpht.com),(DOMAIN,youtubei.googleapis.com),(DOMAIN-SUFFIX,youtu.be)))),REJECT");
  if (laminar3 && mousePoolName) {
    var mouseExact = ["github.com", "api.github.com", "news.ycombinator.com", "stackoverflow.com"];
    for (var mi = 0; mi < mouseExact.length; mi++) head.push("AND,((NETWORK,TCP),(DOMAIN," + mouseExact[mi] + ")),⚡ 鼠流实验");
  }
  config.rules = head.concat(config.rules);
  if (!config.rules.some(function (r) { return String(r).indexOf("MATCH,") === 0; })) config.rules.push("MATCH,🚀 节点选择");
  return config;
}
