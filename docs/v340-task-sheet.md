# WindRush 每日改进任务单 2026-12-28

## Chen 原话/目标
风驰每天都要改进：和 agy 讨论一个真实改进点（治本提速/易用性/探测覆盖/文档），落地测试发新版本，README 全局同步。无真实改进不硬凑版本，汇报当日结论。博客 Threads 不自动发帖。脚本保持两分组通用多机场。

## 现状 v3.3.1（204 项测试全过；已实测复现的真问题）
proxy-providers 型订阅完全不被覆写脚本识别，全仓 grep `proxy-providers` 零命中。
复现（node 跑 client/flclash-override.js）：订阅 proxies=[]、节点全在
proxy-providers.airportA、原分组 use:["airportA"] 时输出：
- 🔗 前置中转 proxies 只有 ["⚡ 自动"]，没有任何真实前置节点；
- ⚡ 自动 url-test 池 = ["DIRECT"] —— relay 模式静默退化为直连 VPS，
  中转被绕过且用户无任何提示（VPS 直连不通/慢时表现为风驰节点全挂/变慢）；
- 🚀 节点选择不含 provider 节点，机场节点在任何组里都选不到。
这类订阅很常见：多机场用户用 proxy-providers 合并、不少机场直接下发
provider 型配置。v3.3.0 宣称「通用多机场」在此形态下不成立。

## Muse 初步方案（请 agy 审/改）
覆写脚本三处同步（client/flclash + client/clash-verge + gen_clients.py 模板）：
1. 收集 provider 名：config["proxy-providers"] 的键中，被原分组 use 引用过的；
   原分组带 include-all-providers/include-all 时取全部键；去重保序。
2. 🚀 节点选择：proxies 不变 + use=providers + exclude-filter=信息节点正则
   （filter 只作用于 provider 节点，不影响 proxies 里的风驰节点）。
3. relay 时 🔗 前置中转：proxies=["⚡ 自动",...transitNames] + use + exclude-filter；
   ⚡ 自动：use=providers + exclude-filter 信息正则，proxies=内联池；
   若无内联真实节点则 proxies 省略/为空，绝不放 DIRECT（否则 url-test 测
   VPS 探针 DIRECT 可能最快、静默绕过中转）；无 provider 时行为与 v3.3.1 完全一致。
4. ⚡ 自动对 provider 节点不做香港/亚太地区 filter（覆写时看不到 provider
   节点名与数量，filter 匹配为空会产生空组；url-test 本就是测到 VPS 探针的
   真实延迟选最快）。内联池地区规则保持 v3.3.1 不变。
5. direct 模式：只给 🚀 加 use，不建前置组（与现行一致）。

## 约束
- 只留两个可见组 🚀 节点选择 + 🔗 前置中转（⚡自动 hidden），通用多机场。
- ES5 覆写脚本（FlClash const main / Verge function main），三处同步。
- 向后兼容：无 provider 的订阅输出与 v3.3.1 逐字一致；不改服务端端口/密码/协议。
- 不自动发博客/Threads；Chen 手机脚本另行同步补丁但不替他应用。

## 请 agy 指挥
1. 主题是否成立、值得发版吗？版本号 v3.4.0（新覆盖）还是 v3.3.2（修复）？
2. provider 收集规则：只取被 use 引用的，还是全部键？未被引用但已定义的
   provider 算不算用户意图？include-all 形态如何处理？
3. ⚡ 自动不做地区 filter、只 exclude 信息节点的取舍是否成立？探测量
   （每 180s 测全部 provider 节点到 VPS 探针）有无更优解（如 interval、
   lazy、expected-status）？空组风险还有哪些形态？
4. exclude-filter 正则与内联 infoRe 同步的写法（Go RE2 语法注意点：
   (?i) 前缀、emoji、反引号分隔多正则）给出可直接落地的字符串。
5. 验收标准与回滚。
