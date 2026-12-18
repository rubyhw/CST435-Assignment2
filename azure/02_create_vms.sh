#!/usr/bin/env bash
# Creates the resource group, network, firewall and VMs, then writes config/nodes.txt.
# Existing resources are kept, so the script can be re-run after a failure.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "$0")/../cluster/lib.sh"
need_az
exists() { az "$@" -o none >/dev/null 2>&1; }

MY_IP=${MY_IP:-$(my_ip)} || die "Could not detect your public IP. Set MY_IP in config/local.env."
[[ -f "$SSH_KEY" ]] || { mkdir -p "$(dirname "$SSH_KEY")"; ssh-keygen -t ed25519 -N "" -C cst435 -f "$SSH_KEY" >/dev/null; }
SSH_OPTS+=(-i "$SSH_KEY")

CLOUD_INIT=$(mktemp); trap 'rm -f "$CLOUD_INIT"' EXIT
sed -e "s|__ADMIN_USER__|$ADMIN_USER|g" -e "s|__SPARK_IMAGE__|$SPARK_IMAGE|g" \
    -e "s|__DATA_DIR__|$DATA_DIR|g" -e "s|__RESULTS_DIR__|$RESULTS_DIR|g" \
    "$ROOT_DIR/azure/cloud-init.yaml" > "$CLOUD_INIT"

if ! exists group show -n "$RESOURCE_GROUP"; then
  log "Creating resource group $RESOURCE_GROUP in $LOCATION"
  for ns in Microsoft.Compute Microsoft.Network; do az provider register --namespace "$ns" --wait; done
  az group create -n "$RESOURCE_GROUP" -l "$LOCATION" -o none
fi

if ! exists network vnet show -g "$RESOURCE_GROUP" -n "$VNET_NAME"; then
  log "Creating virtual network $VNET_CIDR"
  az network vnet create -g "$RESOURCE_GROUP" -n "$VNET_NAME" -l "$LOCATION" --address-prefixes "$VNET_CIDR" \
    --subnet-name "$SUBNET_NAME" --subnet-prefixes "$SUBNET_CIDR" -o none
fi

log "Firewall: SSH allowed from $MY_IP only"
exists network nsg show -g "$RESOURCE_GROUP" -n "$NSG_NAME" \
  || az network nsg create -g "$RESOURCE_GROUP" -n "$NSG_NAME" -l "$LOCATION" -o none
az network nsg rule create -g "$RESOURCE_GROUP" --nsg-name "$NSG_NAME" -n allow-ssh-from-my-ip --priority 100 \
  --access Allow --protocol Tcp --source-address-prefixes "$MY_IP/32" --destination-port-ranges 22 -o none
az network vnet subnet update -g "$RESOURCE_GROUP" --vnet-name "$VNET_NAME" -n "$SUBNET_NAME" \
  --network-security-group "$NSG_NAME" -o none

for (( i = 1; i <= NODE_COUNT; i++ )); do
  name="$NODE_PREFIX-$i"
  exists vm show -g "$RESOURCE_GROUP" -n "$name" && continue
  log "Creating VM $name ($VM_SIZE)"
  az vm create -g "$RESOURCE_GROUP" -n "$name" -l "$LOCATION" --image "$OS_IMAGE" --size "$VM_SIZE" \
    --storage-sku "$OS_DISK_SKU" --admin-username "$ADMIN_USER" --ssh-key-values "$SSH_KEY.pub" \
    --vnet-name "$VNET_NAME" --subnet "$SUBNET_NAME" --private-ip-address "${PRIVATE_IP_PREFIX}$((10 + i))" \
    --nsg "" --public-ip-sku Standard --public-ip-address-allocation static \
    --custom-data "$CLOUD_INIT" --no-wait --only-show-errors -o none
done

for (( i = 1; i <= NODE_COUNT; i++ )); do
  name="$NODE_PREFIX-$i"
  az vm wait -g "$RESOURCE_GROUP" -n "$name" --created
  # Auto-shutdown is not offered in every region (e.g. malaysiawest), so a failure here is not fatal.
  az vm auto-shutdown -g "$RESOURCE_GROUP" -n "$name" --time "$AUTO_SHUTDOWN_UTC" --location "$LOCATION" \
    --only-show-errors -o none 2>/dev/null \
    || log "$name: auto-shutdown not available in $LOCATION. Stop the VMs with azure/vm_power.sh stop."
done

"$ROOT_DIR/azure/refresh_nodes.sh"
load_nodes
for (( i = 0; i < ${#NODE_NAMES[@]}; i++ )); do
  log "Waiting for ${NODE_NAMES[$i]} to finish installing Docker"
  for _ in $(seq 30); do on_node "$i" true 2>/dev/null && break; sleep 10; done
  on_node "$i" "cloud-init status --wait >/dev/null"
done
log "All VMs ready."
