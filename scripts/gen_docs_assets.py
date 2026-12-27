#!/usr/bin/env python3
"""Generate desensitized, reproducible SVG doc assets for WindRush.

Fixed mock fixture only: RFC 5737 example IPs (203.0.113.10), example.com,
no real hosts/passwords. Usage:
  python3 scripts/gen_docs_assets.py           # write docs/assets/*.svg
  python3 scripts/gen_docs_assets.py --check   # verify assets exist + clean
"""
import html
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "docs", "assets")

PANELS = {
    "wizard-demo.svg": (
        "风驰 WindRush v3.1 接入向导（演示数据）",
        [
            "$ curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | sudo bash",
            "── WindRush v3.1 只读环境探测（零凭据读取） ──",
            "  主机角色  : vps",
            "  内核能力  : 6.1.0 | virt=kvm | sysctl=True | BBR=True | fq=True",
            "  网络栈    : IPv4=True IPv6=False MTU=1500 WARP=False",
            "  已有面板  : 无",
            "  已有节点  : 无（干净主机）",
            "模式: 1) 自动推荐 / 直连加速 auto (默认)  2) direct  3) relay  4) egress",
            "选择 [1]: ",
            "[PLAN] 场景=[S1-A] 空白机直连新建 | 原配置修改=绝不修改",
            "[OK] 内核调优已生效: cc=bbr qdisc=fq",
            "[OK] 全客户端配置已生成: FlClash/Verge/Mihomo/sing-box/Surge/...",
            "体检: windrush status   自测提速: windrush bench",
        ],
    ),
    "bench-compare.svg": (
        "windrush bench 前后对比（演示数据）",
        [
            "$ windrush bench --save before.json   # 部署前基线",
            "$ windrush bench --compare before.json  # 部署后对比",
            "── WindRush bench（冷=新连接 热=复用连接，p50/p95 ms）──",
            "  https://www.gstatic.com/generate_204",
            "    冷 TTFB p50=210.4 p95=260.1 | 热 TTFB p50=95.2 p95=120.7",
            "    DNS p50=8.1 TCP p50=142.0 TLS p50=48.3 | 失败 0",
            "  对比: 390.2ms -> 210.4ms (+46.1%)",
            "  结论: 检测到有效提速（冷 TTFB p50 改善 ≥5%）",
            "  注: 改善 <5% 会诚实提示「无显著变化」；变慢会提示叠加负优化建议回退。",
        ],
    ),
    "architecture.svg": (
        "风驰 WindRush 架构（直连 > 中转 > 指定IP）",
        [
            "客户端 (FlClash/Verge/Mihomo/sing-box/Surge/...)",
            "   │  连接复用 h2mux：握手只付一次",
            "   ▼",
            "┌─ VPS ─────────────────────────────────────────────┐",
            "│ detector 只读探测 → planner 场景决策（不改原配置） │",
            "│ 内核底座 BBR+fq+slow_start_after_idle=0          │",
            "│ sing-box: SS2022 / Reality / Hysteria2 (opt-in)  │",
            "└───────────────────────────────────────────────────┘",
            "   ├─ 直连出口（默认，单 VPS 即可）",
            "   ├─ 中转链式（机场→VPS 段复用加速）",
            "   └─ 指定IP/住宅出口（split 分流 / global 全局）",
            "自测: windrush bench --save before.json → --compare before.json",
        ],
    ),
}

SENSITIVE = re.compile(r"(password|private[_-]?key|secret|token|uuid)\s*[:=]", re.I)
IPV4 = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")
ALLOWED_IPS = {"203.0.113.10", "198.51.100.20", "127.0.0.1"}


def render_svg(title, lines):
    width = 980
    height = 64 + len(lines) * 26 + 24
    body = []
    body.append(f'<text x="28" y="40" class="title">{html.escape(title)}</text>')
    for i, line in enumerate(lines):
        y = 78 + i * 26
        body.append(f'<text x="28" y="{y}" class="mono">{html.escape(line)}</text>')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}">
<style>
  .bg {{ fill: #0d1117; }}
  .title {{ fill: #f0b429; font: bold 20px sans-serif; }}
  .mono {{ fill: #e6edf3; font: 16px ui-monospace, Menlo, Consolas, monospace; white-space: pre; }}
</style>
<rect class="bg" width="{width}" height="{height}" rx="14"/>
{chr(10).join(body)}
</svg>
'''


def check():
    bad = []
    for name in PANELS:
        path = os.path.join(ASSETS, name)
        if not os.path.isfile(path):
            bad.append(f"missing {name}")
            continue
        text = open(path, encoding="utf-8").read()
        if SENSITIVE.search(text):
            bad.append(f"sensitive keyword in {name}")
        for ip in IPV4.findall(text):
            if ip not in ALLOWED_IPS:
                bad.append(f"non-example IP {ip} in {name}")
    return bad


def main():
    if "--check" in sys.argv:
        bad = check()
        if bad:
            print("FAIL: " + "; ".join(bad))
            return 1
        print(f"OK: {len(PANELS)} assets present and desensitized")
        return 0
    os.makedirs(ASSETS, exist_ok=True)
    for name, (title, lines) in PANELS.items():
        with open(os.path.join(ASSETS, name), "w", encoding="utf-8") as f:
            f.write(render_svg(title, lines))
        print(f"wrote docs/assets/{name}")
    bad = check()
    if bad:
        print("FAIL: " + "; ".join(bad))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
