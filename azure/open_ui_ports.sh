#!/usr/bin/env bash
# OPTIONAL. The safer way to see the Spark web UIs is ./cluster/cluster.sh tunnel (nothing is exposed).
# If a teammate can't use SSH tunnels, this opens the UI ports to ONE public IP only.
#   ./azure/open_ui_ports.sh open [ip]    # default: your current public IP
#   ./azure/open_ui_ports.sh close
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
[[ -n "$SUBSCRIPTION_ID" ]] && az account set --subscription "$SUBSCRIPTION_ID"
case "${1:-}" in
  open)
    ip=${2:-$(curl -s --max-time 10 https://api.ipify.org)}
    az network nsg rule create -g "$RESOURCE_GROUP" --nsg-name "$NSG_NAME" -n allow-spark-ui \
      --priority 110 --direction Inbound --access Allow --protocol Tcp \
      --source-address-prefixes "$ip/32" --destination-port-ranges 8080 8081-8090 4040 -o none
    log "Spark UIs open to $ip: http://<master public IP>:8080 (see config/nodes.txt)" ;;
  close)
    az network nsg rule delete -g "$RESOURCE_GROUP" --nsg-name "$NSG_NAME" -n allow-spark-ui
    log "Spark UI ports closed" ;;
  *) die "usage: open_ui_ports.sh open [ip] | close" ;;
esac
