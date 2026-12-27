#!/usr/bin/env bash
# WindRush L0: environment detection. WR_MOCK_* overrides enable multi-env dry-run tests.

wr_detect_env() {
  WR_IS_ROOT="${WR_MOCK_IS_ROOT:-$([ "$(id -u)" = "0" ] && echo 1 || echo 0)}"
  if [ "$WR_IS_ROOT" = "1" ]; then
    WR_CONF_DIR="${WINDRUSH_CONF_DIR:-/etc/windrush}"
    WR_BIN_DIR="${WINDRUSH_BIN_DIR:-/usr/local/bin}"
  else
    WR_CONF_DIR="${WINDRUSH_CONF_DIR:-$HOME/.config/windrush}"
    WR_BIN_DIR="${WINDRUSH_BIN_DIR:-$HOME/.local/bin}"
  fi

  WR_OS_ID="${WR_MOCK_OS_ID:-unknown}"
  if [ -z "${WR_MOCK_OS_ID:-}" ] && [ -f /etc/os-release ]; then
    WR_OS_ID="$(sed -n 's/^ID=//p' /etc/os-release | head -n1 | tr -d '"')"
    [ -n "$WR_OS_ID" ] || WR_OS_ID="unknown"
  fi

  WR_PKG="${WR_MOCK_PKG:-none}"
  if [ "$WR_PKG" = "none" ]; then
    for _pm in apt-get dnf yum apk pacman; do
      if command -v "$_pm" >/dev/null 2>&1; then WR_PKG="$_pm"; break; fi
    done
  fi

  case "${WR_MOCK_ARCH:-$(uname -m)}" in
    x86_64|amd64) WR_ARCH="amd64" ;;
    aarch64|arm64) WR_ARCH="arm64" ;;
    armv7l|armv7) WR_ARCH="armv7" ;;
    *) WR_ARCH="unknown" ;;
  esac

  WR_VIRT="${WR_MOCK_VIRT:-}"
  if [ -z "$WR_VIRT" ]; then
    if [ -f /.dockerenv ] || [ -f /run/.containerenv ]; then WR_VIRT="container"
    elif [ -f /proc/user_beancounters ]; then WR_VIRT="openvz"
    elif command -v systemd-detect-virt >/dev/null 2>&1; then WR_VIRT="$(systemd-detect-virt 2>/dev/null || echo none)"
    else WR_VIRT="none"; fi
  fi

  WR_KERNEL="${WR_MOCK_KERNEL:-$(uname -r)}"
  WR_K_MAJOR="$(printf '%s' "$WR_KERNEL" | cut -d. -f1 | tr -cd '0-9')"
  WR_K_MINOR="$(printf '%s' "$WR_KERNEL" | cut -d. -f2 | tr -cd '0-9')"
  WR_K_NUM=$(( ${WR_K_MAJOR:-0} * 100 + ${WR_K_MINOR:-0} ))

  if [ -n "${WR_MOCK_CAN_SYSCTL:-}" ]; then WR_CAN_SYSCTL="$WR_MOCK_CAN_SYSCTL"
  elif [ "$WR_IS_ROOT" != "1" ] || [ "$WR_VIRT" = "openvz" ] || [ "$WR_VIRT" = "container" ]; then WR_CAN_SYSCTL=0
  elif [ -w /proc/sys/net/ipv4/tcp_congestion_control ]; then WR_CAN_SYSCTL=1
  else WR_CAN_SYSCTL=0; fi

  if [ -n "${WR_MOCK_HAS_BBR:-}" ]; then WR_HAS_BBR="$WR_MOCK_HAS_BBR"
  else
    WR_HAS_BBR=0
    if [ "$WR_CAN_SYSCTL" = "1" ] && [ "$WR_K_NUM" -ge 409 ]; then
      _avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || true)"
      case " $_avail " in *" bbr "*) WR_HAS_BBR=1 ;; esac
      if [ "$WR_HAS_BBR" = "0" ] && command -v modprobe >/dev/null 2>&1; then
        modprobe tcp_bbr 2>/dev/null || true
        _avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || true)"
        case " $_avail " in *" bbr "*) WR_HAS_BBR=1 ;; esac
      fi
    fi
  fi

  WR_QDISC="${WR_MOCK_QDISC:-fq}"
  if [ -z "${WR_MOCK_QDISC:-}" ] && [ "$WR_CAN_SYSCTL" = "1" ]; then
    if command -v modprobe >/dev/null 2>&1 && ! modprobe -n sch_fq >/dev/null 2>&1 && ! grep -qw sch_fq /proc/modules 2>/dev/null; then
      WR_QDISC="fq_codel"
    fi
  fi

  WR_INIT="${WR_MOCK_INIT:-}"
  if [ -z "$WR_INIT" ]; then
    if [ "$WR_IS_ROOT" = "1" ] && [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then WR_INIT="systemd"
    elif [ "$WR_IS_ROOT" = "1" ] && command -v rc-service >/dev/null 2>&1; then WR_INIT="openrc"
    elif [ "$WR_IS_ROOT" = "0" ] && command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then WR_INIT="systemd-user"
    else WR_INIT="ctl"; fi
  fi

  WR_FW="${WR_MOCK_FW:-none}"
  if [ "$WR_FW" = "none" ]; then
    if command -v ufw >/dev/null 2>&1; then WR_FW="ufw"
    elif command -v firewall-cmd >/dev/null 2>&1; then WR_FW="firewalld"
    elif command -v nft >/dev/null 2>&1; then WR_FW="nft"
    elif command -v iptables >/dev/null 2>&1; then WR_FW="iptables"; fi
  fi

  # Mock vars may be set-but-empty (e.g. IPv6-only: WR_MOCK_IPV4="")
  if [ -n "${WR_MOCK_IPV4+x}" ]; then WR_IPV4="$WR_MOCK_IPV4"; else WR_IPV4=""; fi
  if [ -n "${WR_MOCK_IPV6+x}" ]; then WR_IPV6="$WR_MOCK_IPV6"; else WR_IPV6=""; fi
  if [ "${DRY_RUN:-0}" != "1" ] && command -v curl >/dev/null 2>&1; then
    [ -z "${WR_MOCK_IPV4+x}" ] && WR_IPV4="$(curl -fsS4 --max-time 4 https://ifconfig.me 2>/dev/null || true)"
    [ -z "${WR_MOCK_IPV6+x}" ] && WR_IPV6="$(curl -fsS6 --max-time 4 https://ifconfig.me 2>/dev/null || true)"
  fi
  if [ -n "$WR_IPV4" ] && [ -n "$WR_IPV6" ]; then WR_NET_STACK="dual"
  elif [ -n "$WR_IPV6" ]; then WR_NET_STACK="ipv6-only"
  elif [ -n "$WR_IPV4" ]; then WR_NET_STACK="ipv4-only"
  else WR_NET_STACK="unknown"; fi

  WR_IS_NAT="${WR_MOCK_IS_NAT:-0}"
  if [ -z "${WR_MOCK_IS_NAT:-}" ] && [ -n "$WR_IPV4" ] && command -v ip >/dev/null 2>&1; then
    ip -4 addr show 2>/dev/null | grep -qF "$WR_IPV4" || WR_IS_NAT=1
  fi
  export WR_IS_ROOT WR_CONF_DIR WR_BIN_DIR WR_OS_ID WR_PKG WR_ARCH WR_VIRT WR_KERNEL WR_K_NUM \
    WR_CAN_SYSCTL WR_HAS_BBR WR_QDISC WR_INIT WR_FW WR_IPV4 WR_IPV6 WR_NET_STACK WR_IS_NAT
}

