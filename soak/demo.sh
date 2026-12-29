#!/usr/bin/env bash
# One-command Soliton demo. [LOOPBACK-DEMO] only: mechanism evidence,
# never presented as real-network results. Optional: --real-data <manifest.json>
set -u; cd "$(dirname "$0")/.."; FAIL=0
echo "== Soliton demo [LOOPBACK-DEMO] VERSION=$(cat VERSION) =="
echo "-- Stage1 shadow observer (observe-only, privacy) --"
python3 shadow/observer.py 3 || FAIL=1
echo "-- Stage2 closed-loop A/B0/B1 pilot (user-space bottleneck) --"
python3 shadow/closed_loop_ab.py pilot || FAIL=1
echo "-- Stage3 continuity gray-failure live migration --"
python3 -m continuity.demo || FAIL=1
if [ "${1:-}" = "--real-data" ] && [ -n "${2:-}" ]; then
  echo "-- Stage4 [REAL-DEVICE-SHADOW] manifest verify --"
  python3 - "$2" <<'PY' || FAIL=1
import hashlib, json, os, sys
m = json.load(open(sys.argv[1])); d = os.path.dirname(sys.argv[1])
sha = hashlib.sha256(open(os.path.join(d, m["samples_file"]), "rb").read()).hexdigest()
assert sha == m["sha256"], "SHA256 mismatch"
print(json.dumps(m["summary"], indent=1)); print("manifest SHA256 OK")
PY
fi
[ "$FAIL" = 0 ] && echo "DEMO PASS" || echo "DEMO FAIL"
exit $FAIL
