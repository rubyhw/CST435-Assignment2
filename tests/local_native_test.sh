#!/usr/bin/env bash
# Exercise cluster.sh + the tests WITHOUT Azure or Docker: runs a real Spark standalone
# master and workers on one machine, each bound to its own loopback address
# (127.0.0.1 = "master node", 127.0.0.2/127.0.0.3 = "worker nodes").
# Needs Java 17+ and `pip install pyspark==4.1.3`.
#
#   SPARK_HOME=$(python3 -c 'import pyspark,os;print(os.path.dirname(pyspark.__file__))') ./tests/local_native_test.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RUN_MODE=native
export NODES_FILE=/tmp/cst435-native-nodes.txt
export DATA_DIR=/tmp/cst435-data RESULTS_DIR=/tmp/cst435-results
export WORKER_CORES=1 WORKER_MEMORY=1g EXECUTOR_MEMORY=512m DRIVER_MEMORY=512m
export PYSPARK_PYTHON="${PYSPARK_PYTHON:-$(command -v python3)}"
: "${SPARK_HOME:?set SPARK_HOME (see header)}"
mkdir -p "$DATA_DIR" "$RESULTS_DIR"
cat > "$NODES_FILE" <<EOF
# name        public  private
local-node-0  local   127.0.0.1
local-node-1  local   127.0.0.2
local-node-2  local   127.0.0.3
EOF
C="$HERE/../cluster/cluster.sh"
trap '"$C" down' EXIT

echo "### dataset sync"
SAMPLE=$(mktemp -d); seq 1 1000 > "$SAMPLE/numbers.txt"; echo "hello spark" > "$SAMPLE/words.txt"
"$HERE/../data/sync_data.sh" "$SAMPLE"
echo "### up 3 workers";            "$C" up 3
echo "### status";                  "$C" status
echo "### connectivity";            "$HERE/check_network.sh"
echo "### smoke job, 3 executors";  "$C" submit "$HERE/smoke_job.py" 2000000 12 3
echo "### scale to 1 worker";       "$C" workers 1
master_json_status() { curl -s --noproxy '*' http://127.0.0.1:8080/json/ | python3 "$HERE/check_cluster.py" --expect "$1"; }
master_json_status 1
echo "### smoke job, 1 executor";   "$C" submit "$HERE/smoke_job.py" 2000000 12 1
echo "### LOCAL NATIVE TEST COMPLETE"
