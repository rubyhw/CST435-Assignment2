#!/usr/bin/env bash
# Checks each VM (SSH, Docker, Spark image, /data) and the private network between the VMs.
set -uo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "$0")/../cluster/lib.sh"
load_nodes
N=${#NODE_NAMES[@]}
FAILS=0

check() {  # check <description> <node index> <command>
  if on_node "$2" "$3" >/dev/null 2>&1; then echo "PASS  $1"; else echo "FAIL  $1"; FAILS=$((FAILS + 1)); fi
}

for (( i = 0; i < N; i++ )); do
  n=${NODE_NAMES[$i]}
  check "$n reachable" "$i" true
  check "$n Docker running" "$i" "systemctl is-active --quiet docker"
  check "$n Spark image present" "$i" "sudo docker image inspect $SPARK_IMAGE"
  check "$n $DATA_DIR exists" "$i" "test -d $DATA_DIR"
  for (( j = 0; j < N; j++ )); do
    (( i == j )) || check "$n -> ${NODE_NAMES[$j]} (${NODE_PRIV[$j]})" "$i" "ping -c 2 -W 2 ${NODE_PRIV[$j]}"
  done
done

if (( FAILS == 0 )); then echo "ALL CHECKS PASSED"; else echo "$FAILS CHECK(S) FAILED"; exit 1; fi
