# Changelog

本项目遵循 [语义化版本](https://semver.org/lang/zh-CN/)：`主版本.次版本.修订号`。
主版本 = 不兼容变更，次版本 = 向后兼容新功能，修订号 = 向后兼容修复。

## v3.6.5 — 修正首字节计时与连接复用统计

- `soliton bench` / `windrush bench`：首字节与完整响应耗时分开统计；响应正文按 64 KiB 分块读取，不再一次性载入整个文件。非 2xx 或检测到正文截断的请求不计为成功。
- 仅真实复用才记录热测；显式关闭时跳过，静默断开时记热测失败，不自动重连充当热样本。首次地址建连失败时在同一 TCP 超时预算内尝试后续地址。
- 恢复仓库 `server/windrush` 的可执行位。补充本地 HTTP 回归，加入发布工作流。
- 升级：保留原统计字段；新报告带 `timing=http-first-byte-v1`，旧版基线请重新采集。命令、节点、配置、内核和传输默认值不变。**不是公网加速版。** 见 [修订说明](docs/RELEASE-v3.6.5.md)。

## v3.6.4 — 诚实与安全收口（fq 真下发 + 配置事务 + P0 fail-closed）

本版定位是正确性与诚实收口，不宣称新的晚高峰/公网提速：没有新的配对晚高峰 A/B 数据，鼠流池开池仍无可裁决收益（默认关），soak/shadow 数字为离线合成采样实验，probe204 限制模式回环实测更慢故默认关。向后兼容 v3.6.3 的端口/协议/密码；行为变更见下方「升级注意」。

- R8 全量采纳 rebase（Minis GPT-6.3 Astra R8 全部 25 文件改动，基于 v3.6.3；不整包覆盖、逐批 rebase 保留全部 v3.6.4 P0）：① probe204 空闲轮询 0.5s→5s（连接就绪立即唤醒），`--bounded/--max-connections/--idle-timeout` 并发限额默认关、显式 opt-in，安装脚本不自动启用（回环实测限制模式更慢，不作公网结论，见 `docs/probe204.md`）；② soak/shadow 观测采样升级（单调时钟定点采样、流式汇总、timemirror/lens/repeat 离线分析、observer 按存活比例自适应回收），合成 5000 连接离线实验全量换新 P99 71.10→58.49ms，仅采样器实验、非公网加速；③ config_tx 配置事务深审合入（目录锁、stage 预生成+双校验、intent 落盘、逐文件原子发布、失败/SIGKILL 后恢复），受管集含 `relay-target.secret` 与且仅 `lib/gen_clients.py` 同发布同回滚，篡改 intent/符号链接/越界路径拒绝；边界不变：非全系统回滚，不回滚二进制/服务单元/内核参数/已运行进程（见 `docs/r4.md`）。
- 鼠流池默认关强化（实测关掉就好）：三处模板默认 `LAMINAR_MODE="safe"` 时不生成鼠流池节点、「⚡ 鼠流实验」分组与白名单规则（矩阵断言锁定）；晚高峰抽样 safe 230 / laminar3 280 均在兜底 210–370 波动带内未测出差异，开池无可裁决收益，仅显式 `laminar3` + 手动切池才实验。

- 补测三项隔离验收（`tests/test-isolated-v364.py` 74/74 + 矩阵 255/255）：真 upgrade 链路（旧产物→新 upgrade→真 install，fail-closed/幂等/多协议身份保留）、share 无源码树隔离（三格式字节一致、缺失硬失败、mux 矩阵）、特殊字符密码攻防（shell/引号/URI/YAML/前导横线/空格/Unicode 全链路精确往返，哨兵未触发）。补测查出并修三处真缺陷：`config.env` 全字段 `%q` 引用堵 upgrade `source` 注入（target_user 等用户字段）、含换行密码显式拒绝不静默篡改、Surge/Loon 无法安全表达的密码（逗号/引号/反斜杠/换行）跳过并明说不产出字段注入片段。

- P0 新三项（未审领域跳出审查）：`windrush share` 删除第二套渲染器、委托 `gen_clients.render_share` 唯一真相源（安装部署到 conf/lib，找不到硬报错不 fallback），relay/auto 与 off 不再恒开 mux；relay 回环 target 密码落 `relay-target.secret`（0600 原子写，不进 config.env/profile），`target_method/target_user` 进 config.env，upgrade 缺密码/egress 无 remote 时 fail-closed 硬报错；`--mode egress` 无 remote 在 install 与生成器双层硬报错，拒绝静默直连 VPS IP；relay count>1 ss 无密码拒绝占位出口。

- fq 真下发：`tc qdisc replace` 到默认路由网卡 + 实况校验（noqueue/mq 保守跳过不宣称），原 qdisc 记录供 uninstall 还原。此前只写 `default_qdisc`，已存在网卡不生效、体检误报。
- `scripts/doctor.sh` 纯只读实况体检：配置 vs 网卡/内核实况、fq 漂移检测、AES/偷取/连接数，`--json`。
- `scripts/peakbench.sh` 标准测量包（P0 统计诚实化）：n_ok<100 不报 p99（null）、失败样本计入 error_rate 与 penalized 分位、单轮小波动 verdict=INCONCLUSIVE 不伪门禁、硬 FAIL 仅 error_rate>2%/全失败、输出带 meta 元数据。
- `scripts/peakbench.sh` 配对交替实测（Paired A/B，Astra 定案 + agy 复审修正）：`--proxy-b` 启用 ABBA 串行交替（默认 10 轮×每块 10 次、gap 2s、每臂预热 1 次，单臂默认不变），penalized 块 p50 配对差值 `(B-A)/A` 裁决，AB/BA 次序冲突与汇总 p95 尾部恶化一票否决，错误率硬 FAIL 按臂拆明（基准臂崩塌不归罪实验臂），凭据脱敏不进报告/报错，配对 JSON schema_version "2" 且单臂 `--baseline` 拒读。顺手修三处存量缺陷：curl 非零退出却已收到 2xx 时误判成功、参数缺值 `set -u` 崩溃改为 exit 64、重复 `retrans()` 死代码。工具零提速、不改任何默认机制；合成样本自动化验证，**未做真实手机 3 晚高峰配对实测**（协议见 `docs/peakbench-paired.md`，三晚全过才记候选收益）。
- P0 对齐（跳出审查）：生成器 `CLIENT_MUX` 默认 `auto`（relay 关/direct 开，旧布尔 true 映射 auto 止损）、`REMOTE_MUX` 默认 off 且链式出站永不写 `max_streams`；README/PERFORMANCE 不可裁决数字诚实标注（140 低于兜底带、170/230/280 未测出差异），定位保持通用不收窄。
- 窗口分档与 fq 强绑定但默认不搭车：`WR_WINDOW_TIER=1` 显式 opt-in 且 fq 实况确认才按内存抬 cap（≥2G 16MiB/≥8G 32MiB），否则锁 4MiB。晚高峰 A/B 数据扎实前不进默认。

### 升级注意（行为变更）
- `--client-mux` 默认 `on`→`auto`（relay 关、direct 开）、`--remote-mux` 默认 `on`→`off`：relay/链式场景吞吐与延迟形态会变，这是实测负优化后的收口；确需旧行为显式传 `--client-mux on --remote-mux on` 自行 A/B。
- `--mode egress` 无 remote 从「静默直连 VPS IP」改为硬报错（install 与生成器双层）；relay count>1 且 ss 无回环密码拒绝占位出口。升级时若报此错，补 `--remote-targets-file` 或回环密码，不要绕过。
- relay 回环密码迁移到 `relay-target.secret`（0600），不再进 `config.env`/profile；含换行密码显式拒绝。Surge/Loon 无法安全表达的密码跳过生成并明说，改用其他客户端或换密码。
- fq 会真下发到默认路由网卡（noqueue/mq 保守跳过），原 qdisc 记录在案、uninstall 还原；配置事务只回滚受管配置文件，不回滚二进制/服务单元/内核参数/已运行进程（见 `docs/r4.md`）。
- 验证：测试矩阵 255/255、隔离补测 74/74（upgrade/share/特殊字符密码）；未做：真实 systemd/OpenRC、整机掉电、v3.6.4 手机 3 晚高峰配对 A/B（配对工具仅合成样本验证）——不据此宣称提速。

## v3.6.3 — Laminar 鼠象分层（晚高峰实测纠偏）

面向通用用户：默认 safe 纯 SS 防负优化，象流直通不劫持；`LAMINAR_MODE="laminar3"` 仅精确交互白名单（github.com/api.github.com/news.ycombinator.com/stackoverflow.com）经「⚡ 鼠流实验」开关组（默认跟随主组零撕裂）走 4 槽预热池；`QUIC_MODE="reject-media"` 可选治链式 UDP 黑洞。三处模板（FlClash/Clash Verge/gen_clients）同步，服务端补 udp_fragment。

晚高峰同出口实测（Mbps，单设备抽样）：宽槽位克隆 140、单池复用候选 170、兜底 210–370、safe 230、laminar3 280，视频不卡。宽槽位克隆废弃，证据优先。

### 候选迭代记录
- 候选3（未发布）：Chen 实测候选2 打开 YouTube 卡飞。Neon 发掘根因链——测速纯 TCP 与 YouTube QUIC/UDP443+数十路子域是两条路径，9080 SS2022 UDP 经链式前置从未验过（udp_fragment 未开/MTU/机场 UDP）；laminar2 硬编码 googlevideo 劫持致出口撕裂为真 bug。候选3 默认 safe 兜底护航、QUIC 精准开关、laminar3 反向鼠象（白名单入池）、dns 悬空分组修复、幂等清理；服务端模板补 udp_fragment + prefer_ipv4（未部署）。mock 26/26、矩阵 211/211，待手机复测。
- Laminar不放弃改机制：单池4槽170 vs 兜底210（81%）证伪relay下h2mux；默认safe纯SS防负优化，laminar2鼠象分层实验（小流预热池/大流直通），待手机复测未发布。 — Laminar 保守纠偏（候选，未发布，等晚高峰手机复测）

- 手机晚高峰实测证伪 18 槽经中转前置：加速 140 Mbps vs 同出口兜底 370 Mbps（白天 500）。本地直连 A/B 未覆盖中转嵌套拥塞，证据优先，18 宽槽位默认废弃。
- 保守默认：`SOLITON_LAMINAR = false`，无克隆单池 `max-connections: 4 / min-streams: 1`；`true` 仅 lite 对照 3 克隆 × `max-connections: 2`（共 6 槽），relay 慎用、开启前晚高峰实测对比兜底。Mihomo YAML 默认无克隆单池 4 槽，sing-box 客户端 `max_connections: 4`。
- 未发布新版；晚高峰手机中位吞吐 ≥ 兜底 90% 且体感不劣才考虑 v3.6.3。

## v3.6.2 — Soliton Laminar（孤波层流）配置层落地 + v3.6.0 客户端纠偏

向后兼容 v3.6.1，服务端端口/密码/协议零变更；全覆盖底座与 v3.6.0 服务端内核治本项（`tcp_retries2=6`、`initcwnd 16`、4MB 缓冲、砍保温组）全部保留。

### 变更与修复（已实测，默认启用）
- **控制器命名 Soliton Laminar（孤波层流）并落地配置层**（FlClash / Clash Verge 模板 + `gen_clients.py` 三处同步，direct 与 relay 通用）：
  - 每加速出口 3 克隆 + 隐藏 `load-balance (round-robin)` 组，新流轮换分散、老化连接空闲自然排空，长连接不断流、出口 IP 一致、可见组不变；
  - `smux` 宽槽位：`max-connections: 6`、`min-streams: 1`、`only-tcp: true`、`padding: false`（单出口 18 槽，TCP 与 UDP/QUIC 分池），移除 v3.6.0 实测证慢的 `max-streams: 4`（sing-box 客户端同步 `max_connections: 6 / min_streams: 1`；Mihomo YAML 同步克隆轮换）；
  - 覆写脚本顶部 `SOLITON_LAMINAR = true`，改 `false` 退回单池基线（`max-connections: 4`）。
- **纠偏 v3.6.0 客户端参数**：前置 ⚡ 自动恢复 `tolerance: 40`、`interval: 180`、`lazy: false`；移除 UDP443 拒绝规则，不再屏蔽 QUIC/HTTP3，旧规则自动清除。
- **实测证据（mihomo 同链路 A/B）**：空载 P50 `396 → 311 ms`，吞吐 `12.95 → 13.51 Mbps`（无降速），6 大流背压下小流延迟旧 P90 `5001 ms` → 新 max `570–680 ms`。

### 新增实验目录（默认关闭，不接管流量）
- `shadow/`：Laminar 只读影子观测器（/24 脱敏、无写能力）+ α 闭环控制器原型（W = α·C·RTTmin/N，α∈[1.0,1.15]）+ 闭环 A/B（机制级：20Mbps/40ms/2.5MB 深队列交互 P99 `1050 → 49–52 ms`，吞吐损 `0.4–0.7%`，盲区回退 `2.71 s`）。
- `soak/`：真实设备只读长测采样与一条命令回环演示。
- `continuity/`：本地回环双载体活迁移机制原型。

### 诚实边界
- 配置层无法替原版 mihomo 做 per-flow rwnd 调节，物理带宽打满时的上游队列膨胀仍需传输层闭环；
- 实验层为机制级验证，真实设备排队窗口与晚高峰公网长测未完成，过门槛再评估 v3.7.0；
- 底层思想有业界先验（CAKE/CoDel、MPTCP、QUIC migration 等），Soliton 做工程组合、闭环估计与参数标定，不宣称原理发明。

## v3.6.1 — 改名 Soliton 孤波

- 项目由「风驰 WindRush」改名 **Soliton 孤波**（Chen 2026-12-29 选定）：孤立波穿越拥堵介质不畸变、不失速。仓库迁至 `github.com/kuc114514/soliton`，旧 `windrush` 地址由 GitHub 自动重定向，旧一键命令继续可用。
- README/QUICKSTART/VERSIONING/get.sh/客户端模板/生成器横幅全局同步新名与新仓库地址；`get.sh` 新增 `SOLITON_*` 环境变量（优先于 `WINDRUSH_*` 旧变量）。
- 兼容不破坏：`WINDRUSH_*` 变量、`/etc/windrush/` 配置目录、`windrush` CLI/服务名保留，新增 `soliton` CLI 别名；版本号小步 3.6.0→3.6.1，不跳版。

## v3.6.0 — 核心审计整治版

Chen 批评「方案有很多问题，要解决这些问题而不是改莫名其妙的」+ DeepSeek 指出持续 TCP 对话越用越卡。agy 全面审计（docs/agy-core-audit.txt）后 P0 五项落地，砍边缘项：

- **砍掉 v3.5 保温组**：45s 探活不断刷新空闲计时，把 cwnd 塌陷/被机场限速的劣化长连接保活锁死、NAT 映射钉死，是越用越卡直接元凶。闲置连接恢复自然过期重建。
- **smux 有界化**：`max-connections 4/min-streams 1`（无界复用、一条连接可堵全部并发流）→ `max-streams: 4`，单连接最多承载 4 流，丢包队头阻塞波及面 100%→20%（20 并发机制模拟），保留连接复用热 TTFB。
- **半死假活快速失败**：`tcp_retries2 15→6`（有数据在途判死约 13 分钟→约 13 秒）、keepalive 20/5/3、`tcp_fin_timeout 15`、收发缓冲上限 16MB→4MB 防 bufferbloat。
- **晚高峰止抖**：`initcwnd/initrwnd 32→16`（首 RTT 突发 42KB→21KB，防机场 policer 尾部丢包）；前置 url-test `tolerance 40→100、interval 180→300、timeout 3000、max-failed-times 2、lazy: true`，不再为 40ms 抖动反复切换毁在途连接。
- **QUIC 黑洞**：规则顶部拒绝 UDP443，强制 0ms 回退 TCP/H2，消除机场 UDP 不可靠导致的 0.3–3s 回退卡顿。
- 住宅段止损：sing-box direct/socks outbound `connect_timeout: 5s`，死住宅口不拖死请求。
- 诚实上限：热延迟物理地板 180–210ms、住宅 1.5s 四跳串联调参砍不动、机场晚高峰超售只能切机场、mihomo 无连接最大存活时间。测试 211/211。

## v3.5.0 — 隧道保温版

每日改进：与 agy 讨论定版，Muse 落地。向后兼容 v3.4.0，不改服务端端口/密码/协议；`KEEPWARM_INTERVAL = 0` 即完全退回 v3.4.0 行为。

- 真问题：此前只有 ⚡ 自动探「前置 → VPS 探针」，没有探「手机 → 前置 → 风驰节点 → 公网出口」的完整隧道；手机闲置 60–180s 后机场中转/NAT 静默回收 h2mux 长连接，下次打开 App 首包撞冷启动重连（数百 ms 至 1s+），keep-alive 15 只保 TCP 层、保不住中转应用层回收。
- 新增隐藏组 `WindRush-KeepWarm`（覆写脚本三处同步 + Mihomo YAML 生成器）：url-test 穿过风驰节点探 `http://www.gstatic.com/generate_204`，`interval: 45`（小于常见 60–120s 闲置超时）、`timeout: 5000`、`tolerance: 150`、`hidden: true`，关键是 `lazy: false`——隐藏组无规则命中，mihomo 默认 lazy:true 永不测速、等于没加。
- 默认只保温首个风驰节点（成本 O(1)，约 1.5–3 MB/天；全探会让流量/连接数随节点数线性放大、易触机场并发限流），`KEEPWARM_ALL = true` 可保温全部；relay/direct 双模式都加（direct 此前无任何端到端探活）。蜂窝待机耗电敏感者设 `KEEPWARM_INTERVAL = 0` 关闭。
- 不被任何规则/可见组引用，可见组恒为两个（relay）/一个（direct）；探活失败只影响面板延迟显示，不阻断 select 主组选节点。重复执行覆写幂等（同名组只留一个）。
- 另含 CI 修复：release workflow 支持手动触发只跑测试矩阵；测试假进程改 `exec -a`（复制二进制在部分 CI runner 上不可执行）。

## v3.4.0 — proxy-providers 订阅覆盖版

每日改进：与 agy 讨论定版，Muse 落地。向后兼容 v3.3.1，不改服务端端口/密码/协议；无 `proxy-providers` 的订阅覆写输出与 v3.3.1 一致。

- 真问题：节点全在 `proxy-providers`、靠分组 `use` 引用的订阅（多机场合并、Sub-Store 等常见形态）覆写后 🔗 前置中转无真实前置、⚡ 自动池只剩 `DIRECT`，relay 静默退化为直连 VPS 且无提示，机场节点在任何组里都选不到，与「通用多机场」宣称不符（已 node 实测复现）。
- 覆写脚本三处同步（FlClash/Clash Verge 模板 + 生成器）：收集被原分组 `use` 引用的 provider（过滤悬空引用；`include-all-providers`/`include-all` 或无任何引用时取全部已定义 provider），注入 🚀 节点选择 / 🔗 前置中转 / ⚡ 自动的 `use`，并带与内联信息节点同一正则源的 `exclude-filter`（只作用于 provider 节点，不误伤风驰/内联节点）。
- ⚡ 自动对 provider 节点不做香港/亚太地区 filter（覆写时看不到 provider 节点名，filter 命中为空会成空组；url-test 测到 VPS 探针的真实延迟选最快）；有 provider 且无内联真实节点时省略 `proxies`、绝不放 `DIRECT` 兜底。混合订阅（内联+provider）内联地区池与 `use` 并存。
- 边界：provider 远程拉取失败/下发空订阅时静态脚本无法兜底，依赖 provider 本身正常更新；不以注入 DIRECT 冒充可用。

## v3.3.1 — 两分组映射治本版

agy 设计、Muse 落地。每日改进：三个已实测复现的真问题同主题收口，向后兼容 v3.3.0，不改服务端端口/密码/协议。

- 嵌套分组递归判定：订阅原分组引用分组时（如 广告拦截→拦截组→REJECT、国内直连→直连子组→DIRECT）旧版只看首项、全映射到主组，导致广告走住宅、国内绕海外。现按拓扑递归解析本质（select/fallback 按首项递归、url-test/load-balance 全同才判内建、非组名=真实节点判代理不顺延、环/超深 8 fail-safe 回主组、不按组名猜），FlClash/Verge 模板与生成器三处同步。
- 前置自动池不再排除单个香港：池规则改香港≥2 纯香港、否则香港+亚太≥2 用亚太含香港、否则全部（1 香港+2 日本时香港保留在池内）。
- Mihomo YAML 两分组无重名：relay 多节点旧版生成两个同名「⚡ 自动」；现 ⚡ 自动恒为前置池、风驰出口优选改隐藏「⚡ 节点自动」，direct/relay × 单/多节点四象限可见组恒 ≤2；移除残留 `tfo: true`（含 Surge）。
- tolerance 全客户端统一 40（sing-box/Surge 旧为 50）；README/QUICKSTART/VERSIONING 全局同步（旧组名、探针固定路径、容差、路线图顺序）。

## v3.3.0 — 两分组通用脚本版

Chen 实测定版：分组太多不知道怎么选，本版只留两个可见组。

- FlClash/Clash Verge 覆写模板与生成器同步：🚀 节点选择（全部节点一个列表）+ 🔗 前置中转（⚡ 自动隐藏 url-test + 手动选前置）；订阅原分组全部移除，规则按本质映射（直连->DIRECT、拦截->REJECT、其余->主组），国内不绕海外、广告不走住宅。
- 通用多机场：任意订阅自动识别前置，信息节点过滤、跨机场重名去重、香港>亚太>全部自动选池，不绑单一机场命名/结构。
- 治本参数保留：h2mux min-streams 1 抗队头阻塞、keep-alive 15、tcp-concurrent、探针 18080/generate_204、tolerance 40 防震荡毁复用；VPS initcwnd/MSS/保活见 v3.2.1。
- Mihomo YAML/Surge 分组同步两分组命名。向后兼容 v3.2.1 参数。

## v3.2.1 — 治本攻坚中转段版

agy 攻坚、Muse 落地。分流是治标，本版专攻中转段本身；向后兼容 v3.2.0。

- VPS 内核：`initcwnd/initrwnd 32` 首屏多包 1 RTT 灌完、MSS 钳制 1360 消 PMTU 黑洞抖动、双向保活 `tcp_keepalive 30/10/3` 防机场 NAT 回收冷启动。
- h2mux 抗队头阻塞：`min-streams 4→1` 前 4 并发打散独立 TCP；客户端 `keep-alive-idle 15`、去 TFO。
- 通用多机场覆写：自动识别任意订阅前置节点，信息节点过滤、跨机场重名去重、香港>亚太>全部自动选池；url-test `tolerance 40/lazy:false` 防震荡毁连接复用。
- A/B 交替实测（64KB，15+15）：initcwnd 10 中位 399ms → 32 中位 331ms（-17%）。热 TTFB 贴近物理地板，均值空间 15–35ms 明说；真收益在冷启动/P95/首屏。详见 docs/PERFORMANCE.md。

## v3.2.0 — Top3 创造性提速版

agy 设计、Muse 落地。零改服务端、零改节点端口密码，客户端覆写层实现；向后兼容 v3.1.0。

- 分层分流+住宅静态剥离：规则顶部幂等前置注入锁区>大流>静态剥离>亚太直出，锁区绝不近端直出，静态剥离独立组可一键切回住宅，风控域名不剥离。
- 大小流物理隔离：同端口无 smux 大流副本 + 小流 smux max-connections 6/min-streams 2，治队头阻塞。
- 双线热备竞速（诚实近似）：前置双池+fallback 秒切+落地双副本温热 url-test，不用 load-balance；mihomo 无原生 hedged dial 明说。
- 客户端模板 smux 同步 6/2；机制模拟 A/B 三项改善均 >5%，真机以交替实测为准。详见 docs/TOP3.md。

## v3.1.0 — 真实提速验证版

agy 设计、Muse 落地。向后兼容 v3.0.0 全部参数；实验项仍默认关。

- 新增 `windrush bench`：冷连接（新 TCP+TLS）/热连接（复用）TTFB 分开统计，DNS/TCP/TLS 分段耗时，p50/p95，`--target/--runs/--timeout/--json`；`--save before.json` 存基线、`--compare before.json` 前后对比。诚实判定：改善 ≥5% 有效提速，<5% 无显著变化，变慢明确提示叠加负优化建议保持原链路或回退。建议引擎只打印命令建议（DNS>40ms 建议缓存、热连接显著快建议保活、多次失败建议关 mux/换 Hy2），不自动改配置。
- 探测扩展：面板新增 v2ray-agent、宝塔（bt-panel）、1Panel 只读识别；网络能力新增 `has_warp`（WARP/wgcf/wireproxy 出口探测，防重复套娃）；detector schema 升 3.1（仅新增字段）。零凭据原则不变。
- 易用性：`--yes/-y` 非交互（无模式时 auto 直连优先，planner 推荐+安全默认，永不提问）；`--config profile.json` 加载脱敏配置、`--save-config profile.json` 保存（mode/端口/协议/分流/mux 等，绝不存密码），迁移一键复用。
- 文档截图：`scripts/gen_docs_assets.py` 脚本化生成脱敏 SVG（向导/bench 对比/架构，RFC 5737 示例 IP），`--check` 脱敏校验入测试；README 嵌入三图并补 v3.0.0/v3.1.0 路线图。
- 测试矩阵新增 bench/探测扩展/--yes--config/文档资产项。

## v3.0.0 — 全覆盖版（直连优先）

- 优先级：直连加速 > 中转提速 > 指定IP/住宅出口；`get.sh`/向导默认 `--mode auto` 直连优先。
- 新增只读探测引擎 `server/lib/detector.py`：进程/systemd/Docker端口/ss端口/白名单配置元信息，识别 xray/sing-box/ss/vless/reality/hy2/trojan 与 3x-ui/s-ui/Marzban 面板；凭据字段入口丢弃、输出递归清洗，零泄漏审计入测试。
- 新增场景决策 `server/lib/planner.py`：空白直连 S1-A、已有现代节点无损底座 S1-B、传统节点并行升级 S1-C、中转 S2、住宅 S3、软路由 R；端口自动避让，强制不改原配置。
- 新增 `--detect-only`、`--mode auto|egress|router`、`--egress-mode split|global`、`--no-touch-existing`（默认）、`--experimental-v2-egress`（默认关，继承 v2.0.1 实测纠偏）。
- 测试矩阵 151 → 174 项全过（探测/零泄漏/决策树/原配置SHA256零变动/egress/router）。

## [2.0.1] - 2026-12-27

实测纠偏与收口（agy 审查）。作者手机经机场中转实测：v2 实验新出口能用但慢于原加速层（VPS 本地同速）；部署实例未启用 SRS/fakeip/Hy2 标定/端口跳跃，宣传与实测不符，本版对齐。

### 修复
- 服务端 SS 入站 `multiplex` 与远程链式出站 mux 显式补齐 `padding: false`，与客户端 smux 对称，不再依赖内核默认值
- 前置优选 `tolerance` 25 → 50（全部客户端生成器与模板），减少中转抖动下频繁切换、重建复用连接
- 探针取消随机路径：全新安装固定 `18080/generate_204`（升级保留旧路径），消除选路未验证变量

### 文档（诚实标注）
- README 增加默认状态表：SRS/fakeip/Hy2 brutal/端口跳跃/Reality/Hy2 实验出口均为默认关闭、显式 opt-in；不宣称新协议在机场中转场景更快
- 默认推荐拓扑收口为实测验证组合：加速层主力 + 原版兜底（final 脚本减法决策：删实验节点、探针锁定、容差 50）；实验实例已停用

## [2.0.0] - 2026-12-27

提速定版（agy 提速评估结论：协议层已近天花板，只做真实提速项）。全部新开关默认保持 v1.3.0 行为（`--srs-routing off`、`--client-mux on`、Hy2 不标定不跳跃时生成配置与 v1.3 语义一致）；`nodes.json` schema 升至 `"2.0"`（新增 `client_mux`/`srs_routing` 与 Hy2 `up_mbps`/`down_mbps`/`port_hop` 字段），v1.1–v1.3 格式仍可被 `gen_clients.py` / `windrush check` / `windrush share` 直接读取；`windrush status/check --json` 的 `schema_version` 升至 `"2.0"`。

### 新增
- Hy2 brutal 带宽标定：`--hy2-up-mbps N` / `--hy2-down-mbps N`（**客户端视角**上/下行，服务端入站自动互换写入；可只填一边）。文档与安装提示均警告：填真实带宽 **80–90%**，填虚高 brutal 过量发包反而降速；不填走 BBR 自动。客户端 mihomo `up/down`、sing-box `up_mbps/down_mbps`、FlClash/Verge 同步写入（URI 无标准带宽字段，不写）
- Hy2 UDP 端口跳跃：`--hy2-port-hop START-END`（如 `20000-30000`，段宽上限 10000，与 SS2022 UDP 段重叠拒绝）。客户端 mihomo `ports`+`hop-interval`、sing-box `server_ports`+`hop_interval`、URI `host:443,20000-30000`；服务端在配置目录生成 `hy2-port-hop.sh`（iptables 优先、nft 兜底，幂等 `apply|rollback`），安装时 root 且有 iptables/nft 自动 apply 并打印回滚命令，无权限/无工具诚实提示跳过并给手动命令（dry-run 明说 would-apply）；卸载自动 rollback，升级从 `config.env` 恢复并重新 apply
- SRS 规则集分流 + DNS 冷启动：`--srs-routing on|off`（默认 off）。sing-box 客户端生成 `route.rule_set` 远程集（SagerNet geosite-cn/geoip-cn `.srs`，经代理下载、每日更新）+ 国内/私有直连、其余走风驰优选组，并生成 `dns` 段（fakeip 秒回 + 远程 DoH 占位 `dns.google` 可改 + 国内域名本地 DNS；sing-box ≥ 1.12 dns 格式）。mihomo 文件附 GEOSITE/GEOIP 规则片段（注释形式待合并，不覆盖现有 rules）；`windrush share --format singbox` 同步携带
- 高丢包关 mux：`--client-mux on|off`（默认 on）写入 `nodes.json` 并贯穿全部客户端生成与 `windrush share`（mihomo/FlClash/Verge `smux enabled:false`、sing-box 去掉 `multiplex`）；与已有 `--remote-mux off` 配合消除队头阻塞
- `windrush status` 协议项新增 Hy2 `brutal_mbps`/`port_hop` 脱敏展示；`upgrade.sh` 恢复全部 v2 开关；测试矩阵扩展至 145 项以上（调优全客户端/非法输入/兼容/share 全覆盖）

### 明确不做（定版结论）
- Trojan/TUIC：与 Reality/Hy2 功能重叠、强依赖域名+可信 TLS，协议层近天花板，加协议不提速
- ACME 证书自动化：只服务于上述域名生态，Hy2 自签+pin 已够用
- 多用户：管理功能而非提速项，单用户自建定位不变

### 边界（诚实说明）
- brutal 标定随网络变化失准（换 Wi-Fi/流量需重填或不填走 BBR）；端口跳跃规则不跨重启持久化，重启后重跑 `hy2-port-hop.sh apply`，且安全组需放行整个 UDP 段
- SRS 规则集首次下载依赖代理连通（`download_detour`）；DoH 为占位解析器，按需替换
- Hy2 调优参数在未启用 hy2 协议时警告并忽略（与 `--tls-cert` 行为一致）

## [1.3.0] - 2026-12-27

零域名多协议。100% 向后兼容 v1.2.0：不传 `--protocols` 时行为与 v1.2 完全一致（仅 SS2022）；`nodes.json` schema 升至 `"1.3"`（新增 `protocols` 字段），v1.1/v1.2 格式仍可被 `gen_clients.py` / `windrush check` / `windrush share` 直接读取。

### 新增
- 多协议同机共存：`--protocols ss2022,reality,hy2`（任意组合，默认 `ss2022`），单机多入站、按传输层做端口冲突检测（Reality TCP/443 与 Hysteria2 UDP/443 可同号共存；与 SS2022 端口段/204 探针撞端口直接报错）。Reality/Hy2 流量同样走 v1.2 远程链式出站，`--keep-local-direct` 仍只作用于首个 SS2022 入口
- VLESS + Reality（TCP + Vision，零域名零证书）：`--reality-port`（默认 443）、`--reality-sni`（默认 `www.microsoft.com`，只是候选目标站，可换任意支持 TLS1.3+H2 的域名）；x25519 密钥对生成顺序 sing-box `generate reality-keypair` → python3-cryptography → openssl，三者皆无时真实安装直接报错（绝不用占位密钥上线），`--dry-run` 可用占位密钥且在 `nodes.json`/日志/客户端配置中明确标注。私钥只进 `sing-box.json`/`credentials.txt`（600），不进 `nodes.json`
- Hysteria2（UDP，弱网/高丢包）：`--hy2-port`（默认 443/udp）；默认 openssl 自签 ECDSA 证书（存配置目录 `hy2-cert.pem`/`hy2-key.pem`，600），安装时打印证书 SHA256 pin，客户端配置带 `fingerprint`/`pinSHA256` + 跳过校验标注；已有证书用 `--tls-cert/--tls-key`（须成对）；无 openssl 又无证书时诚实报错并给出出路。升级（`--keep-credentials`）复用原 Reality 密钥/UUID、Hy2 密码与自签证书，pin 不变
- 全客户端导出扩展：Mihomo YAML（vless `reality-opts` / hysteria2 `fingerprint`）、sing-box JSON（utls + reality / hy2 tls）、标准 URI（`vless://…security=reality&pbk=&sid=` / `hysteria2://…insecure=1&pinSHA256=`）、FlClash/Clash Verge 覆写脚本、Shadowrocket/订阅均含新节点并进自动优选组；Surge/Loon/Quantumult X 片段不导出 Reality/Hy2 并在文件内明说（支持因版本而异，避免生成不可用配置）
- `windrush status` 升为八项体检：新增 `protocols` 项（Reality 字段完整性、占位密钥告警、Hy2 证书/pin 存在性，白名单布尔输出绝不打印密钥/密码）；`listen` 按协议查 TCP/UDP 监听（Hy2 查 UDP socket）。`windrush share` 分发多协议订阅（clash/singbox/uri 三格式），纯 Reality/Hy2 节点也可分享。Hy2 不进 `check` 的 endpoints（UDP 无诚实连通探针，不假装测活）
- 测试矩阵扩展至 125 项（三协议共存/占位密钥/证书 pin/端口冲突/链式共存/升级复用/兼容/status/share 全覆盖）

### 边界（诚实说明）
- Reality 目标站（SNI）可用性不做启动前探测：默认候选可能被运营商干扰或目标站变更，连不上时换 `--reality-sni` 重装
- Hy2 自签证书靠 pin 校验：客户端若忽略 `fingerprint`/`pinSHA256` 只开跳过校验，存在中间人风险；有域名证书时优先 `--tls-cert/--tls-key`
- NAT 环境下 Reality/Hy2 客户端端口即监听端口，需自行做同号端口映射（`--public-port` 只映射 SS2022 段）
- Trojan/TUIC/ACME/Geo 分流/多用户原定 v2.0.0（v2.0.0 定版已改为明确不做，Geo 分流以 SRS 形式落地，见上方 2.0.0 条目）

## [1.2.0] - 2026-12-27

多拓扑 + 可观测 + 易分发。100% 向后兼容 v1.1.0：不传 `--remote-target` 时生成的 sing-box 配置与 v1.1 语义一致，原配置、密码、204 探针路径不变；`nodes.json` 新增可选字段 `schema_version: "1.2"` / `chain` / `endpoints`，v1.1 格式仍可被 `gen_clients.py` 与 `windrush check` 直接读取。

### 新增
- 远程链式出站 + 多落地：`--remote-target`（可重复）/ `--remote-targets-file`（推荐，密码不进进程列表），支持 `ss2022://method:pass@host:port#tag` 与 `socks5://[user:pass@]host:port#tag`（含 IPv6 `[addr]:port` 与 `host:port:ss2022:pass` 简写）；`--outbound-strategy urltest|selector`（自动测速故障切换 / 固定主选）、`--remote-mux on|off`、`--urltest-url`、`--keep-local-direct`（首入口保留本机直连，direct 永不进 urltest 组）；自动生成防环路路由（私有段/远端 IP/域名直连）。远程密码只进 `sing-box.json`（600），不进 `nodes.json`/`config.env`/日志
- `windrush` CLI（纯 Python3 stdlib，安装到 `/usr/local/bin/windrush` 或 `~/.local/bin/windrush`）：
  - `windrush status [--json]` 七项体检（runtime/service/listen/probe_204/kernel/outbounds/security），退出码 0 healthy / 2 degraded / 1 unhealthy / 64 参数错误；OpenVZ/容器/无 root 时内核项只 skip 不误报；白名单字段输出，绝不打印任何密码
  - `windrush check` 多入口并发探活（`--endpoint` 可重复 / `--endpoints-file` / 默认读 `nodes.json` 的 `endpoints`，http(s) 期望 204、tcp:// 建连），退出码 0 全通 / 2 部分 / 1 全挂
  - `windrush share` 一次性 token 临时订阅：256-bit token、默认 180s（硬上限 600s）、成功拉取后即焚（`--max-uses`）、错误请求 10 次自毁（退出码 3）、HEAD/OPTIONS 返回 405 不消耗次数、`no-store` 防缓存头、不落日志、内存生成不落盘；`--format clash|singbox|uri`、`--local-only`（配 `ssh -L` 最安全）；二维码优先 `qrencode`，无则明说并打印 URL。诚实边界：短时明文 HTTP，靠一次性 token 保护，不自动改防火墙
- 多入口客户端分组：节点数 >1 时 Mihomo YAML 与 sing-box 客户端配置自动带 `url-test`/`urltest` 自动优选组
- 测试矩阵扩展至 96 项（远程链式/status/check/share/兼容全覆盖）

### 变更
- `server/upgrade.sh`：旧安装若用了远程链会明确警告无法自动恢复（远程 URI/密码从不落盘存储），需重跑 install 带 `--remote-targets-file`
- `server/uninstall.sh` 同步删除已安装的 `windrush` CLI

## [1.1.0] - 2026-12-27

全环境 + 全客户端底座。最大痛点「装不上」和「不用 FlClash 就没法用」一次打通，100% 向后兼容 v1.0.0（配置与密码平滑升级、探针路径保留）。

### 新增
- 环境探测层：发行版/包管理器/虚拟化/内核与 BBR/Init/权限/IPv4-IPv6/NAT/防火墙一屏体检，支持 `WR_MOCK_*` 注入测试
- 全 Linux 适配：Debian/Ubuntu/CentOS/RHEL/Rocky/Alma/Alpine/Arch；OpenVZ/非特权 LXC/容器无 sysctl 权限自动降级仅应用层加速；老内核无 BBR 降级 cubic、无 fq 降级 fq_codel，逐键写入单项失败不中断
- 服务托管三合一：systemd / OpenRC / systemd --user / 无 init 时 `windrush-ctl.sh` 守护；无 root 用户态安装（`~/.config/windrush`）
- 全客户端导出：标准中间文件 `nodes.json` + 零依赖 `gen_clients.py` 一次渲染 FlClash / Clash Verge / Mihomo-Stash-OpenWrt YAML / sing-box-Nekoray JSON / Surge / Shadowrocket / Loon / Quantumult X（不支持 SS2022 明说）/ 标准 URI / Base64 订阅，终端二维码（有 qrencode 时）
- SOCKS5/HTTP 回环出站（`--target-proto socks|http`，住宅出口直连）；direct 多入口
- IPv6-only 修复（URI/探针 URL 方括号）、NAT `--public-host/--public-port`、UDP 不通 `--no-udp`
- 204 探针双栈 `::` + 随机路径防扫描（全新安装 `/p/xxxx`，升级保留 `/generate_204` 不破坏旧客户端）
- `scripts/bench.sh` TTFB 对比测速；`tests/test-matrix.sh` 9 环境 mock 验收矩阵
- `get.sh` 无 git 时 tarball 降级、非 root 引导；卸载 `--purge` / `--restore <备份>` 一键回滚

### 变更
- 安装器模块化拆分 `server/lib/{detect,kernel,pkg,service,singbox}.sh` + `gen_clients.py`，干掉 sed/awk 拼客户端配置
- sing-box 二进制按架构/发行版直下 GitHub Release（amd64/arm64/armv7，Alpine musl）

## [1.0.0] - 2026-12-27

首个正式版。定位从「中转专用脚本」泛化为通用低延迟加速套件，定名风驰 WindRush。

### 新增
- 三种运行模式：`relay`（中转+多出口回环+204探针）/ `direct`（直连单入口）/ `kernel-only`（仅内核调优）
- 一键接入：`get.sh` 一条命令交互安装，自动生成填好 IP/密码的 FlClash / Clash Verge 覆写脚本
- 升级脚本 `server/upgrade.sh`：备份后保留配置与密码平滑升级
- 客户端模板 `MODE` 开关（relay/direct），配置区集中在文件顶部
- 接入向导 `docs/QUICKSTART.md`、版本说明 `docs/VERSIONING.md`
- 204 探针改多线程，避免并发测速排队造成假性高延迟

### 变更
- 项目名 latency-accel → 风驰 WindRush（仓库 windrush）
- 配置目录 `/etc/latency-accel` → `/etc/windrush`，sysctl `99-latency-accel.conf` → `99-windrush.conf`，服务名 `windrush` / `windrush-probe`
- 环境变量前缀 `ACCEL_*` → `WINDRUSH_*`（旧前缀仍兼容读取）

### 核心能力（自测）
- 内核调优：BBR+fq、slow_start_after_idle=0、notsent_lowat、Fast Open、MTU 探测
- sing-box SS2022 + h2mux 连接复用，消除跨海重复握手
- 204 探针真实 RTT 优选前置
- 自测 TTFB：落地 0.39–0.42s → ≈0.21s；住宅出口 2.08–2.33s → 1.47–1.55s
