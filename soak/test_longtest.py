#!/usr/bin/env python3
import os, sys, tempfile, json
sys.path.insert(0, os.path.dirname(__file__))
from longtest import schedule, label_at, privacy_audit, summarize
def test_abba():
    b = schedule(7200); labs = [l for _,_,l in b if l != "transition"]
    assert labs == list("ABBAABBAABBA"), labs
    assert label_at(b, 10) == "transition" and label_at(b, 100) == "A"
def test_privacy():
    with tempfile.NamedTemporaryFile("w", delete=False) as f:
        f.write('{"remote":"1.2.3.0/24"}\n'); p = f.name
    assert privacy_audit(p) == 0
    open(p, "a").write('{"remote":"1.2.3.4"}\n'); assert privacy_audit(p) == 1
def test_summary():
    rows = [{"mono_s": i, "sample_ok": True, "flows": 2, "q_delay_ms_max": 20,
             "R_ctrl_tcp": 0.8, "R_blind": 0.2} for i in range(10)]
    s = summarize(rows, 10); assert s["valid_rate"] == 1.0 and s["queueing_windows_q_gt_15ms"] == 10
if __name__ == "__main__":
    test_abba(); test_privacy(); test_summary(); print("3/3 PASS")
