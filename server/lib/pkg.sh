#!/usr/bin/env bash
# WindRush L1: cross-distro dependency + sing-box binary install.

wr_pkg_install() {
  # best-effort install of named packages; never fatal
  [ "$WR_IS_ROOT" = "1" ] || return 0
  case "$WR_PKG" in
    apt-get) apt-get update -qq && apt-get install -y -qq "$@" ;;
    dnf) dnf install -y -q "$@" ;;
    yum) yum install -y -q "$@" ;;
    apk) apk add --no-cache "$@" ;;
    pacman) pacman -Sy --noconfirm "$@" ;;
    *) return 0 ;;
  esac >/dev/null 2>&1 || true
}

wr_ensure_deps() {
  local missing=""
  command -v python3 >/dev/null 2>&1 || missing="$missing python3"
  command -v curl >/dev/null 2>&1 || missing="$missing curl"
  command -v tar >/dev/null 2>&1 || missing="$missing tar"
  if [ -n "$missing" ]; then
    echo "[INFO] 安装基础依赖:$missing"
    # shellcheck disable=SC2086
    wr_pkg_install $missing
  fi
  command -v python3 >/dev/null 2>&1 || { echo "[ERR] 需要 python3（客户端配置生成），请手动安装后重试"; exit 1; }
}

wr_ensure_singbox() {
  if [ -n "${WINDRUSH_SINGBOX_BIN:-}" ] && [ -x "${WINDRUSH_SINGBOX_BIN}" ]; then
    WR_SINGBOX_BIN="$WINDRUSH_SINGBOX_BIN"; return 0
  fi
  if command -v sing-box >/dev/null 2>&1; then WR_SINGBOX_BIN="$(command -v sing-box)"; return 0; fi
  if [ -x "$WR_BIN_DIR/sing-box" ]; then WR_SINGBOX_BIN="$WR_BIN_DIR/sing-box"; return 0; fi
  [ "$WR_ARCH" != "unknown" ] || { echo "[ERR] 不支持的 CPU 架构: $(uname -m)"; exit 1; }
  mkdir -p "$WR_BIN_DIR"
  local ver="${WINDRUSH_SINGBOX_VER:-}"
  if [ -z "$ver" ]; then
    ver="$(curl -fsSL https://api.github.com/repos/SagerNet/sing-box/releases/latest \
      | sed -n 's/.*"tag_name":[[:space:]]*"v\([^"]*\)".*/\1/p' | head -n1)"
  fi
  [ -n "$ver" ] || { echo "[ERR] 无法获取 sing-box 最新版本号"; exit 1; }
  local libc=""
  [ "$WR_OS_ID" = "alpine" ] && libc="-musl"
  local url="https://github.com/SagerNet/sing-box/releases/download/v${ver}/sing-box-${ver}-linux-${WR_ARCH}${libc}.tar.gz"
  local tmp; tmp="$(mktemp -d)"
  echo "[INFO] 下载 sing-box v${ver} (${WR_ARCH}${libc})..."
  curl -fsSL "$url" | tar -xz -C "$tmp"
  install -m 755 "$tmp"/sing-box-*/sing-box "$WR_BIN_DIR/sing-box"
  rm -rf "$tmp"
  WR_SINGBOX_BIN="$WR_BIN_DIR/sing-box"
}
