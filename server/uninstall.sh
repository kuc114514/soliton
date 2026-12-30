#!/usr/bin/env bash
# 风驰 WindRush uninstall / rollback (systemd / OpenRC / systemd-user / ctl, root & non-root)
# Usage: bash server/uninstall.sh [--purge] [--restore <backup_dir>]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PURGE=0; RESTORE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --purge) PURGE=1; shift;;
    --restore) RESTORE="$2"; shift 2;;
    *) echo "unknown arg: $1"; exit 1;;
  esac
done
if [ "$(id -u)" = "0" ]; then CONF_DIR="${WINDRUSH_CONF_DIR:-/etc/windrush}"
else CONF_DIR="${WINDRUSH_CONF_DIR:-$HOME/.config/windrush}"; fi

# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/detect.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/service.sh"
DRY_RUN=1 wr_detect_env
wr_stop_services

if [ -n "$RESTORE" ]; then
  [ -d "$RESTORE/windrush-etc" ] || { echo "[ERR] backup not found: $RESTORE/windrush-etc"; exit 1; }
  mkdir -p "$CONF_DIR"
  cp -r "$RESTORE/windrush-etc/." "$CONF_DIR/"
  if [ "$(id -u)" = "0" ] && [ -f "$RESTORE/99-windrush.conf" ]; then
    cp "$RESTORE/99-windrush.conf" /etc/sysctl.d/99-windrush.conf
    sysctl --system >/dev/null 2>&1 || true
  fi
  echo "restored config from $RESTORE"
  echo "restart service: re-run bash server/install.sh --keep-credentials (or systemctl restart windrush windrush-probe)"
  exit 0
fi

rm -f /etc/systemd/system/windrush.service /etc/systemd/system/windrush-probe.service
rm -f /etc/systemd/system/latency-accel.service /etc/systemd/system/latency-accel-probe.service
rm -f "$HOME/.config/systemd/user/windrush.service" "$HOME/.config/systemd/user/windrush-probe.service"
rm -f /etc/init.d/windrush /etc/init.d/windrush-probe
rm -f /usr/local/bin/windrush /usr/local/bin/soliton "$HOME/.local/bin/windrush" "$HOME/.local/bin/soliton"
# v2.0: remove hy2 port-hop REDIRECT rules if they were applied
if [ "$(id -u)" = "0" ] && [ -f "$CONF_DIR/hy2-port-hop.sh" ]; then
  bash "$CONF_DIR/hy2-port-hop.sh" rollback || true
fi
rc-update del windrush default >/dev/null 2>&1 || true
rc-update del windrush-probe default >/dev/null 2>&1 || true
if [ "$(id -u)" = "0" ]; then
  rm -f /etc/sysctl.d/99-windrush.conf /etc/sysctl.d/99-latency-accel.conf
  sysctl --system >/dev/null 2>&1 || true
  systemctl daemon-reload >/dev/null 2>&1 || true
fi
# v3.6.4: restore original root qdisc recorded at install (best-effort)
if [ "$(id -u)" = "0" ] && [ -f "$CONF_DIR/qdisc-orig.txt" ] && command -v tc >/dev/null 2>&1; then
  read -r _qdev _qorig < "$CONF_DIR/qdisc-orig.txt" || true
  if [ -n "${_qdev:-}" ] && [ -n "${_qorig:-}" ] && [ "$_qorig" != "unknown" ]; then
    tc qdisc replace dev "$_qdev" root "$_qorig" 2>/dev/null \
      && echo "qdisc restored: dev=$_qdev orig=$_qorig" \
      || tc qdisc del dev "$_qdev" root 2>/dev/null || true
  fi
fi
systemctl --user daemon-reload >/dev/null 2>&1 || true

if [ "$PURGE" = "1" ]; then
  rm -rf "$CONF_DIR"
  echo "removed (purged $CONF_DIR)."
else
  echo "removed. credentials kept at $CONF_DIR/credentials.txt (--purge to delete all)"
fi
