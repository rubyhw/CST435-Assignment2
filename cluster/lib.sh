#!/usr/bin/env bash
# Shared helpers, sourced by the other scripts.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -f "$ROOT_DIR/config/local.env" ]]; then
  # shellcheck source=/dev/null
  source "$ROOT_DIR/config/local.env"
fi
# shellcheck source=../config/cluster.env
source "$ROOT_DIR/config/cluster.env"
NODES_FILE="$ROOT_DIR/config/nodes.txt"
# shellcheck disable=SC2034
JOBS_DIR="/home/$ADMIN_USER/jobs"

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

need_az() {
  command -v az >/dev/null || die "Azure CLI not found (macOS: brew install azure-cli)"
  [[ -n "${SUBSCRIPTION_ID:-}" ]] || die "Set SUBSCRIPTION_ID in config/local.env"
  az account set --subscription "$SUBSCRIPTION_ID" 2>/dev/null \
    || die "Subscription not found. Run az login (Azure for Students must be activated first)."
  log "Azure: $(az account show --query "join('', [name, ' (', user.name, ')'])" -o tsv)"
}

# Public IP of this computer (SSH is only allowed from it).
my_ip() {
  local url ip
  for url in https://api.ipify.org https://checkip.amazonaws.com https://ifconfig.me/ip; do
    ip=$(curl -s --max-time 5 "$url" | tr -d '[:space:]') || true
    [[ "$ip" =~ ^[0-9]+(\.[0-9]+){3}$ ]] && { echo "$ip"; return 0; }
  done
  return 1
}

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes -o LogLevel=ERROR)
[[ -f "$SSH_KEY" ]] && SSH_OPTS+=(-i "$SSH_KEY")

# config/nodes.txt: "<name> <public-ip> <private-ip>" per line; the first node is the master.
load_nodes() {
  [[ -f "$NODES_FILE" ]] || die "config/nodes.txt not found. Run azure/02_create_vms.sh first."
  NODE_NAMES=(); NODE_PUB=(); NODE_PRIV=()
  local name pub priv
  while read -r name pub priv _; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    NODE_NAMES+=("$name"); NODE_PUB+=("$pub"); NODE_PRIV+=("$priv")
  done < "$NODES_FILE"
  (( ${#NODE_NAMES[@]} )) || die "config/nodes.txt is empty."
  MASTER_IP="${NODE_PRIV[0]}"
  # shellcheck disable=SC2034
  MASTER_URL="spark://$MASTER_IP:7077"
}

on_node() {  # on_node <index> <command>; retries when the connection itself fails (exit code 255)
  local i=$1 try rc; shift
  for try in 1 2 3; do
    ssh "${SSH_OPTS[@]}" "$ADMIN_USER@${NODE_PUB[$i]}" "$*" && return 0
    rc=$?
    (( rc == 255 && try < 3 )) || return "$rc"
    sleep 5
  done
}

# Spark runs as user "spark" in the containers, so copied files must be world-readable.
copy_to_node() {  # copy_to_node <index> <file> <dir>
  on_node "$1" "mkdir -p $3"
  scp "${SSH_OPTS[@]}" -q "$2" "$ADMIN_USER@${NODE_PUB[$1]}:$3/"
  on_node "$1" "chmod 755 $3 && chmod a+r $3/$(basename "$2")"
}

# Runs a Spark master or worker in a container with host networking, so Spark uses the VM's IP.
start_daemon() {  # start_daemon <index> <container-name> <spark-class args...>
  local i=$1 name=$2; shift 2
  on_node "$i" "sudo docker rm -f $name >/dev/null 2>&1
    sudo docker run -d --name $name --label cst435=spark --network host --restart unless-stopped \
      -e SPARK_DAEMON_MEMORY=$DAEMON_MEMORY -v $DATA_DIR:$DATA_DIR:ro -v $RESULTS_DIR:$RESULTS_DIR \
      $SPARK_IMAGE /opt/spark/bin/spark-class $* >/dev/null"
}

stop_containers() {  # stop_containers <index> [workers]
  local filter="--filter label=cst435=spark"
  [[ "${2:-}" == workers ]] && filter="$filter --filter name=cst435-worker"
  on_node "$1" "ids=\$(sudo docker ps -aq $filter); [ -z \"\$ids\" ] || sudo docker rm -f \$ids >/dev/null"
}

alive_workers() {
  on_node 0 "curl -s --max-time 5 http://$MASTER_IP:8080/json/" 2>/dev/null | python3 -c '
import json, sys
try: print(sum(w["state"] == "ALIVE" for w in json.load(sys.stdin)["workers"]))
except Exception: print(0)'
}
