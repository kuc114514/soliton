#!/usr/bin/env bash
# 风驰 WindRush v3.0.0 一键接入（直连优先 · 自动探测 · 无损并行）:
#   直连优先向导: curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | sudo bash
#   只读体检:     curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | sudo bash -s -- --detect-only
#   非 root:      curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | bash
set -euo pipefail

REPO="${WINDRUSH_REPO:-https://github.com/kuc114514/windrush.git}"
TARBALL="${WINDRUSH_TARBALL:-https://github.com/kuc114514/windrush/archive/refs/heads/main.tar.gz}"
if [ "$(id -u)" = "0" ]; then
  DIR="${WINDRUSH_SRC:-/opt/windrush-src}"
else
  DIR="${WINDRUSH_SRC:-$HOME/.local/share/windrush-src}"
  echo "[INFO] 非 root 用户，使用用户态目录: $DIR（自动跳过内核调优）"
fi

if [ -d "$DIR/.git" ]; then
  git -C "$DIR" pull --ff-only || true
elif [ -f "$DIR/server/install.sh" ]; then
  echo "[INFO] 使用本地源码: $DIR"
else
  mkdir -p "$(dirname "$DIR")"
  if command -v git >/dev/null 2>&1; then
    git clone --depth 1 "$REPO" "$DIR"
  else
    echo "[INFO] 未检测到 git，使用 tarball 下载..."
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL "$TARBALL" | tar -xz -C "$tmp"
    elif command -v wget >/dev/null 2>&1; then
      wget -qO- "$TARBALL" | tar -xz -C "$tmp"
    else
      echo "[ERR] 缺少 git/curl/wget，无法下载源码"; exit 1
    fi
    mv "$tmp"/windrush-* "$DIR"
  fi
fi

# Direct-first wizard order: default to --mode auto (direct > relay > egress) when no args are given.
has_mode_or_detect=0
for _arg in "$@"; do
  case "$_arg" in
    --mode|--detect-only|-h|--help) has_mode_or_detect=1 ;;
  esac
done

if [ -r /dev/tty ] && [ "$has_mode_or_detect" = "0" ]; then
  echo "[INFO] WindRush v3.0.0 默认向导顺序：1) 直连加速（默认） > 2) 中转提速 > 3) 住宅出口（绝不修改已有节点配置）"
  exec bash "$DIR/server/install.sh" --interactive --mode auto "$@" < /dev/tty
elif [ -r /dev/tty ]; then
  exec bash "$DIR/server/install.sh" "$@" < /dev/tty
elif [ "$has_mode_or_detect" = "0" ]; then
  exec bash "$DIR/server/install.sh" --mode auto "$@"
else
  exec bash "$DIR/server/install.sh" "$@"
fi
