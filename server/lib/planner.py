#!/usr/bin/env python3
"""WindRush v3.0.0 scenario decision tree & port conflict avoidance planner.

Priority order (strict):
  1. Direct acceleration (default / auto first choice)
  2. Relay acceleration (v2.0.1 SS2022+h2mux; experimental v2 egress OFF by default)
  3. Residential / designated IP egress (split routing default, optional global)
  + Router / gateway mode (never starts public server)

Non-destructive invariant:
  touch_existing is always False. WindRush never modifies existing node configs.
"""
import argparse
import json
import os
import shlex
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import detector  # noqa: E402


MODERN_PROTOCOLS = {"reality", "hysteria2", "hy2", "tuic"}
LEGACY_PROTOCOLS = {"shadowsocks", "ss", "vmess", "trojan", "vless", "http", "socks", "mixed"}

REALITY_PORT_CANDIDATES = (443, 8443, 2443, 10443, 20443, 4443, 14443)
HY2_PORT_CANDIDATES = (443, 8443, 2443, 10443, 20443, 4443, 14443)
PROBE_PORT_CANDIDATES = (18080, 18081, 18180, 28080, 38080)


def _node_is_modern(node):
    proto = str(node.get("protocol", "")).lower()
    sec = str(node.get("security", "")).lower()
    return proto in MODERN_PROTOCOLS or sec == "reality"


def _pick_free_port(preferred, candidates, used):
    preferred = int(preferred)
    if 1 <= preferred <= 65535 and preferred not in used:
        return preferred
    for cand in candidates:
        if 1 <= cand <= 65535 and cand not in used:
            return cand
    p = max(10000, preferred + 100)
    while p <= 65535:
        if p not in used:
            return p
        p += 1
    for p in range(1025, 65535):
        if p not in used:
            return p
    raise RuntimeError("no free port available in 1025..65535")


def _pick_free_block(preferred_base, count, used):
    preferred_base = int(preferred_base)
    count = max(1, int(count))

    def _block_ok(start):
        if start < 1 or start + count - 1 > 65535:
            return False
        return all((start + i) not in used for i in range(count))

    if _block_ok(preferred_base):
        return preferred_base
    # Try +100 steps first (matches WindRush interactive convention)
    for step in range(1, 500):
        cand = preferred_base + step * 100
        if cand + count - 1 > 65535:
            break
        if _block_ok(cand):
            return cand
    for cand in range(10000, 65535 - count):
        if _block_ok(cand):
            return cand
    raise RuntimeError(f"no contiguous free port block of size {count}")


def resolve_port_conflicts(
    occupied_ports,
    base_port=9080,
    count=1,
    reality_port=443,
    hy2_port=443,
    probe_port=0,
    protocols=("ss2022",),
):
    """Avoid all occupied TCP/UDP ports and internal WindRush port collisions."""
    occ_tcp = {int(p) for p in (occupied_ports or {}).get("tcp", [])}
    occ_udp = {int(p) for p in (occupied_ports or {}).get("udp", [])}
    claimed_tcp = set()
    claimed_udp = set()
    adjustments = []

    protos = [p.strip().lower() for p in protocols if p.strip()]
    protos = ["hy2" if p == "hysteria2" else p for p in protos]

    new_base = int(base_port)
    if "ss2022" in protos:
        used_both = occ_tcp | occ_udp | claimed_tcp | claimed_udp
        new_base = _pick_free_block(base_port, count, used_both)
        if new_base != int(base_port):
            adjustments.append({
                "field": "base_port",
                "l4": "tcp+udp",
                "requested": int(base_port),
                "resolved": new_base,
                "reason": "occupied_port_conflict",
            })
        for i in range(count):
            claimed_tcp.add(new_base + i)
            claimed_udp.add(new_base + i)

    new_reality = int(reality_port)
    if "reality" in protos:
        new_reality = _pick_free_port(reality_port, REALITY_PORT_CANDIDATES, occ_tcp | claimed_tcp)
        if new_reality != int(reality_port):
            adjustments.append({
                "field": "reality_port",
                "l4": "tcp",
                "requested": int(reality_port),
                "resolved": new_reality,
                "reason": "occupied_port_conflict",
            })
        claimed_tcp.add(new_reality)

    new_hy2 = int(hy2_port)
    if "hy2" in protos:
        new_hy2 = _pick_free_port(hy2_port, HY2_PORT_CANDIDATES, occ_udp | claimed_udp)
        if new_hy2 != int(hy2_port):
            adjustments.append({
                "field": "hy2_port",
                "l4": "udp",
                "requested": int(hy2_port),
                "resolved": new_hy2,
                "reason": "occupied_port_conflict",
            })
        claimed_udp.add(new_hy2)

    new_probe = int(probe_port or 0)
    if new_probe > 0:
        resolved_probe = _pick_free_port(new_probe, PROBE_PORT_CANDIDATES, occ_tcp | claimed_tcp)
        if resolved_probe != new_probe:
            adjustments.append({
                "field": "probe_port",
                "l4": "tcp",
                "requested": new_probe,
                "resolved": resolved_probe,
                "reason": "occupied_port_conflict",
            })
        new_probe = resolved_probe
        claimed_tcp.add(new_probe)

    return {
        "base_port": new_base,
        "reality_port": new_reality,
        "hy2_port": new_hy2,
        "probe_port": new_probe,
        "adjustments": adjustments,
    }


