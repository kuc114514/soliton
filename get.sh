#!/usr/bin/env bash
# 风驰 WindRush 一键接入:
#   root:     curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | sudo bash
#   non-root: curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | bash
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

if [ -r /dev/tty ]; then
  exec bash "$DIR/server/install.sh" --interactive "$@" < /dev/tty
else
  exec bash "$DIR/server/install.sh" "$@"
fi
