#!/usr/bin/env bash
# 风驰 WindRush upgrade: backup, pull new source, reinstall keeping config+passwords
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "run as root"; exit 1; }
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OLD_VER="$(cat /etc/windrush/VERSION 2>/dev/null || echo unknown)"

BACKUP="/root/backup-windrush-upgrade-$(date +%Y%m%d%H%M%S)"
mkdir -p "$BACKUP"
cp -r /etc/windrush "$BACKUP/windrush-etc" 2>/dev/null || true
cp /etc/sysctl.d/99-windrush.conf "$BACKUP/" 2>/dev/null || true
echo "backup: $BACKUP (old version: $OLD_VER)"

if [ -d "$REPO_DIR/.git" ]; then
  git -C "$REPO_DIR" pull --ff-only
else
  echo "no git repo at $REPO_DIR; using current source as-is"
fi
NEW_VER="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo dev)"
echo "upgrading: $OLD_VER -> $NEW_VER"

# restore previous mode/ports
MODE=relay; BASE_PORT=9080; COUNT=""; TARGET_BASE=8080; PROBE_PORT=""
if [ -f /etc/windrush/config.env ]; then
  # shellcheck disable=SC1091
  . /etc/windrush/config.env
  MODE="${mode:-$MODE}"; BASE_PORT="${base_port:-$BASE_PORT}"
  COUNT="${count:-}"; TARGET_BASE="${target_base:-$TARGET_BASE}"; PROBE_PORT="${probe_port:-}"
fi

ARGS=(--mode "$MODE" --port "$BASE_PORT" --target-base "$TARGET_BASE" --keep-credentials)
[ -n "$COUNT" ] && ARGS+=(--count "$COUNT")
[ -n "$PROBE_PORT" ] && ARGS+=(--probe-port "$PROBE_PORT")
[ -n "${WINDRUSH_TARGET_PASSWORD:-}" ] && ARGS+=(--target-password "$WINDRUSH_TARGET_PASSWORD")

if bash "$SCRIPT_DIR/install.sh" "${ARGS[@]}"; then
  echo "upgrade done: v$NEW_VER (client scripts unchanged, passwords kept)"
else
  echo "upgrade FAILED. rollback: restore $BACKUP/windrush-etc to /etc/windrush and systemctl restart windrush"
  exit 1
fi
