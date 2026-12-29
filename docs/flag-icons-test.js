const fs = require("fs");
const src = fs.readFileSync(process.env.HOME + "/workspace/your_files/clash-scripts/flclash-override-final.js", "utf8");
const main = eval(src + "\nmain;");
let pass = 0, fail = 0;
function ok(cond, label) { if (cond) { pass++; } else { fail++; console.log("FAIL:", label); } }
function run(names, extra) {
  const cfg = {
    proxies: names.map(n => ({ name: n, type: "ss", server: "1.2.3.4", port: 443 })),
    "proxy-groups": [{ name: "Proxy", type: "select", proxies: names.slice() }],
    rules: ["MATCH,Proxy"]
  };
  if (extra) extra(cfg);
  return main(JSON.parse(JSON.stringify(cfg)));
}
function transit(out) { return out["proxy-groups"].find(g => g.name === "🔗 前置中转").proxies.slice(1); }
function expectFlag(name, flag) {
  const t = transit(run([name]))[0];
  ok(flag ? t === flag + " " + name : t === name, `${name} -> ${t} (want ${flag || "原样"})`);
}
[["香港01","🇭🇰"],["HK-02","🇭🇰"],["Japan Tokyo","🇯🇵"],["US-LA","🇺🇸"],["洛杉矶","🇺🇸"],
 ["Singapore","🇸🇬"],["狮城","🇸🇬"],["台湾台北","🇹🇼"],["韩国首尔","🇰🇷"],["英国伦敦","🇬🇧"],
 ["德国法兰克福","🇩🇪"],["荷兰阿姆斯特丹","🇳🇱"],["加拿大多伦多","🇨🇦"],["澳大利亚悉尼","🇦🇺"],
 ["印度孟买","🇮🇳"],["泰国曼谷","🇹🇭"],["越南河内","🇻🇳"],["马来西亚","🇲🇾"],["菲律宾","🇵🇭"],
 ["印尼雅加达","🇮🇩"],["俄罗斯","🇷🇺"],["土耳其","🇹🇷"],["迪拜","🇦🇪"],["瑞士","🇨🇭"],
 ["瑞典","🇸🇪"],["意大利","🇮🇹"],["西班牙","🇪🇸"],["巴西","🇧🇷"],["广港01","🇭🇰"],
 ["沪日02","🇯🇵"],["深美01","🇺🇸"],["港03","🇭🇰"],["[日]04","🇯🇵"],["美-A","🇺🇸"],
 ["台1","🇹🇼"],["韩 02","🇰🇷"],["澳门01","🇲🇴"],["US-CA-01","🇺🇸"],["CA-SanJose-01","🇺🇸"],
 ["CA-01","🇨🇦"],["印度尼西亚01","🇮🇩"],["中国香港01","🇭🇰"],["中国台湾01","🇹🇼"],
 ["美西01","🇺🇸"],["美国 CN2 GIA","🇺🇸"],["hk01","🇭🇰"],["jp-tokyo-01","🇯🇵"],
 // agy blocker1: 噪声词紧贴汉字 / Madrid
 ["香港IEPL","🇭🇰"],["新加坡CN2","🇸🇬"],["深港IEPL","🇭🇰"],["东京VIP","🇯🇵"],
 ["洛杉矶CN2","🇺🇸"],["英国BGP","🇬🇧"],["德国NAT","🇩🇪"],["Madrid01","🇪🇸"],
 // agy blocker2: 国内入口+出口代码
 ["深圳-HK-01","🇭🇰"],["上海-JP-01","🇯🇵"],["广州-SG-01","🇸🇬"],["北京-US-01","🇺🇸"],
 ["杭州-TW-01","🇹🇼"],["北京01","🇨🇳"],["CN-01","🇨🇳"],["NRT-01","🇯🇵"],["SIN-01","🇸🇬"]
].forEach(([n,f]) => expectFlag(n,f));
["IEPL-01","IPLC-02","BGP-03","CN2-GIA-01","NAT-01","NO.1-专线","Plus-01","Online-01",
 "My-Node-01","Free-01","Lite-01","高速加速01","新节点01","平台专线01","完美节点01",
 "每日高速01","⚡ 极速专线01","VIP-Node-01","欧洲-01","🇯🇵东京","🇭🇰 香港01",
 "[IEPL] 🇭🇰 香港01","香港 🇭🇰 01"
].forEach(n => expectFlag(n, ""));
const out1 = run(["香港01","狮城02","东京03","🇯🇵大阪","剩余流量：500GB","套餐到期：2026-12-31"]);
const mainGroup = out1["proxy-groups"].find(g => g.name === "🚀 节点选择");
ok(out1["proxy-groups"].filter(g => !g.hidden).length === 2, "可见组=2");
ok(mainGroup.proxies.length === 18, "主组16+前置+DIRECT");
ok(mainGroup.proxies[0] === "🇺🇸 [加速] 落地主线", "落地旗");
ok(mainGroup.proxies.includes("🌐 [加速] URnetwork·家宽"), "URnetwork 🌐");
ok(mainGroup.proxies.includes("🇭🇰 [兜底] kookeey·港原版"), "kookeey港旗");
const own = out1.proxies.filter(p => /\[(加速|兜底)\]/.test(p.name));
ok(own.length === 16, "自有16");
ok(own.filter(p => p.smux).every(p => p.smux["max-streams"] === 4), "smux max-streams 4");
const auto = out1["proxy-groups"].find(g => g.name === "⚡ 自动");
ok(auto.tolerance === 100, "tolerance 100");
ok(out1.rules[0] === "AND,((NETWORK,UDP),(DST-PORT,443)),REJECT", "QUIC REJECT");
ok(JSON.stringify(auto.proxies) === JSON.stringify(["🇭🇰 香港01","🇸🇬 狮城02","🇯🇵 东京03","🇯🇵大阪"]), "亚太池");
ok(!transit(out1).some(n => /剩余|到期/.test(n)), "信息节点过滤");
const outHk2 = run(["香港01","香港02","东京01"]);
ok(JSON.stringify(outHk2["proxy-groups"].find(g=>g.name==="⚡ 自动").proxies) ===
   JSON.stringify(["🇭🇰 香港01","🇭🇰 香港02"]), "HK>=2纯香港池");
