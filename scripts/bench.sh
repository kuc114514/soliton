#!/usr/bin/env bash
# WindRush TTFB benchmark: direct vs proxy (median of N runs)
# Usage: scripts/bench.sh [url] [proxy] [runs]   proxy e.g. socks5h://127.0.0.1:7890
set -euo pipefail
URL="${1:-https://www.google.com/generate_204}"
PROXY="${2:-}"
N="${3:-5}"

run_one() {
  local label="$1" proxy_arg="$2" times=() i t
  for i in $(seq 1 "$N"); do
    if [ -n "$proxy_arg" ]; then
      t="$(curl -o /dev/null -sS -w '%{time_starttransfer}' --max-time 10 -x "$proxy_arg" "$URL" || echo 9.999)"
    else
      t="$(curl -o /dev/null -sS -w '%{time_starttransfer}' --max-time 10 "$URL" || echo 9.999)"
    fi
    times+=("$t")
  done
  local med
  med="$(printf '%s\n' "${times[@]}" | sort -n | sed -n "$(( (N + 1) / 2 ))p")"
  echo "$label -> TTFB median=${med}s (samples: ${times[*]})"
}

run_one "Direct" ""
[ -n "$PROXY" ] && run_one "Proxy($PROXY)" "$PROXY"
