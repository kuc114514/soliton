// ===== 风驰 WindRush 配置区（仅修改此处） =====
var MODE = "relay"; // "relay"=经前置中转 | "direct"=直连VPS
var VPS = "__VPS_IP__";
var PROBE_PORT = 18080;
var CLIENT_MUX = true; // 高丢包改 false
var NODES = [
  { name: "⚡ 风驰落地", port: 9080, password: "__PASSWORD_9080__" },
  // , { name: "⚡ 风驰出口2", port: 9081, password: "__PASSWORD_9081__" }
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
  var original = config.proxies.filter(function (p) { return names.indexOf(p.name) === -1; });
  var nodes = NODES.map(function (n) {
    var p = { name: n.name, type: "ss", server: VPS, port: n.port, cipher: "2022-blake3-aes-128-gcm", password: n.password, udp: true, smux: CLIENT_MUX ? { enabled: true, protocol: "h2mux", "max-connections": 4, "min-streams": 1, padding: false, "only-tcp": true } : { enabled: false } };
    if (MODE === "relay") p["dialer-proxy"] = "🔗 前置中转";
    return p;
  });
  // 通用多机场：过滤信息节点、跨机场重名去重、香港>亚太>全部自动选池
  var infoRe = /剩余|到期|过期|官网|套餐|流量|重置|客服|群组|公告|订阅|expire|traffic|remaining|official|website|notice/i;
  var hkRe = /香港|港|HK|Hong\s?Kong|🇭🇰/i;
  var nearRe = /日本|东京|大阪|JP|Japan|Tokyo|Osaka|新加坡|狮城|SG|Singapore|台湾|台北|TW|Taiwan|Taipei|韩国|首尔|KR|Korea|Seoul|🇯🇵|🇸🇬|🇹🇼|🇰🇷/i;
  var seen = {}, transitNames = [], hkNames = [], nearNames = [];
  original.forEach(function (p) {
    var nm = p.name;
    if (!nm || infoRe.test(nm)) return;
    if (seen[nm]) { var k = 2; while (seen[nm + " #" + k]) k++; nm = nm + " #" + k; p.name = nm; }
    seen[nm] = 1; transitNames.push(nm);
    if (hkRe.test(nm)) hkNames.push(nm); else if (nearRe.test(nm)) nearNames.push(nm);
  });
  var poolNames = hkNames.length >= 2 ? hkNames : (nearNames.length >= 2 ? nearNames : transitNames);
  if (poolNames.length === 0) poolNames = ["DIRECT"];
  config.proxies = nodes.concat(original);
  // 只留两个可见组：🚀 节点选择（全部节点）+ 🔗 前置中转（⚡自动/手动）
  var groups = [{ name: "🚀 节点选择", type: "select", proxies: names.concat(MODE === "relay" ? ["🔗 前置中转", "DIRECT"] : ["DIRECT"]) }];
  if (MODE === "relay") {
    groups.push({ name: "🔗 前置中转", type: "select", proxies: ["⚡ 自动"].concat(transitNames) });
    groups.push({ name: "⚡ 自动", type: "url-test", url: "http://" + VPS + ":" + PROBE_PORT + "/generate_204", interval: 180, tolerance: 40, timeout: 2500, lazy: false, hidden: true, proxies: poolNames });
  }
  // 订阅原分组移除：直连组->DIRECT、拦截组->REJECT、其余->主组，避免国内绕海外/广告走住宅
  var groupMap = {};
  var builtins = { "DIRECT": 1, "REJECT": 1, "REJECT-DROP": 1, "PASS": 1, "COMPATIBLE": 1 };
  config["proxy-groups"].forEach(function (og) {
    var first = (og.proxies && og.proxies.length) ? og.proxies[0] : "";
    if (first === "DIRECT") groupMap[og.name] = "DIRECT";
    else if (first === "REJECT" || first === "REJECT-DROP") groupMap[og.name] = first;
    else groupMap[og.name] = "🚀 节点选择";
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
  if (config["sub-rules"]) {
    for (var key in config["sub-rules"]) {
      if (config["sub-rules"][key]) config["sub-rules"][key] = config["sub-rules"][key].map(fixRule);
    }
  }
  config["proxy-groups"] = groups;
  return config;
}
