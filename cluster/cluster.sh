#!/usr/bin/env bash
# Control the Spark standalone cluster on the nodes listed in config/nodes.txt.
#
#   ./cluster/cluster.sh up [N]          start the master and N workers (default: one per node)
#   ./cluster/cluster.sh workers N       change the number of workers (master keeps running)
#   ./cluster/cluster.sh status          containers on each node + workers registered with the master
#   ./cluster/cluster.sh submit app.py [args...]   run a PySpark job on the cluster (driver on the master node)
#   ./cluster/cluster.sh tunnel          forward the web UIs to http://localhost:8080 (master) and :4040 (job)
#   ./cluster/cluster.sh logs [node] [container]   show daemon logs (default: master)
#   ./cluster/cluster.sh ssh [node]      open a shell on a node (default: 0 = master)
#   ./cluster/cluster.sh down            stop and remove all Spark containers
#   ./cluster/cluster.sh build-image docker/Dockerfile [tag]   build a custom image on every node
#
# Workers are spread round-robin: the 1st worker goes on node 1 (not the master), then node 2, ...,
# then the master node, then a second worker per node, and so on.
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
case "${1:-}" in
  up|workers|status|submit|tunnel|logs|ssh|down|build-image) ;;
  *) sed -n '2,16p' "$0"; exit 1 ;;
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
  local want=$1 placed=0 i k
  local order per_node=()
  order=$(worker_order)
  for (( i = 0; i < N_NODES; i++ )); do per_node[i]=0; stop_workers "$i"; done
  while (( placed < want )); do
    for i in $order; do
      (( placed < want )) || break
      k=${per_node[i]}
      local name="cst435-worker-$k" work_dir_arg=""
      if [[ "$RUN_MODE" == native ]]; then  # all "nodes" share one machine: names must be unique
        name="cst435-worker-${NODE_NAMES[$i]}-$k"
        work_dir_arg="--work-dir $NATIVE_STATE_DIR/work-${NODE_NAMES[$i]}-$k"
      fi
      log "Starting worker $((placed + 1))/$want on ${NODE_NAMES[$i]} (${NODE_PRIV[$i]}), ${WORKER_CORES} cores, ${WORKER_MEMORY}"
      # shellcheck disable=SC2086
      start_daemon "$i" "$name" org.apache.spark.deploy.worker.Worker \
        --host "${NODE_PRIV[$i]}" --cores "$WORKER_CORES" --memory "$WORKER_MEMORY" \
        --webui-port $((8081 + k)) $work_dir_arg "$MASTER_URL"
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
    # == rather than >=: after scaling down, killed workers stay listed until the master notices
    if (( alive == want )); then log "$alive worker(s) registered with the master."; return 0; fi
    sleep 2
  done
  die "$alive worker(s) registered, expected $want. Run ./tests/check_network.sh and ./cluster/cluster.sh logs."
}

cmd_status() {
  local i
  for (( i = 0; i < N_NODES; i++ )); do
    echo "== ${NODE_NAMES[$i]}  public=${NODE_PUB[$i]}  private=${NODE_PRIV[$i]}"
    if [[ "$RUN_MODE" == docker ]]; then
      on_node "$i" "sudo docker ps --filter label=cst435=spark --format '   {{.Names}}  {{.Status}}'" || echo "   (unreachable)"
    else
      on_node "$i" "for f in $NATIVE_STATE_DIR/*.pid; do [ -f \"\$f\" ] && kill -0 \$(cat \"\$f\") 2>/dev/null && echo \"   \$(basename \$f .pid)  running\"; done; true"
    fi
  done
  echo
  master_json | python3 "$ROOT_DIR/tests/check_cluster.py" --expect 0
}

