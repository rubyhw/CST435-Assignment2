#!/usr/bin/env bash
# Writes config/nodes.txt from Azure. The first VM (spark-node-1) is the master.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "$0")/../cluster/lib.sh"
need_az
az vm list-ip-addresses -g "$RESOURCE_GROUP" -o tsv --query "[].[virtualMachine.name, \
  virtualMachine.network.publicIpAddresses[0].ipAddress, virtualMachine.network.privateIpAddresses[0]]" \
  | sort -V > "$NODES_FILE"
cat "$NODES_FILE"
