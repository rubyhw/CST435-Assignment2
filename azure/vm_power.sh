#!/usr/bin/env bash
# Usage: azure/vm_power.sh start | stop | status
# "stop" deallocates the VMs, which stops compute billing. Shutting down from inside Linux does not.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "$0")/../cluster/lib.sh"
need_az
ids=$(az vm list -g "$RESOURCE_GROUP" --query "[].id" -o tsv)
[[ -n "$ids" ]] || die "No VMs in $RESOURCE_GROUP"
# shellcheck disable=SC2086
case "${1:-status}" in
  stop)   az vm deallocate --ids $ids -o none ;;
  start)  az vm start --ids $ids -o none; "$ROOT_DIR/azure/refresh_nodes.sh" ;;
  status) ;;
  *)      die "Usage: vm_power.sh start | stop | status" ;;
esac
az vm list -d -g "$RESOURCE_GROUP" --query "[].{name:name, size:hardwareProfile.vmSize, power:powerState, publicIp:publicIps}" -o table
