#!/usr/bin/env bash
# SSH is only allowed from one IP. Run this when you move networks (home, campus, hotspot)
# or to let a teammate in:   ./azure/update_my_ip.sh [ip]   (default: your current public IP)
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
[[ -n "$SUBSCRIPTION_ID" ]] && az account set --subscription "$SUBSCRIPTION_ID"
ip=${1:-$(curl -s --max-time 10 https://api.ipify.org)}
[[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Not an IPv4 address: $ip"
az network nsg rule update -g "$RESOURCE_GROUP" --nsg-name "$NSG_NAME" -n allow-ssh-from-my-ip \
  --source-address-prefixes "$ip/32" -o none
log "SSH now allowed from $ip only."