def classify_scenario(
    profile,
    goal="auto",
    has_upstream_sub=False,
    has_chain=False,
    egress_mode="split",
    experimental_v2_egress=False,
    base_port=9080,
    count=None,
    reality_port=443,
    hy2_port=443,
    probe_port=None,
    protocols=None,
):
    """Classify host & user goal into a WindRush v3.0 execution plan."""
    goal = (goal or "auto").strip().lower()
    if goal not in ("auto", "direct", "relay", "egress", "router", "kernel-only"):
        raise ValueError(f"unsupported goal/mode: {goal}")

    host_role = profile.get("host_role", "vps")
    kc = profile.get("kernel_caps", {})
    can_sysctl = bool(kc.get("can_sysctl", False))
    nodes = profile.get("detected_nodes", [])
    occupied = profile.get("occupied_ports", {"tcp": [], "udp": []})

    has_existing = bool(nodes)
    modern_nodes = [n for n in nodes if _node_is_modern(n)]
    has_modern = bool(modern_nodes)
    has_reality = any(
        n.get("security") == "reality" or n.get("protocol") == "reality" for n in modern_nodes
    )
    has_hy2 = any(n.get("protocol") in ("hysteria2", "hy2") for n in modern_nodes)

    egress_routing = egress_mode if egress_mode in ("split", "global") else "split"
    exp_v2 = bool(experimental_v2_egress)

    # Priority: Router detection -> Direct (default/auto) -> Relay -> Egress
    scenario = ""
    scenario_name = ""
    resolved_mode = ""
    strategy = ""
    start_public_server = True
    complement_protocol = None
    recommended_protocols = []
    notes = []

    if goal == "router" or (goal == "auto" and host_role == "router"):
        scenario = "R"
        scenario_name = "软路由优化模式"
        resolved_mode = "router"
        strategy = "router_kernel_and_client_export"
        start_public_server = False
        notes.append("检测到软路由/旁路由环境：绝不启动公网服务端，仅优化内核/conntrack/MTU 并输出客户端配置指引")
    elif goal == "kernel-only":
        scenario = "K0"
        scenario_name = "仅内核调优模式"
        resolved_mode = "kernel-only"
        strategy = "L0_kernel_only"
        start_public_server = False
    elif goal in ("auto", "direct"):
        if not has_existing:
            scenario = "S1-A"
            scenario_name = "干净直连加速"
            resolved_mode = "direct"
            strategy = "L0+L1_direct"
            recommended_protocols = ["reality", "hy2"]
            notes.append("直连优先（默认主路径）：无已有节点，部署 L0 内核底座 + L1 直连加速")
        elif has_modern:
            scenario = "S1-B"
            scenario_name = "已有现代节点无损提速"
            if has_reality and not has_hy2:
                complement_protocol = "hy2"
            elif has_hy2 and not has_reality:
                complement_protocol = "reality"
            if goal == "auto" and can_sysctl:
                resolved_mode = "kernel-only"
                strategy = "L0_only_non_destructive"
                start_public_server = False
                notes.append("检测到已有现代节点：默认仅启用 L0 内核底座无损提速，绝不修改原节点配置")
                if complement_protocol:
                    notes.append(f"如需弱网互补，可手动并行补齐 {complement_protocol}（原节点保持不动）")
            else:
                resolved_mode = "direct"
                strategy = "L1_parallel_complement"
                recommended_protocols = [complement_protocol] if complement_protocol else ["ss2022"]
                notes.append("检测到已有现代节点：采用 L1 并行新端口无损接入，绝不修改原节点配置")
        else:
            scenario = "S1-C"
            scenario_name = "传统节点并行升级"
            resolved_mode = "direct"
            strategy = "L0+L1_parallel_upgrade"
            recommended_protocols = ["reality", "hy2"]
            notes.append("检测到已有传统节点：L0 内核底座 + L1 并行新端口部署，原节点 100% 保留兜底")
    elif goal == "relay":
        resolved_mode = "relay"
        if has_upstream_sub:
            scenario = "S2-C"
            scenario_name = "机场中转/分流协同"
            strategy = "client_routing_synergy"
            notes.append("不触碰上游机场凭据，生成标准中转/分流客户端配置")
        elif has_existing:
            scenario = "S2-B"
            scenario_name = "无损接管中转"
            strategy = "L0+L1_parallel_relay"
            notes.append("复用 v2.0.1 原加速层 (SS2022+h2mux)，并行新端口无损接管，绝不修改原配置")
        else:
            scenario = "S2-A"
            scenario_name = "标准双机中转"
            strategy = "L0+L1_relay_ss2022_h2mux"
            notes.append("复用 v2.0.1 实测最优原加速层 (SS2022+h2mux)；v2 实验出口默认关闭")
    elif goal == "egress":
        resolved_mode = "egress"
        if has_chain:
            scenario = "S3-B"
            scenario_name = "多跳链式住宅出口"
            strategy = "L1_chain_to_residential"
            notes.append("SS2022+h2mux 加速段 + 末端指向住宅落地")
        else:
            scenario = "S3-A"
            scenario_name = "住宅分流出口"
            strategy = f"L1_residential_{egress_routing}"
            notes.append(f"住宅出口路由模式={egress_routing}（默认按需分流，避免住宅带宽拖垮全局）")

    if not can_sysctl:
        notes.append("当前环境不可写 sysctl（非 root 或受限容器），自动降级为仅应用层加速")

    # Resolve defaults for count, probe_port, protocols
    if count is None:
        eff_count = 8 if resolved_mode == "relay" else 1
    else:
        eff_count = int(count)
    if probe_port is None:
        eff_probe = 18080 if resolved_mode == "relay" else 0
    else:
        eff_probe = int(probe_port)

    if protocols:
        eff_protos = [p.strip().lower() for p in protocols if p.strip()]
    else:
        # Keep v2.0.1 baseline safe default (ss2022) and experimental v2 egress OFF by default.
        eff_protos = ["ss2022"]

    if start_public_server:
        ports = resolve_port_conflicts(
            occupied_ports=occupied,
            base_port=base_port,
            count=eff_count,
            reality_port=reality_port,
            hy2_port=hy2_port,
            probe_port=eff_probe,
            protocols=eff_protos,
        )
    else:
        ports = {
            "base_port": int(base_port),
            "reality_port": int(reality_port),
            "hy2_port": int(hy2_port),
            "probe_port": 0,
            "adjustments": [],
        }

    return {
        "schema_version": "3.0",
        "priority_order": ["direct", "relay", "egress"],
        "goal": goal,
        "host_role": host_role,
        "scenario": scenario,
        "scenario_name": scenario_name,
        "resolved_mode": resolved_mode,
        "strategy": strategy,
        "touch_existing": False,
        "start_public_server": start_public_server,
        "experimental_v2_egress": exp_v2,
        "egress_routing": egress_routing if resolved_mode == "egress" else None,
        "complement_protocol": complement_protocol,
        "recommended_protocols": recommended_protocols,
        "protocols": eff_protos,
        "count": eff_count,
        "ports": ports,
        "notes": notes,
    }