cmd_submit() {
  (( $# >= 1 )) || die "usage: cluster.sh submit app.py [args...]"
  local app=$1; shift
  [[ -f "$app" ]] || die "No such file: $app"
  local base jd args start
  base=$(basename "$app"); jd=$(jobs_dir)
  copy_to_node 0 "$app" "$jd"
  args=$(printf '%q ' "$@")
  log "Submitting $base to $MASTER_URL"
  start=$SECONDS
  if [[ "$RUN_MODE" == docker ]]; then
    on_node 0 "sudo docker run --rm --name cst435-driver-\$\$ --network host \
      -v $DATA_DIR:$DATA_DIR:ro -v $RESULTS_DIR:$RESULTS_DIR -v $jd:/jobs:ro \
      $SPARK_IMAGE /opt/spark/bin/spark-submit --master $MASTER_URL \
      --conf spark.driver.host=$MASTER_IP --conf spark.driver.bindAddress=$MASTER_IP \
      --driver-memory $DRIVER_MEMORY --executor-memory $EXECUTOR_MEMORY \
      --conf spark.log.level=${SPARK_LOG_LEVEL:-WARN} \
      /jobs/$base $args"
  else
    on_node 0 "$SPARK_HOME/bin/spark-submit --master $MASTER_URL \
      --conf spark.driver.host=$MASTER_IP --conf spark.driver.bindAddress=$MASTER_IP \
      --conf spark.pyspark.python=${PYSPARK_PYTHON:-python3} \
      --driver-memory $DRIVER_MEMORY --executor-memory $EXECUTOR_MEMORY \
      --conf spark.log.level=${SPARK_LOG_LEVEL:-WARN} \
      $jd/$base $args"
  fi
  log "Finished in $((SECONDS - start)) s wall-clock (includes start-up; time the job itself inside your script)."
}

cmd_tunnel() {
  is_local 0 && die "Nothing to tunnel in native mode: open http://$MASTER_IP:8080 directly."
  local fwd=(-L "8080:$MASTER_IP:8080" -L "4040:$MASTER_IP:4040") i
  for (( i = 1; i < N_NODES; i++ )); do fwd+=(-L "$((18080 + i)):${NODE_PRIV[$i]}:8081"); done
  echo "Master UI:      http://localhost:8080"
  echo "Running job UI: http://localhost:4040   (only while a job is running)"
  for (( i = 1; i < N_NODES; i++ )); do echo "Worker UI ${NODE_NAMES[$i]}: http://localhost:$((18080 + i))"; done
  echo "Press Ctrl+C to close the tunnel."
  ssh "${SSH_OPTS[@]/BatchMode=yes/BatchMode=no}" -N "${fwd[@]}" "${ADMIN_USER}@${NODE_PUB[0]}"
}

cmd_logs() {
  local i=${1:-0} name=${2:-cst435-master}
  if [[ "$RUN_MODE" == docker ]]; then on_node "$i" "sudo docker logs --tail 100 $name"
  else on_node "$i" "tail -n 100 $NATIVE_STATE_DIR/$name.log"; fi
}

cmd_build_image() {
  [[ "$RUN_MODE" == docker ]] || die "build-image is for RUN_MODE=docker"
  local df=${1:?usage: cluster.sh build-image docker/Dockerfile [tag]} tag=${2:-cst435-spark:custom} i
  [[ -f "$df" ]] || die "No such file: $df"
  for (( i = 0; i < N_NODES; i++ )); do
    log "Building $tag on ${NODE_NAMES[$i]}"
    copy_to_node "$i" "$df" "/home/$ADMIN_USER/build"
    on_node "$i" "cd /home/$ADMIN_USER/build && mv -f $(basename "$df") Dockerfile 2>/dev/null; sudo docker build -q -t $tag ."
  done
  log "Done. Set SPARK_IMAGE=\"$tag\" in config/cluster.env, then ./cluster/cluster.sh up"
}

cmd_down() {
  local i
  for (( i = 0; i < N_NODES; i++ )); do log "Stopping Spark on ${NODE_NAMES[$i]}"; stop_daemons "$i" || true; done
}

case "${1:-}" in
  up)      want=${2:-$N_NODES}; start_master; start_workers "$want" ;;
  workers) [[ -n "${2:-}" ]] || die "usage: cluster.sh workers N"; start_workers "$2" ;;
  status)  cmd_status ;;
  submit)  shift; cmd_submit "$@" ;;
  tunnel)  cmd_tunnel ;;
  logs)    shift; cmd_logs "$@" ;;
  ssh)     i=${2:-0}; is_local "$i" && die "native mode: nothing to ssh into"; ssh "${SSH_OPTS[@]/BatchMode=yes/BatchMode=no}" "${ADMIN_USER}@${NODE_PUB[$i]}" ;;
  down)    cmd_down ;;
  build-image) shift; cmd_build_image "$@" ;;
  *)       sed -n '2,16p' "$0"; exit 1 ;;
esac
