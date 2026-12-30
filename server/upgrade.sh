#!/usr/bin/env bash
# 风驰 WindRush upgrade: backup, pull new source, reinstall keeping config+passwords (root & non-root)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
if [ "$(id -u)" = "0" ]; then CONF_DIR="${WINDRUSH_CONF_DIR:-/etc/windrush}"; BACKUP_BASE="/root"
else CONF_DIR="${WINDRUSH_CONF_DIR:-$HOME/.config/windrush}"; BACKUP_BASE="$HOME/.windrush-backups"; fi
# Hold the same lock from recovery through config reads and the child
# install (fd 9 is inherited; install.sh must not re-lock). Recover first so
# the backup and config.env read never capture a half-published tree.
mkdir -p "$CONF_DIR"
exec 9<"$CONF_DIR"
python3 "$SCRIPT_DIR/lib/config_tx.py" lock "$CONF_DIR"
python3 "$SCRIPT_DIR/lib/config_tx.py" recover "$CONF_DIR"
OLD_VER="$(cat "$CONF_DIR/VERSION" 2>/dev/null || echo unknown)"

BACKUP="$BACKUP_BASE/backup-windrush-upgrade-$(date +%Y%m%d%H%M%S)-$$"
mkdir -p -m 700 "$BACKUP"
cp -a "$CONF_DIR" "$BACKUP/windrush-etc"
cp /etc/sysctl.d/99-windrush.conf "$BACKUP/" 2>/dev/null || true
echo "backup: $BACKUP (old version: $OLD_VER)"

if [ -d "$REPO_DIR/.git" ]; then
  git -C "$REPO_DIR" pull --ff-only || echo "git pull failed; using current source as-is"
else
  echo "no git repo at $REPO_DIR; using current source as-is"
fi
NEW_VER="$(cat "$REPO_DIR/VERSION" 2>/dev/null || echo dev)"
echo "upgrading: $OLD_VER -> $NEW_VER"

# restore previous settings (v1 config.env lacks newer fields: defaults keep old behavior,
# notably probe_path falls back to /generate_204 inside install.sh when --keep-credentials)
mode=relay; base_port=9080; count=""; target_base=8080; target_proto=ss
probe_port=""; probe_path=""; public_host=""; public_port=""; no_udp=0; remote_enabled=0
protocols=""; reality_port=""; reality_sni=""; hy2_port=""; tls_cert=""; tls_key=""
hy2_up_mbps=""; hy2_down_mbps=""; hy2_port_hop=""; srs_routing=""; client_mux=""
target_method=""; target_user=""
if [ -f "$CONF_DIR/config.env" ]; then
  # shellcheck disable=SC1091
  . "$CONF_DIR/config.env"
fi

# P0 fail-closed: never silently break relay loopback exits / fake egress on upgrade.
if [ "$mode" = "egress" ] && [ "$remote_enabled" != "1" ]; then
  echo "[ERR] previous mode=egress has no recorded remote target; upgrading would silently go direct via this VPS IP." >&2
  echo "      Re-run install with --mode egress --remote-targets-file <file> instead. Original config untouched." >&2
  exit 1
fi
if [ "$mode" = "relay" ] && [ -n "$count" ] && [ "$count" -gt 1 ] 2>/dev/null && [ "$target_proto" = "ss" ] \
   && [ "$remote_enabled" != "1" ] && [ -z "${WINDRUSH_TARGET_PASSWORD:-}" ] \
   && [ ! -s "$CONF_DIR/relay-target.secret" ]; then
  echo "[ERR] relay count>1 loopback ss exits need the original exit password, but no relay-target.secret (0600) or WINDRUSH_TARGET_PASSWORD was found." >&2
  echo "      Refusing to write placeholder-password exits. Set WINDRUSH_TARGET_PASSWORD and re-run; original config untouched." >&2
  exit 1
fi
ARGS=(--mode "$mode" --port "$base_port" --target-base "$target_base" --target-proto "$target_proto" --keep-credentials)
[ -n "$count" ] && ARGS+=(--count "$count")
[ -n "$probe_port" ] && ARGS+=(--probe-port "$probe_port")
[ -n "$probe_path" ] && ARGS+=(--probe-path "$probe_path")
[ -n "$public_host" ] && ARGS+=(--public-host "$public_host")
[ -n "$public_port" ] && ARGS+=(--public-port "$public_port")
[ "$no_udp" = "1" ] && ARGS+=(--no-udp)
# v1.3: restore protocol combo; reality keys / hy2 password+cert are kept via
# --keep-credentials (credentials.txt + hy2-*.pem in the conf dir)
[ -n "$protocols" ] && ARGS+=(--protocols "$protocols")
[ -n "$reality_port" ] && ARGS+=(--reality-port "$reality_port")
[ -n "$reality_sni" ] && ARGS+=(--reality-sni "$reality_sni")
[ -n "$hy2_port" ] && ARGS+=(--hy2-port "$hy2_port")
[ -n "$tls_cert" ] && [ -n "$tls_key" ] && ARGS+=(--tls-cert "$tls_cert" --tls-key "$tls_key")
# v2.0: restore speed-tuning switches (hy2 brutal/port-hop, SRS routing, client mux)
[ -n "$hy2_up_mbps" ] && ARGS+=(--hy2-up-mbps "$hy2_up_mbps")
[ -n "$hy2_down_mbps" ] && ARGS+=(--hy2-down-mbps "$hy2_down_mbps")
[ -n "$hy2_port_hop" ] && ARGS+=(--hy2-port-hop "$hy2_port_hop")
[ -n "$srs_routing" ] && ARGS+=(--srs-routing "$srs_routing")
[ -n "$client_mux" ] && ARGS+=(--client-mux "$client_mux")
[ -n "$target_method" ] && ARGS+=(--target-method "$target_method")
[ -n "$target_user" ] && ARGS+=(--target-user "$target_user")
# WINDRUSH_TARGET_PASSWORD is inherited via env by install.sh; never pass it
# as a CLI argument (would leak into ps aux).

if [ "$remote_enabled" = "1" ]; then
  echo "[WARN] previous install used a remote chain; remote URIs/passwords are never stored,"
  echo "       so upgrade cannot restore it automatically. Re-run install with"
  echo "       --remote-targets-file <file> to re-enable the chain."
fi
if WR_INHERIT_INSTALL_LOCK=1 bash "$SCRIPT_DIR/install.sh" "${ARGS[@]}"; then
  echo "upgrade done: v$NEW_VER (passwords & probe path kept; client configs regenerated for all clients)"
else
  echo "upgrade FAILED. rollback: bash server/uninstall.sh --restore $BACKUP"
  exit 1
fi
