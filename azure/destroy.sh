#!/usr/bin/env bash
# Deletes EVERYTHING in the resource group (VMs, disks, IPs, network). Run after submission,
# so the static public IPs and disks stop costing credit. Cannot be undone.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
[[ -n "$SUBSCRIPTION_ID" ]] && az account set --subscription "$SUBSCRIPTION_ID"
az resource list -g "$RESOURCE_GROUP" --query "[].{type:type, name:name}" -o table
read -r -p "Type the resource group name ($RESOURCE_GROUP) to delete all of the above: " answer
[[ "$answer" == "$RESOURCE_GROUP" ]] || die "Cancelled."
az group delete -n "$RESOURCE_GROUP" --yes --no-wait
log "Deletion started; it finishes in the background in a few minutes."
