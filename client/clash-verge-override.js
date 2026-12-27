// ===== 风驰 WindRush 配置区（仅修改此处） =====
var MODE = "relay"; // "relay"=经前置中转自动优选 | "direct"=直连VPS
var VPS = "__VPS_IP__";
var PROBE_PORT = 18080;
var NODES = [
  { name: "⚡ 风驰落地", port: 9080, password: "__PASSWORD_9080__" },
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
    if (MODE === "relay") p["dialer-proxy"] = "✈️ 前置中转";
    return p;
  });
  config.proxies = nodes.concat(original);
  if (MODE === "relay") {
    var infoRe = /剩余|到期|过期|官网|套餐|流量|重置|客服|公告|订阅|expire|traffic|remaining|official|notice/i;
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
    var groups = [
      { name: "⚡ 前置自动优选(到VPS)", type: "url-test", url: "http://" + VPS + ":" + PROBE_PORT + "/generate_204", interval: 180, tolerance: 40, timeout: 2500, lazy: false, proxies: poolNames },
      { name: "✈️ 前置中转", type: "select", proxies: ["⚡ 前置自动优选(到VPS)"].concat(transitNames) }
    ];
    config["proxy-groups"] = config["proxy-groups"].filter(function (g) {
      return g.name !== "✈️ 前置中转" && g.name !== "⚡ 前置自动优选(到VPS)";
    }).concat(groups);
  }
  if (config["proxy-groups"].length > 0) {
    var first = config["proxy-groups"][0];
    first.proxies = names.concat(first.proxies || []);
  }
  return config;
}
