# Soliton v3.6.5 · 测速修订与源码执行权限

这次改的是用户实际运行的 `bench` 命令，不改转发、路由、内核、安装策略或客户端订阅。R9–R17 的实验策略没有进入本版，不宣称新的晚高峰吞吐或延迟收益。

## 怎么读结果

- `cold_ttfb_ms` 从 DNS 解析前计到标准库缓冲读器首次看到非空 HTTP 响应字节，含 TCP 和 HTTPS 握手（不含创建本地证书校验上下文）。`warm_ttfb_ms` 从同一连接再次发起请求前计时。若先收到中间响应，首字节属于该响应。不是包级时间戳或 RTT。
- `cold_total_ms`、`warm_total_ms` 计到完整响应体读取完毕。最大单次正文读取 64 KiB，不限制总下载字节。只用自己可测的小型 HTTP(S) 目标，不使用大文件或持续流。`--timeout` 不是全命令截止时间；DNS 由系统解析，TCP 多地址共用建连预算，后续读取按套接字超时。
- 只有完整成功的 2xx 请求才计时。重定向不跟随。长度明确且截断的响应、异常分块、证书或连接错误均不计成功；无声明长度且以 EOF 结束的合法响应无法判别意外截断。TLS 保留证书及主机名校验。`cold_errors` 与 `warm_errors` 之和为 `errors`。`warm_skipped_closed` 是对端指示关闭等无法复用而跳过的次数，不是重试。全无冷测成功退出 1，参数错误退出 64。
- 报告保留原字段和 `schema_version`，以独立的 `timing=http-first-byte-v1` 标记测量口径。比较只使用冷测 p50；有冷测失败、目标集合不一致、重复目标或口径不匹配时不给整体快慢结论。旧报告不再充当新基线。请先重新保存基线，再在同目标、同条件下比较；小样本 p95 仅作描述。报告会保留目标 URL，勿使用含个人信息、令牌或签名参数的地址。`scripts/peakbench.sh` 不受此次变更影响。

## 发布前与回退

在独立 Linux 工作树使用 Python 3.10+、Bash、Node、OpenSSL、curl 和常规命令行工具；不要在运行用户业务的主机测试。先确认 `test -x server/windrush` 且 `./server/windrush --version` 与 `VERSION` 一致，再执行：

```sh
bash tests/test-matrix.sh
python3 tests/test-isolated-v364.py
python3 tests/test_config_tx.py
python3 tests/test_probe204.py
python3 tests/test_bench.py
```

核对三模式 dry-run、全部客户端文件、发布文件清单、脱敏及独立审查。维护者确认 CI 全绿与版本未被占用后再发布。无须迁移节点；如需撤回命令修订，恢复事先备份的 v3.6.4 CLI 和对应版本记录，保留旧报告，避免跨版本比较。源码 ZIP 解压工具若不保留可执行位可运行 `python3 server/windrush --version`。
