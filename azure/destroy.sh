#!/usr/bin/env bash
# Deletes the resource group and everything in it. Cannot be undone.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "$0")/../cluster/lib.sh"
need_az
az resource list -g "$RESOURCE_GROUP" --query "[].{type:type, name:name}" -o table
read -r -p "Type $RESOURCE_GROUP to delete all of the above: " answer
[[ "$answer" == "$RESOURCE_GROUP" ]] || die "Cancelled."
az group delete -n "$RESOURCE_GROUP" --yes --no-wait
log "Deletion started."