def format_plan_summary(plan):
    lines = [
        "── WindRush v3.0 决策方案（直连 > 中转 > 住宅） ──",
        f"  匹配场景  : [{plan['scenario']}] {plan['scenario_name']}",
        f"  执行模式  : {plan['resolved_mode']} (strategy={plan['strategy']})",
        f"  原配置修改: 绝不修改 (touch_existing={plan['touch_existing']})",
        f"  实验出口  : {'开启' if plan['experimental_v2_egress'] else '关闭 (默认)'}",
    ]
    if plan["start_public_server"]:
        p = plan["ports"]
        lines.append(
            f"  端口规划  : base={p['base_port']} count={plan['count']} "
            f"reality={p['reality_port']} hy2={p['hy2_port']} probe={p['probe_port']}"
        )
        for adj in p.get("adjustments", []):
            lines.append(
                f"    [端口避让] {adj['field']} ({adj['l4']}): {adj['requested']} -> {adj['resolved']}"
            )
    else:
        lines.append("  公网服务端: 不启动")
    for note in plan.get("notes", []):
        lines.append(f"  说明      : {note}")
    lines.append("────────────────────────────────────────────")
    return "\n".join(lines)


def format_shell_exports(plan):
    p = plan["ports"]
    pairs = {
        "PLAN_SCENARIO": plan["scenario"],
        "PLAN_SCENARIO_NAME": plan["scenario_name"],
        "PLAN_MODE": plan["resolved_mode"],
        "PLAN_STRATEGY": plan["strategy"],
        "PLAN_START_SERVER": "1" if plan["start_public_server"] else "0",
        "PLAN_TOUCH_EXISTING": "0",
        "PLAN_EXP_V2_EGRESS": "1" if plan["experimental_v2_egress"] else "0",
        "PLAN_BASE_PORT": str(p["base_port"]),
        "PLAN_REALITY_PORT": str(p["reality_port"]),
        "PLAN_HY2_PORT": str(p["hy2_port"]),
        "PLAN_PROBE_PORT": str(p["probe_port"]),
        "PLAN_COUNT": str(plan["count"]),
        "PLAN_PORT_ADJUSTMENTS": str(len(p.get("adjustments", []))),
    }
    return "\n".join(f"{k}={shlex.quote(v)}" for k, v in pairs.items())


