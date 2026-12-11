#!/usr/bin/env bash
# Run ONCE by Person 3 (the owner of the Azure for Students subscription).
# Creates the resource group and, optionally, gives Person 1 Contributor rights on it
# so Person 1 can create and manage the VMs from their own Azure login.
#
#   az login
#   ./azure/00_owner_setup.sh                      # just create the resource group
#   ./azure/00_owner_setup.sh person1@student.usm.my   # ...and grant Person 1 access
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
command -v az >/dev/null || die "Azure CLI not found. Install it or use Azure Cloud Shell."
[[ -n "$SUBSCRIPTION_ID" ]] || die "Set SUBSCRIPTION_ID in config/cluster.env (az account list -o table)."

az account set --subscription "$SUBSCRIPTION_ID"
log "Registering the Compute and Network resource providers (first time only, can take a minute)"
for ns in Microsoft.Compute Microsoft.Network; do az provider register --namespace "$ns" --wait; done

log "Creating resource group $RESOURCE_GROUP in $LOCATION"
az group create --name "$RESOURCE_GROUP" --location "$LOCATION" -o table

if [[ -n "${1:-}" ]]; then
  scope=$(az group show --name "$RESOURCE_GROUP" --query id -o tsv)
  log "Granting Contributor on $RESOURCE_GROUP to $1"
  if ! az role assignment create --assignee "$1" --role Contributor --scope "$scope" -o table; then
    log "Could not grant access. If $1 is not a user in your directory, invite them first:"
    log "  Azure portal > Microsoft Entra ID > Users > New user > Invite external user, then re-run."
    log "Fallback: run 02_create_vms.sh yourself with Person 1's public key in EXTRA_PUBKEYS_FILE;"
    log "Person 1 then only needs SSH, not Azure access."
    exit 1
  fi
fi
log "Done. Next: ./azure/01_preflight.sh"
