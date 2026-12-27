# WindRush 每日改进任务单 2026-12-27 晚（Chen：每天改进，先开始）

## Chen 原话/目标
风驰每天都要改进：和 agy 讨论一个真实改进点（治本提速/易用性/探测覆盖/文档），落地测试发新版本，README 全局同步。无真实改进不硬凑版本。博客 Threads 不自动发帖。脚本保持两分组通用多机场。

## 现状 v3.3.0（已实测复现的三个真问题，同一主题：两分组映射治本）
1. 嵌套分组映射失效：订阅原分组常引用分组（如 广告拦截→[🚫拦截组]→[REJECT]、国内直连→[中转组,DIRECT]）。现 groupMap 只看 og.proxies[0] 是否 DIRECT/REJECT，嵌套时全映射到 🚀 节点选择。实测 rules 变为 ads→🚀、GEOIP CN→🚀，直接违背 v3.3.0 宣称「国内不绕海外、广告不走住宅」。
2. 前置自动池排除单个香港：pool = hk>=2?hk : near>=2?near : all。实测 1 香港+2 日本+1 美国 → ⚡自动池只有日本，香港被排除（到 VPS 往往最快）。
3. Mihomo YAML 重名组：relay+多风驰节点时 render_mihomo_yaml 生成两个同名「⚡ 自动」url-test 组（一个测风驰节点、一个测前置），mihomo 重名报错/行为未定义。另 mihomo yaml 仍写 tfo:true，与治本版去 TFO 不一致；sing-box/Surge tolerance 50 与其余 40 不一致。
4. README 漂移：默认表 tolerance 写 50（实际 40）、FlClash 步骤仍写旧组名「⚡ 前置自动优选(到VPS)」、参数表探针路径写随机 /p/xxxx（实际固定 /generate_204）、check 示例 /p/xxxx。QUICKSTART 同样旧组名。

## 约束
- 只留两个可见组 🚀 节点选择 + 🔗 前置中转（⚡自动 hidden），通用多机场，不绑单一机场结构。
- ES5 覆写脚本（FlClash const main / Verge function main），gen_clients.py 生成器与 client/ 模板三处同步。
- 向后兼容：单层分组订阅行为不变；版本号按语义化（修复=v3.3.1）。
- 不改服务端端口/密码/协议；不自动发博客/Threads。

## 请 agy 指挥
1. 上述主题是否成立、是否值得发 v3.3.1，还是有更高收益的单点？
2. 嵌套分组递归解析设计：如何判定一个原分组本质是 DIRECT/REJECT/主组（看首选项递归？看是否含 DIRECT/REJECT？名称关键词兜底？防环？深度上限？）给出可直接落地的判定规则与伪代码，兼顾「广告组首选 REJECT 次选 DIRECT」「国内组首选 DIRECT」「代理组含 DIRECT 兜底但本质代理」等常见形态，避免误判把代理组映射成 DIRECT 导致泄漏/不可用。
3. 前置池修正规则（hk+near 合并？阈值？）。
4. Mihomo YAML 两分组正确形态（relay 多节点时 ⚡自动归谁、🚀 里放什么；direct 多节点时如何）。
5. 验收标准与回滚。
