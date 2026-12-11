#!/usr/bin/env bash
# Start, stop or list the cluster VMs.
#   ./azure/vm_power.sh stop     # STOP + DEALLOCATE: compute billing stops. Do this after every session.
#   ./azure/vm_power.sh start    # start again; Spark containers come back by themselves
#   ./azure/vm_power.sh status
# Note: shutting a VM down from inside Linux ("sudo poweroff") leaves it "Stopped" but still
# allocated and billed. Only "deallocate" (this script, or Stop in the portal) stops the charges.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
[[ -n "$SUBSCRIPTION_ID" ]] && az account set --subscription "$SUBSCRIPTION_ID"
ids=$(az vm list -g "$RESOURCE_GROUP" --query "[].id" -o tsv)
[[ -n "$ids" ]] || die "No VMs in $RESOURCE_GROUP"
# shellcheck disable=SC2086  # $ids is deliberately split into one argument per VM
case "${1:-status}" in
  stop)   log "Deallocating all VMs in $RESOURCE_GROUP"; az vm deallocate --ids $ids -o none ;;
  start)  log "Starting all VMs in $RESOURCE_GROUP"; az vm start --ids $ids -o none
          "$ROOT_DIR/azure/refresh_nodes.sh" ;;
  status) ;;
  *)      die "usage: vm_power.sh start|stop|status" ;;
esac
az vm list -d -g "$RESOURCE_GROUP" --query "[].{name:name, size:hardwareProfile.vmSize, power:powerState, publicIp:publicIps, privateIp:privateIps}" -o table