const outAsia = run(["香港01","东京01","洛杉矶01"]);
ok(JSON.stringify(outAsia["proxy-groups"].find(g=>g.name==="⚡ 自动").proxies) ===
   JSON.stringify(["🇭🇰 香港01","🇯🇵 东京01"]), "亚太池含单香港");
const dupT = transit(run(["香港01","香港01","🇭🇰 香港01"]));
ok(new Set(dupT).size === 3, "去重无重名 " + dupT);
const outChain = run(["香港01","东京01"], cfg => {
  cfg.proxies[1]["dialer-proxy"] = "香港01";
  cfg.rules = ["DOMAIN,example.com,香港01","MATCH,Proxy"];
});
ok(outChain.proxies.find(p => p.name === "🇯🇵 东京01")["dialer-proxy"] === "🇭🇰 香港01", "dialer跟随");
ok(outChain.rules.includes("DOMAIN,example.com,🇭🇰 香港01"), "规则跟随");
// agy blocker3: 同名有旗 dialer 不被 #2 劫持
const dupFlag = run(["🇭🇰 香港 01","🇭🇰 香港 01","东京01"], cfg => {
  cfg.proxies[2]["dialer-proxy"] = "🇭🇰 香港 01";
});
ok(dupFlag.proxies.find(p=>p.name==="🇯🇵 东京01")["dialer-proxy"] === "🇭🇰 香港 01", "同名有旗dialer不劫持");
// agy blocker4: NRT 分池 double-run
const nrt1 = run(["NRT-01","香港01","香港02"]);
ok(JSON.stringify(nrt1) === JSON.stringify(main(JSON.parse(JSON.stringify(nrt1)))), "NRT double-run幂等");
const once = run(["香港01","Japan Tokyo","⚡ 专线01","🇯🇵东京","剩余流量：500GB"]);
ok(JSON.stringify(once) === JSON.stringify(main(JSON.parse(JSON.stringify(once)))), "幂等 double-run");
const legacy = run(["[加速] 落地主线","香港01"]);
ok(legacy.proxies.filter(p => p.name.includes("落地主线")).length === 1, "旧无旗不重复");
ok(run([])["proxy-groups"].find(g=>g.name==="⚡ 自动").proxies[0] === "DIRECT", "空订阅池DIRECT");

[["ID-01","🇮🇩"],["ID01","🇮🇩"],["NO-01","🇳🇴"],["HKG-01","🇭🇰"],["ICN-01","🇰🇷"],["TPE-01","🇹🇼"]
].forEach(([n,f]) => expectFlag(n,f));
expectFlag("Node-01","");
expectFlag("未知节点","");
const pool1 = run(["HKG-01","ICN-01","SIN-01","TPE-01","洛杉矶01"]);
ok(JSON.stringify(pool1) === JSON.stringify(main(JSON.parse(JSON.stringify(pool1)))), "五旗分池double-run幂等");
console.log(`\n${pass} pass, ${fail} fail`);
process.exit(fail ? 1 : 0);
