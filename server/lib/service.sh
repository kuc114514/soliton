#!/usr/bin/env bash
# WindRush L1: service hosting across systemd / OpenRC / systemd-user / ctl.

# Write service unit files into $1 (for dry-run inspection); echoes paths.
wr_write_service_files() {
  local dest="$1" sb_bin="$2" cfg="$3" probe_port="$4" probe_path="$5"
  local py_bin; py_bin="$(command -v python3 || echo /usr/bin/python3)"
  mkdir -p "$dest"
  case "$WR_INIT" in
    systemd|systemd-user)
      local wanted="multi-user.target"; [ "$WR_INIT" = "systemd-user" ] && wanted="default.target"
      cat > "$dest/windrush.service" <<EOF
[Unit]
Description=WindRush sing-box SS2022/h2mux
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=${sb_bin} run -c ${cfg}
Restart=on-failure
RestartSec=3
LimitNOFILE=65535
[Install]
WantedBy=${wanted}
EOF
      if [ "$probe_port" != "0" ]; then
        cat > "$dest/windrush-probe.service" <<EOF
[Unit]
Description=WindRush 204 probe
After=network.target
[Service]
ExecStart=${py_bin} ${WR_CONF_DIR}/probe204.py --port ${probe_port} --path ${probe_path}
Restart=on-failure
[Install]
WantedBy=${wanted}
EOF
      fi
      ;;
    openrc)
      cat > "$dest/windrush.openrc" <<EOF
#!/sbin/openrc-run
name="windrush"
command="${sb_bin}"
command_args="run -c ${cfg}"
command_background=true
pidfile="/run/windrush.pid"
depend() { need net; }
EOF
      chmod +x "$dest/windrush.openrc"
      if [ "$probe_port" != "0" ]; then
        cat > "$dest/windrush-probe.openrc" <<EOF
#!/sbin/openrc-run
name="windrush-probe"
command="${py_bin}"
command_args="${WR_CONF_DIR}/probe204.py --port ${probe_port} --path ${probe_path}"
command_background=true
pidfile="/run/windrush-probe.pid"
depend() { need net; }
EOF
        chmod +x "$dest/windrush-probe.openrc"
      fi
      ;;
    ctl)
      cat > "$dest/windrush-ctl.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
CONF="${WR_CONF_DIR}"
case "\${1:-status}" in
  start)
    nohup "${sb_bin}" run -c "${cfg}" >"\$CONF/sing-box.log" 2>&1 &
    echo \$! > "\$CONF/windrush.pid"
EOF
      if [ "$probe_port" != "0" ]; then
        cat >> "$dest/windrush-ctl.sh" <<EOF
    nohup "${py_bin}" "\$CONF/probe204.py" --port "${probe_port}" --path "${probe_path}" >"\$CONF/probe.log" 2>&1 &
    echo \$! > "\$CONF/probe.pid"
EOF
      fi
      cat >> "$dest/windrush-ctl.sh" <<'EOF'
    ;;
  stop)
    for f in windrush.pid probe.pid; do
      if [ -f "$CONF/$f" ]; then kill "$(cat "$CONF/$f")" 2>/dev/null || true; rm -f "$CONF/$f"; fi
    done
    ;;
  restart) "$0" stop; sleep 1; "$0" start ;;
  status)
    if [ -f "$CONF/windrush.pid" ] && kill -0 "$(cat "$CONF/windrush.pid")" 2>/dev/null; then echo running; else echo stopped; exit 1; fi
    ;;
  *) echo "usage: $0 start|stop|restart|status"; exit 1 ;;
esac
EOF
      chmod +x "$dest/windrush-ctl.sh"
      ;;
  esac
}

wr_install_services() {
  local sb_bin="$1" cfg="$2" probe_port="$3" probe_path="$4"
  local tmp; tmp="$(mktemp -d)"
  wr_write_service_files "$tmp" "$sb_bin" "$cfg" "$probe_port" "$probe_path"
  case "$WR_INIT" in
    systemd)
      install -m 644 "$tmp/windrush.service" /etc/systemd/system/windrush.service
      [ -f "$tmp/windrush-probe.service" ] && install -m 644 "$tmp/windrush-probe.service" /etc/systemd/system/windrush-probe.service
      systemctl daemon-reload
      systemctl enable windrush >/dev/null 2>&1 || true
      systemctl restart windrush
      if [ -f "$tmp/windrush-probe.service" ]; then
        systemctl enable windrush-probe >/dev/null 2>&1 || true
        systemctl restart windrush-probe
      fi
      systemctl is-active windrush
      if [ "$probe_port" != 0 ]; then systemctl is-active windrush-probe; fi
      ;;
    systemd-user)
      mkdir -p "$HOME/.config/systemd/user"
      install -m 644 "$tmp/windrush.service" "$HOME/.config/systemd/user/windrush.service"
      [ -f "$tmp/windrush-probe.service" ] && install -m 644 "$tmp/windrush-probe.service" "$HOME/.config/systemd/user/windrush-probe.service"
      systemctl --user daemon-reload
      systemctl --user enable windrush >/dev/null 2>&1 || true
      systemctl --user restart windrush
      [ -f "$tmp/windrush-probe.service" ] && systemctl --user restart windrush-probe
      systemctl --user is-active windrush
      if [ "$probe_port" != 0 ]; then systemctl --user is-active windrush-probe; fi
      ;;
    openrc)
      install -m 755 "$tmp/windrush.openrc" /etc/init.d/windrush
      [ -f "$tmp/windrush-probe.openrc" ] && install -m 755 "$tmp/windrush-probe.openrc" /etc/init.d/windrush-probe
      rc-update add windrush default >/dev/null 2>&1 || true
      rc-service windrush restart
      rc-service windrush status
      if [ -f "$tmp/windrush-probe.openrc" ]; then
        rc-update add windrush-probe default >/dev/null 2>&1 || true
        rc-service windrush-probe restart
        rc-service windrush-probe status
      fi
      ;;
    ctl)
      install -m 755 "$tmp/windrush-ctl.sh" "$WR_CONF_DIR/windrush-ctl.sh"
      "$WR_CONF_DIR/windrush-ctl.sh" restart
      # Give a child that fails during startup time to exit before committing.
      sleep 1
      "$WR_CONF_DIR/windrush-ctl.sh" status
      if [ "$probe_port" != 0 ]; then kill -0 "$(cat "$WR_CONF_DIR/probe.pid")"; fi
      ;;
  esac
  rm -rf "$tmp"
}

wr_stop_services() {
  # best-effort across all init systems (also legacy latency-accel names)
  systemctl disable --now windrush windrush-probe latency-accel latency-accel-probe >/dev/null 2>&1 || true
  systemctl --user disable --now windrush windrush-probe >/dev/null 2>&1 || true
  rc-service windrush stop >/dev/null 2>&1 || true
  rc-service windrush-probe stop >/dev/null 2>&1 || true
  for d in /etc/windrush "$HOME/.config/windrush"; do
    [ -x "$d/windrush-ctl.sh" ] && "$d/windrush-ctl.sh" stop >/dev/null 2>&1 || true
  done
}
