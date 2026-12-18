#!/usr/bin/env bash
# Usage: cluster/cluster.sh up [N] | workers N | status | submit <job.py> [args] | logs [node] [container] | ssh [node] | down
# Workers are placed on node 1, node 2, ..., then node 0 (the master node), and so on.
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"
[[ "${1:-}" =~ ^(up|workers|status|submit|logs|ssh|down)$ ]] || { sed -n 2p "$0" | cut -c3-; exit 1; }
load_nodes
N=${#NODE_NAMES[@]}

start_master() {
  log "Starting master on ${NODE_NAMES[0]} ($MASTER_IP)"
  start_daemon 0 cst435-master org.apache.spark.deploy.master.Master --host "$MASTER_IP" --port 7077 --webui-port 8080
  for _ in $(seq 30); do
    on_node 0 "curl -s -o /dev/null http://$MASTER_IP:8080" 2>/dev/null && return
    sleep 2
  done
  die "Master did not start. See: cluster/cluster.sh logs 0 cst435-master"
}

start_workers() {
  local want=$1 placed=0 i k=0
  for (( i = 0; i < N; i++ )); do stop_containers "$i" workers; done
  while (( placed < want )); do
    for (( i = 1; i <= N && placed < want; i++ )); do
      local node=$(( i % N ))
      log "Starting worker $((placed + 1))/$want on ${NODE_NAMES[$node]}"
      start_daemon "$node" "cst435-worker-$k" org.apache.spark.deploy.worker.Worker --host "${NODE_PRIV[$node]}" \
        --cores "$WORKER_CORES" --memory "$WORKER_MEMORY" --webui-port $((8081 + k)) "$MASTER_URL"
      placed=$((placed + 1))
    done
    k=$((k + 1))
  done
  # Stopped workers stay listed as ALIVE for a short time, so wait for the exact count.
  for _ in $(seq 45); do
    [[ "$(alive_workers)" == "$want" ]] && { log "$want worker(s) registered."; return; }
    sleep 2
  done
  die "Expected $want workers, master reports $(alive_workers)."
}

status() {
  local i
  for (( i = 0; i < N; i++ )); do
    echo "${NODE_NAMES[$i]} (${NODE_PRIV[$i]}):"
    on_node "$i" "sudo docker ps --filter label=cst435=spark --format '  {{.Names}}  {{.Status}}'"
  done
  echo "ALIVE workers: $(alive_workers)"
}

submit() {
  local job=$1; shift
  copy_to_node 0 "$job" "$JOBS_DIR"
  for (( i = 0; i < N; i++ )); do on_node "$i" "sudo chmod -R a+rX $DATA_DIR"; done
  log "Submitting $(basename "$job")"
  on_node 0 "sudo docker run --rm --network host -v $DATA_DIR:$DATA_DIR:ro -v $RESULTS_DIR:$RESULTS_DIR \
    -v $JOBS_DIR:/jobs:ro $SPARK_IMAGE /opt/spark/bin/spark-submit --master $MASTER_URL \
    --conf spark.driver.host=$MASTER_IP --conf spark.log.level=WARN \
    --driver-memory $DRIVER_MEMORY --executor-memory $EXECUTOR_MEMORY /jobs/$(basename "$job") $*"
}

case "$1" in
  up)      start_master; start_workers "${2:-$N}" ;;
  workers) start_workers "${2:?usage: cluster.sh workers N}" ;;
  status)  status ;;
  submit)  shift; submit "${1:?usage: cluster.sh submit job.py [args]}" "${@:2}" ;;
  logs)    on_node "${2:-0}" "sudo docker logs --tail 100 ${3:-cst435-master}" ;;
  ssh)     ssh "${SSH_OPTS[@]/BatchMode=yes/BatchMode=no}" "$ADMIN_USER@${NODE_PUB[${2:-0}]}" ;;
  down)    for (( i = 0; i < N; i++ )); do stop_containers "$i"; done ;;
esac
