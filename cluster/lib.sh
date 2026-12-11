#!/usr/bin/env bash
# Shared helpers for the cluster scripts. Sourced, not run directly.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Personal settings (subscription, region, VM size) live in config/local.env, which is not
# committed: each teammate keeps their own. Shared defaults are in config/cluster.env.
LOCAL_CONFIG="$ROOT_DIR/config/local.env"
if [[ -f "$LOCAL_CONFIG" ]]; then
  # shellcheck source=/dev/null
  source "$LOCAL_CONFIG"
fi
CONFIG_FILE="${CONFIG_FILE:-$ROOT_DIR/config/cluster.env}"
# shellcheck source=../config/cluster.env
source "$CONFIG_FILE"
NODES_FILE="${NODES_FILE:-$ROOT_DIR/config/nodes.txt}"
# shellcheck disable=SC2034  # used by cluster.sh
JOBS_DIR="/home/$ADMIN_USER/jobs"   # where submitted job files are kept on the master node

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

# Every Azure script starts with this: Azure CLI installed, logged in, right subscription.
need_az() {
  if ! command -v az >/dev/null 2>&1; then
    die "Azure CLI (az) is not installed.
  macOS:          brew install azure-cli
  Ubuntu / WSL:   curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash
  Windows:        winget install -e --id Microsoft.AzureCLI
  Then run:       az login"
  fi
  az account show >/dev/null 2>&1 || die "No Azure subscription available. Run: az login
  If it says 'No subscriptions found', activate Azure for Students first (free, university email):
  https://azure.microsoft.com/free/students  then run az login again."
  [[ -n "${SUBSCRIPTION_ID:-}" ]] || die "SUBSCRIPTION_ID is not set. Copy config/local.env.example to config/local.env
  and put your SubscriptionId in it (see: az account list -o table)."
  az account set --subscription "$SUBSCRIPTION_ID" || die "Cannot use subscription $SUBSCRIPTION_ID (az account list -o table)"
  log "Azure: $(az account show --query "join('', [name, ' (', user.name, ')'])" -o tsv)"
}

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes -o LogLevel=ERROR)
if [[ -n "${SSH_KEY:-}" && -f "$SSH_KEY" ]]; then SSH_OPTS+=(-i "$SSH_KEY"); fi

# nodes.txt format, one node per line:  <name> <public-ip> <private-ip>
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

# Run a shell command on node <idx> over SSH.
on_node() {
  local i=$1; shift
  ssh "${SSH_OPTS[@]}" "${ADMIN_USER}@${NODE_PUB[$i]}" "$*"
}

# Copy a local file to a directory on node <idx>. The file is made world-readable because Spark
# runs as user "spark" inside the containers, and scp keeps the laptop's permissions (often 600).
copy_to_node() {
  local i=$1 src=$2 dst_dir=$3
  on_node "$i" "mkdir -p $dst_dir"
  scp "${SSH_OPTS[@]}" -q "$src" "${ADMIN_USER}@${NODE_PUB[$i]}:$dst_dir/"
  on_node "$i" "chmod 755 $dst_dir && chmod a+r $dst_dir/$(basename "$src")"
}

# Start a Spark daemon (master or worker) in a Docker container called <name> on node <idx>.
# Host networking: the container uses the VM's own IP, so the other VM can reach it.
# Remaining arguments are passed to spark-class.
start_daemon() {
  local i=$1 name=$2; shift 2
  on_node "$i" "sudo docker rm -f $name >/dev/null 2>&1 || true
    sudo docker run -d --name $name --label cst435=spark --network host --restart unless-stopped \
      -e SPARK_DAEMON_MEMORY=$DAEMON_MEMORY \
      -v $DATA_DIR:$DATA_DIR:ro -v $RESULTS_DIR:$RESULTS_DIR \
      $SPARK_IMAGE /opt/spark/bin/spark-class $* >/dev/null"
}

# Remove this project's Spark containers on node <idx>; with "workers", only the workers.
stop_containers() {
  local i=$1 filter="--filter label=cst435=spark"
  [[ "${2:-}" == workers ]] && filter="$filter --filter name=cst435-worker"
  on_node "$i" "ids=\$(sudo docker ps -aq $filter); [ -n \"\$ids\" ] && sudo docker rm -f \$ids >/dev/null; true"
}

# Print the master's JSON status (http://<master>:8080/json/).
master_json() {
  on_node 0 "curl -s --max-time 5 http://$MASTER_IP:8080/json/" 2>/dev/null || true
}
