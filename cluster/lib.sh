#!/usr/bin/env bash
# Shared helpers for the cluster scripts. Sourced, not run directly.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="${CONFIG_FILE:-$ROOT_DIR/config/cluster.env}"
# shellcheck source=../config/cluster.env
source "$CONFIG_FILE"
NODES_FILE="${NODES_FILE:-$ROOT_DIR/config/nodes.txt}"
NATIVE_STATE_DIR="${NATIVE_STATE_DIR:-/tmp/cst435-native}"

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes -o LogLevel=ERROR)
if [[ -n "${SSH_KEY:-}" && -f "$SSH_KEY" ]]; then SSH_OPTS+=(-i "$SSH_KEY"); fi

# nodes.txt format, one node per line:  <name> <public-ip|local> <private-ip>
# The first node is the master (it also runs the driver when you submit a job).
load_nodes() {
  [[ -f "$NODES_FILE" ]] || die "No nodes file at $NODES_FILE. Run azure/02_create_vms.sh or azure/refresh_nodes.sh first."
  NODE_NAMES=(); NODE_PUB=(); NODE_PRIV=()
  local name pub priv
  while read -r name pub priv _; do
    [[ -z "${name:-}" || "$name" == \#* ]] && continue
    NODE_NAMES+=("$name"); NODE_PUB+=("$pub"); NODE_PRIV+=("$priv")
  done < "$NODES_FILE"
  (( ${#NODE_NAMES[@]} > 0 )) || die "Nodes file $NODES_FILE is empty."
  MASTER_IP="${NODE_PRIV[0]}"
  # shellcheck disable=SC2034  # used by the scripts that source this file
  MASTER_URL="spark://${MASTER_IP}:7077"
}

is_local() { [[ "${NODE_PUB[$1]}" == "local" ]]; }

# Run a shell command on node <idx>.
on_node() {
  local i=$1; shift
  if is_local "$i"; then
    bash -c "$*"
  else
    ssh "${SSH_OPTS[@]}" "${ADMIN_USER}@${NODE_PUB[$i]}" "$*"
  fi
}

# Copy a local file to a directory on node <idx>.
copy_to_node() {
  local i=$1 src=$2 dst_dir=$3
  if is_local "$i"; then
    mkdir -p "$dst_dir" && cp "$src" "$dst_dir/"
  else
    on_node "$i" "mkdir -p $dst_dir"
    scp "${SSH_OPTS[@]}" -q "$src" "${ADMIN_USER}@${NODE_PUB[$i]}:$dst_dir/"
  fi
}

# Folder on each node where submitted job files are kept.
jobs_dir() { if [[ "$RUN_MODE" == native ]]; then echo "$NATIVE_STATE_DIR/jobs"; else echo "/home/$ADMIN_USER/jobs"; fi; }

# Start a long-running Spark daemon (master or worker) called <name> on node <idx>.
# Remaining arguments are passed to spark-class.
start_daemon() {
  local i=$1 name=$2; shift 2
  local args="$*"
  if [[ "$RUN_MODE" == docker ]]; then
    on_node "$i" "sudo docker rm -f $name >/dev/null 2>&1 || true
      sudo docker run -d --name $name --label cst435=spark --network host --restart unless-stopped \
        -e SPARK_DAEMON_MEMORY=$DAEMON_MEMORY \
        -v $DATA_DIR:$DATA_DIR:ro -v $RESULTS_DIR:$RESULTS_DIR \
        $SPARK_IMAGE /opt/spark/bin/spark-class $args >/dev/null"
  else
    [[ -n "${SPARK_HOME:-}" ]] || die "RUN_MODE=native needs SPARK_HOME"
    on_node "$i" "mkdir -p $NATIVE_STATE_DIR
      if [ -f $NATIVE_STATE_DIR/$name.pid ]; then kill \$(cat $NATIVE_STATE_DIR/$name.pid) 2>/dev/null || true; fi
      SPARK_DAEMON_MEMORY=$DAEMON_MEMORY nohup $SPARK_HOME/bin/spark-class $args > $NATIVE_STATE_DIR/$name.log 2>&1 &
      echo \$! > $NATIVE_STATE_DIR/$name.pid"
  fi
}

# Stop every Spark daemon this project started on node <idx>.
stop_daemons() {
  local i=$1
  if [[ "$RUN_MODE" == docker ]]; then
    on_node "$i" "ids=\$(sudo docker ps -aq --filter label=cst435=spark); [ -n \"\$ids\" ] && sudo docker rm -f \$ids >/dev/null; true"
  else
    on_node "$i" "for f in $NATIVE_STATE_DIR/*.pid; do [ -f \"\$f\" ] || continue; kill \$(cat \"\$f\") 2>/dev/null || true; rm -f \"\$f\"; done"
  fi
}

# Stop only the workers on node <idx> (keeps the master running).
stop_workers() {
  local i=$1
  if [[ "$RUN_MODE" == docker ]]; then
    on_node "$i" "ids=\$(sudo docker ps -aq --filter label=cst435=spark --filter name=cst435-worker); [ -n \"\$ids\" ] && sudo docker rm -f \$ids >/dev/null; true"
  else
    on_node "$i" "for f in $NATIVE_STATE_DIR/cst435-worker*.pid; do [ -f \"\$f\" ] || continue; kill \$(cat \"\$f\") 2>/dev/null || true; rm -f \"\$f\"; done"
  fi
}

# Print the master's JSON status (http://<master>:8080/json/).
master_json() {
  on_node 0 "curl -s --noproxy '*' --max-time 5 http://$MASTER_IP:8080/json/" 2>/dev/null || true
}
