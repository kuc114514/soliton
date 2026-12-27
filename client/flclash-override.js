// ===== 风驰 WindRush 配置区（仅修改此处） =====
var MODE = "relay"; // "relay"=经前置中转自动优选 | "direct"=直连VPS
var VPS = "__VPS_IP__";
var PROBE_PORT = 18080; // 仅 relay 模式使用
var CLIENT_MUX = true; // 高丢包改 false 关 smux 防队头阻塞（v2.0 --client-mux off）
var NODES = [
  { name: "⚡ 风驰落地", port: 9080, password: "__PASSWORD_9080__" },
  // relay 回环出口按需取消注释：
  // , { name: "⚡ 风驰出口2", port: 9081, password: "__PASSWORD_9081__" }
];
// =================================================

const main = (config) => {
  var i, j;
  var names = [];
  for (i = 0; i < NODES.length; i++) names.push(NODES[i].name);
  config["unified-delay"] = true;
  config["tcp-concurrent"] = true;
  config["keep-alive-interval"] = 15;
  config["keep-alive-idle"] = 60;
  if (!config.proxies) config.proxies = [];
  if (!config["proxy-groups"]) config["proxy-groups"] = [];
  var original = [];
  for (i = 0; i < config.proxies.length; i++) {
    var keep = true;
    for (j = 0; j < names.length; j++) if (config.proxies[i].name === names[j]) keep = false;
    if (keep) original.push(config.proxies[i]);
  }
  var nodes = [];
  for (i = 0; i < NODES.length; i++) {
    var n = NODES[i];
    var p = { name: n.name, type: "ss", server: VPS, port: n.port, cipher: "2022-blake3-aes-128-gcm", password: n.password, udp: true, tfo: true, smux: CLIENT_MUX ? { enabled: true, protocol: "h2mux", "max-connections": 4, "min-streams": 4, padding: false, "only-tcp": true } : { enabled: false } };
    if (MODE === "relay") p["dialer-proxy"] = "✈️ 前置中转";
    nodes.push(p);
  }
  config.proxies = nodes.concat(original);
  if (MODE === "relay") {
    var transitNames = [];
    for (i = 0; i < original.length; i++) transitNames.push(original[i].name);
    var groups = [
      { name: "⚡ 前置自动优选(到VPS)", type: "url-test", url: "http://" + VPS + ":" + PROBE_PORT + "/generate_204", interval: 180, tolerance: 50, proxies: transitNames },
      { name: "✈️ 前置中转", type: "select", proxies: ["⚡ 前置自动优选(到VPS)"].concat(transitNames) }
    ];
    var kept = [];
    for (i = 0; i < config["proxy-groups"].length; i++) {
      var g = config["proxy-groups"][i].name;
      if (g !== "✈️ 前置中转" && g !== "⚡ 前置自动优选(到VPS)") kept.push(config["proxy-groups"][i]);
    }
    config["proxy-groups"] = kept.concat(groups);
  }
  if (config["proxy-groups"].length > 0) {
    var first = config["proxy-groups"][0];
    if (!first.proxies) first.proxies = [];
    first.proxies = names.concat(first.proxies);
  }
  return config;
};