wr_print_env_summary() {
  echo "── 环境体检 ────────────────────────────────"
  echo "  OS / Arch : $WR_OS_ID ($WR_PKG) / $WR_ARCH"
  echo "  Virt/Init : $WR_VIRT / $WR_INIT (root=$WR_IS_ROOT)"
  echo "  Kernel    : $WR_KERNEL | sysctl=$WR_CAN_SYSCTL | BBR=$WR_HAS_BBR | qdisc=$WR_QDISC"
  echo "  Network   : $WR_NET_STACK (v4=${WR_IPV4:-none} v6=${WR_IPV6:-none} nat=$WR_IS_NAT) | fw=$WR_FW"
  echo "  Conf/Bin  : $WR_CONF_DIR | $WR_BIN_DIR"
  echo "────────────────────────────────────────────"
}

wr_firewall_hint() {
  # $1 = port range like 9080:9087, $2 = probe port or 0
  case "$WR_FW" in
    ufw) echo "防火墙放行: sudo ufw allow $1/tcp$([ "$2" != "0" ] && echo " && sudo ufw allow $2/tcp")" ;;
    firewalld) echo "防火墙放行: sudo firewall-cmd --permanent --add-port=$1/tcp$([ "$2" != "0" ] && echo " --add-port=$2/tcp") && sudo firewall-cmd --reload" ;;
    nft) echo "防火墙放行(nft): 在 input 链放行 tcp dport $1$([ "$2" != "0" ] && echo " 与 $2")" ;;
    iptables) echo "防火墙放行: sudo iptables -I INPUT -p tcp --dport $1 -j ACCEPT$([ "$2" != "0" ] && echo " && sudo iptables -I INPUT -p tcp --dport $2 -j ACCEPT")" ;;
    *) echo "安全组/防火墙放行: $1/tcp$([ "$2" != "0" ] && echo ", $2/tcp 探针")" ;;
  esac
}
