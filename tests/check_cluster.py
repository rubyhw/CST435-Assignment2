#!/usr/bin/env python3
"""Read the Spark master's JSON status (http://<master>:8080/json/) from stdin and print
the registered workers. Exits 1 if fewer than --expect workers are ALIVE.

    ./cluster/cluster.sh status                  (calls this for you)
    curl -s http://10.10.1.11:8080/json/ | python3 tests/check_cluster.py --expect 2
"""
import argparse
import json
import sys


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--expect", type=int, default=1, help="minimum number of ALIVE workers")
    a = ap.parse_args()

    raw = sys.stdin.read().strip()
    if not raw:
        print("FAIL: no answer from the master web UI on port 8080 (is the master running?)")
        return 1
    try:
        d = json.loads(raw)
    except json.JSONDecodeError:
        print("FAIL: master answered, but not with JSON:\n" + raw[:300])
        return 1

    workers = d.get("workers", [])
    alive = [w for w in workers if w.get("state") == "ALIVE"]
    print(f"Master {d.get('url')}  status={d.get('status')}")
    print(f"{'worker host':<16}{'port':>7}{'state':>8}{'cores':>7}{'used':>6}{'mem MB':>8}")
    for w in workers:
        print(f"{w.get('host', '?'):<16}{w.get('port', ''):>7}{w.get('state', '?'):>8}"
              f"{w.get('cores', 0):>7}{w.get('coresused', 0):>6}{w.get('memory', 0):>8}")
    hosts = sorted({w.get("host") for w in alive})
    total_cores = sum(w.get("cores", 0) for w in alive)
    print(f"ALIVE workers: {len(alive)} on {len(hosts)} machine(s) {hosts}, {total_cores} cores total; "
          f"running apps: {len(d.get('activeapps', []))}")
    if len(alive) < a.expect:
        print(f"FAIL: expected at least {a.expect} ALIVE worker(s)")
        return 1
    if a.expect:
        print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
