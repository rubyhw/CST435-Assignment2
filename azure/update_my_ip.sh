#!/usr/bin/env bash
# Allows SSH from your current public IP. Run this after changing networks.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "$0")/../cluster/lib.sh"
need_az
ip=$(my_ip) || die "Could not detect your public IP."
az network nsg rule update -g "$RESOURCE_GROUP" --nsg-name "$NSG_NAME" -n allow-ssh-from-my-ip \
  --source-address-prefixes "$ip/32" -o none
log "SSH allowed from $ip"
