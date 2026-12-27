#!/usr/bin/env bash
# 风驰 WindRush 一键接入: curl -fsSL https://raw.githubusercontent.com/kuc114514/windrush/main/get.sh | sudo bash
set -euo pipefail
REPO="${WINDRUSH_REPO:-https://github.com/kuc114514/windrush.git}"
DIR="${WINDRUSH_SRC:-/opt/windrush-src}"
[ "$(id -u)" = "0" ] || { echo "请用 root 运行: curl ... | sudo bash"; exit 1; }
if [ -d "$DIR/.git" ]; then
  git -C "$DIR" pull --ff-only
elif [ -f "$DIR/server/install.sh" ]; then
  echo "使用本地源码: $DIR"
else
  command -v git >/dev/null || { apt-get update -qq && apt-get install -y -qq git; }
  git clone --depth 1 "$REPO" "$DIR"
fi
exec bash "$DIR/server/install.sh" --interactive "$@" < /dev/tty