def main(argv=None):
    ap = argparse.ArgumentParser(description="WindRush v3.0 scenario planner & port conflict resolver")
    ap.add_argument("--profile", metavar="FILE", help="EnvironmentProfile JSON file from detector.py")
    ap.add_argument("--fixture", metavar="FILE", help="raw detector fixture JSON file")
    ap.add_argument(
        "--goal",
        default="auto",
        choices=("auto", "direct", "relay", "egress", "router", "kernel-only"),
        help="user goal/mode (default: auto, direct-first)",
    )
    ap.add_argument("--base-port", type=int, default=9080)
    ap.add_argument("--count", type=int, default=None)
    ap.add_argument("--reality-port", type=int, default=443)
    ap.add_argument("--hy2-port", type=int, default=443)
    ap.add_argument("--probe-port", type=int, default=None)
    ap.add_argument("--protocols", default="ss2022")
    ap.add_argument("--egress-mode", default="split", choices=("split", "global"))
    ap.add_argument("--has-upstream-sub", action="store_true")
    ap.add_argument("--has-chain", action="store_true")
    ap.add_argument("--experimental-v2-egress", action="store_true")
    ap.add_argument("--json", action="store_true", dest="as_json")
    ap.add_argument("--shell", action="store_true", help="emit shell-safe PLAN_* assignments")
    args = ap.parse_args(argv)

    if args.profile:
        with open(args.profile, encoding="utf-8") as f:
            profile = json.load(f)
    elif args.fixture:
        with open(args.fixture, encoding="utf-8") as f:
            fix = json.load(f)
        profile = detector.detect_environment(fixture=fix)
    else:
        profile = detector.detect_environment()

    protos = [p.strip() for p in args.protocols.split(",") if p.strip()]
    plan = classify_scenario(
        profile=profile,
        goal=args.goal,
        has_upstream_sub=args.has_upstream_sub,
        has_chain=args.has_chain,
        egress_mode=args.egress_mode,
        experimental_v2_egress=args.experimental_v2_egress,
        base_port=args.base_port,
        count=args.count,
        reality_port=args.reality_port,
        hy2_port=args.hy2_port,
        probe_port=args.probe_port,
        protocols=protos,
    )

    if args.shell:
        print(format_shell_exports(plan))
    elif args.as_json:
        print(json.dumps(plan, ensure_ascii=False, indent=2))
    else:
        print(format_plan_summary(plan))
    return 0


if __name__ == "__main__":
    sys.exit(main())
