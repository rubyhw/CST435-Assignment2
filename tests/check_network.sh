#!/usr/bin/env bash
# Connectivity checks for the cluster, run from your laptop:
#   1. each node: reachable over SSH, Docker running, Spark image present, cloud-init finished
#   2. node -> node: ping and SSH port on the private network
#   3. every node -> master: Spark ports 7077 (RPC) and 8080 (web UI), if the master is running
# Prints a PASS/FAIL line per check and exits non-zero if anything failed.
set -uo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
load_nodes
N=${#NODE_NAMES[@]}
FAILS=0

check() {  # description, command-on-node-index, command
  local desc=$1 i=$2 cmd=$3
  if on_node "$i" "$cmd" >/dev/null 2>&1; then printf '  PASS  %s\n' "$desc"
  else printf '  FAIL  %s\n' "$desc"; FAILS=$((FAILS + 1)); fi
}

echo "== 1. Nodes"
for (( i = 0; i < N; i++ )); do
  n=${NODE_NAMES[$i]}
  check "$n reachable (${NODE_PUB[$i]})" "$i" "true"
  if [[ "$RUN_MODE" == docker ]]; then
    check "$n cloud-init finished" "$i" "cloud-init status | grep -q done"
    check "$n Docker running" "$i" "systemctl is-active --quiet docker"
    check "$n Spark image $SPARK_IMAGE present" "$i" "sudo docker image inspect $SPARK_IMAGE"
    check "$n $DATA_DIR exists" "$i" "test -d $DATA_DIR"
  fi
done

echo "== 2. Private network between nodes"
if [[ "$RUN_MODE" == docker ]]; then
  for (( i = 0; i < N; i++ )); do
    for (( j = 0; j < N; j++ )); do
      (( i == j )) && continue
      check "${NODE_NAMES[$i]} -> ${NODE_NAMES[$j]} ping ${NODE_PRIV[$j]}" "$i" "ping -c 2 -W 2 ${NODE_PRIV[$j]}"
      check "${NODE_NAMES[$i]} -> ${NODE_NAMES[$j]} tcp/22" "$i" "nc -z -w 3 ${NODE_PRIV[$j]} 22"
    done
  done
else
  echo "  SKIP  native test mode: all 'nodes' are loopback addresses on one machine"
fi

echo "== 3. Spark master ports"
if [[ -n "$(master_json)" ]]; then
  for (( i = 0; i < N; i++ )); do
    check "${NODE_NAMES[$i]} -> master $MASTER_IP:7077 (Spark RPC)" "$i" "nc -z -w 3 $MASTER_IP 7077"
    check "${NODE_NAMES[$i]} -> master $MASTER_IP:8080 (web UI)" "$i" "nc -z -w 3 $MASTER_IP 8080"
  done
else
  echo "  SKIP  master not running (start it with ./cluster/cluster.sh up)"
fi

echo
if (( FAILS == 0 )); then echo "ALL CHECKS PASSED"; else echo "$FAILS CHECK(S) FAILED"; exit 1; fi
