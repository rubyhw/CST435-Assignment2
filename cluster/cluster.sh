#!/usr/bin/env bash
# Control the Spark standalone cluster on the nodes listed in config/nodes.txt.
#
#   ./cluster/cluster.sh up [N]          start the master and N workers (default: one per node)
#   ./cluster/cluster.sh workers N       change the number of workers (master keeps running)
#   ./cluster/cluster.sh status          containers on each node + workers registered with the master
#   ./cluster/cluster.sh submit app.py [args...]   run a PySpark job on the cluster (driver on the master node)
#   ./cluster/cluster.sh logs [node] [container]   show a container's log (default: the master)
#   ./cluster/cluster.sh ssh [node]      open a shell on a node (default: 0 = master)
#   ./cluster/cluster.sh down            stop and remove all Spark containers
#
# Workers are spread round-robin: the 1st worker goes on node 1 (not the master), then node 2, ...,
# then the master node, then a second worker per node, and so on.
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
case "${1:-}" in
  up|workers|status|submit|logs|ssh|down) ;;
  *) sed -n '2,13p' "$0"; exit 1 ;;
esac
load_nodes
N_NODES=${#NODE_NAMES[@]}

worker_order() {  # node indexes in the order workers are placed
  local i
  if (( N_NODES == 1 )); then echo 0; return; fi
  for (( i = 1; i < N_NODES; i++ )); do echo "$i"; done
  echo 0
}

start_master() {
  log "Starting master on ${NODE_NAMES[0]} ($MASTER_IP)"
  start_daemon 0 cst435-master org.apache.spark.deploy.master.Master \
    --host "$MASTER_IP" --port 7077 --webui-port 8080
  for _ in $(seq 1 30); do
    if [[ -n "$(master_json)" ]]; then log "Master is up: $MASTER_URL"; return 0; fi
    sleep 2
  done
  die "Master did not come up. Check: ./cluster/cluster.sh logs 0 cst435-master"
}

start_workers() {
  local want=$1 placed=0 i k order per_node=()
  order=$(worker_order)
  for (( i = 0; i < N_NODES; i++ )); do per_node[i]=0; stop_containers "$i" workers; done
  while (( placed < want )); do
    for i in $order; do
      (( placed < want )) || break
      k=${per_node[i]}
      log "Starting worker $((placed + 1))/$want on ${NODE_NAMES[$i]} (${NODE_PRIV[$i]}), ${WORKER_CORES} cores, ${WORKER_MEMORY}"
      start_daemon "$i" "cst435-worker-$k" org.apache.spark.deploy.worker.Worker \
        --host "${NODE_PRIV[$i]}" --cores "$WORKER_CORES" --memory "$WORKER_MEMORY" \
        --webui-port $((8081 + k)) "$MASTER_URL"
      per_node[i]=$((k + 1)); placed=$((placed + 1))
    done
  done
  wait_for_workers "$want"
}

wait_for_workers() {
  local want=$1 alive=0
  for _ in $(seq 1 45); do
    alive=$(master_json | python3 -c 'import json,sys
try: d=json.load(sys.stdin); print(sum(1 for w in d.get("workers",[]) if w.get("state")=="ALIVE"))
except Exception: print(0)')
    # == rather than >=: after scaling down, stopped workers stay listed until the master notices
    if (( alive == want )); then log "$alive worker(s) registered with the master."; return 0; fi
    sleep 2
  done
  die "$alive worker(s) registered, expected $want. Run ./tests/check_network.sh and ./cluster/cluster.sh logs."
}

cmd_status() {
  local i
  for (( i = 0; i < N_NODES; i++ )); do
    echo "== ${NODE_NAMES[$i]}  public=${NODE_PUB[$i]}  private=${NODE_PRIV[$i]}"
    on_node "$i" "sudo docker ps --filter label=cst435=spark --format '   {{.Names}}  {{.Status}}'" || echo "   (unreachable)"
  done
  echo
  master_json | python3 "$ROOT_DIR/tests/check_cluster.py" --expect 0
}

cmd_submit() {
  (( $# >= 1 )) || die "usage: cluster.sh submit app.py [args...]"
  local app=$1; shift
  [[ -f "$app" ]] || die "No such file: $app"
  local base args i
  base=$(basename "$app")
  copy_to_node 0 "$app" "$JOBS_DIR"
  args=$(printf '%q ' "$@")
  # Spark runs as user "spark" in the containers: make every node's datasets readable to it
  for (( i = 0; i < N_NODES; i++ )); do on_node "$i" "sudo chmod -R a+rX $DATA_DIR" || true; done
  log "Submitting $base to $MASTER_URL"
  on_node 0 "sudo docker run --rm --name cst435-driver-\$\$ --network host \
    -v $DATA_DIR:$DATA_DIR:ro -v $RESULTS_DIR:$RESULTS_DIR -v $JOBS_DIR:/jobs:ro \
    $SPARK_IMAGE /opt/spark/bin/spark-submit --master $MASTER_URL \
    --conf spark.driver.host=$MASTER_IP --conf spark.driver.bindAddress=$MASTER_IP \
    --driver-memory $DRIVER_MEMORY --executor-memory $EXECUTOR_MEMORY \
    --conf spark.log.level=${SPARK_LOG_LEVEL:-WARN} \
    /jobs/$base $args"
  log "Job finished."
}

cmd_down() {
  local i
  for (( i = 0; i < N_NODES; i++ )); do log "Stopping Spark on ${NODE_NAMES[$i]}"; stop_containers "$i" || true; done
}

case "$1" in
  up)      start_master; start_workers "${2:-$N_NODES}" ;;
  workers) [[ -n "${2:-}" ]] || die "usage: cluster.sh workers N"; start_workers "$2" ;;
  status)  cmd_status ;;
  submit)  shift; cmd_submit "$@" ;;
  logs)    on_node "${2:-0}" "sudo docker logs --tail 100 ${3:-cst435-master}" ;;
  ssh)     ssh "${SSH_OPTS[@]/BatchMode=yes/BatchMode=no}" "${ADMIN_USER}@${NODE_PUB[${2:-0}]}" ;;
  down)    cmd_down ;;
esac
