#!/usr/bin/env bash
# 风驰 WindRush rollback (also cleans legacy latency-accel names)
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "run as root"; exit 1; }
systemctl disable --now windrush windrush-probe latency-accel latency-accel-probe 2>/dev/null || true
rm -f /etc/systemd/system/windrush.service /etc/systemd/system/windrush-probe.service
rm -f /etc/systemd/system/latency-accel.service /etc/systemd/system/latency-accel-probe.service
rm -f /etc/sysctl.d/99-windrush.conf /etc/sysctl.d/99-latency-accel.conf
sysctl --system >/dev/null || true
systemctl daemon-reload
echo "removed. credentials kept at /etc/windrush/credentials.txt (delete manually if desired)"
