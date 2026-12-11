#!/usr/bin/env bash
# Creates the cluster's network and VMs on Azure:
#   - VNet 10.10.0.0/16 with one subnet; all VMs talk to each other on private IPs
#   - a Network Security Group on the subnet that only lets YOUR IP in, on SSH (port 22);
#     traffic inside the VNet (Spark ports) is allowed by Azure's default rules
#   - NODE_COUNT Ubuntu VMs with fixed private IPs (10.10.1.11, .12, ...) and a static public IP each
#   - cloud-init installs Docker and pre-pulls the Spark image on first boot
#   - auto-shutdown every day at AUTO_SHUTDOWN_UTC so a forgotten VM doesn't burn credit
# Then writes config/nodes.txt and waits until every VM has finished cloud-init.
# Safe to re-run: anything that already exists (resource group, VNet, NSG, VMs) is kept.
# Run ./azure/01_preflight.sh first, so LOCATION and VM_SIZE are ones your subscription allows.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
need_az
HERE="$ROOT_DIR/azure"

exists() { az "$@" -o none >/dev/null 2>&1; }

# --- your public IP (only this IP may SSH in) and SSH keys
if [[ -z "$MY_IP" ]]; then MY_IP=$(curl -s --max-time 10 https://api.ipify.org); fi
[[ "$MY_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Could not detect your public IP; set MY_IP in config/cluster.env"
if [[ ! -f "$SSH_KEY" ]]; then
  log "Creating SSH key $SSH_KEY"
  mkdir -p "$(dirname "$SSH_KEY")"
  ssh-keygen -t ed25519 -N "" -C "cst435-azure" -f "$SSH_KEY" >/dev/null
fi
SSH_OPTS+=(-i "$SSH_KEY")
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# --- cloud-init with this project's settings filled in
sed -e "s|__ADMIN_USER__|$ADMIN_USER|g" -e "s|__SPARK_IMAGE__|$SPARK_IMAGE|g" \
    -e "s|__DATA_DIR__|$DATA_DIR|g" -e "s|__RESULTS_DIR__|$RESULTS_DIR|g" \
    "$HERE/cloud-init.yaml" > "$TMP/cloud-init.yaml"

if exists group show -n "$RESOURCE_GROUP"; then
  log "Resource group $RESOURCE_GROUP already exists, keeping it"
else
  log "Registering the Compute and Network providers (first time only, can take a minute)"
  for ns in Microsoft.Compute Microsoft.Network; do az provider register --namespace "$ns" --wait; done
  log "Creating resource group $RESOURCE_GROUP in $LOCATION"
  az group create -n "$RESOURCE_GROUP" -l "$LOCATION" -o none
fi

if exists network vnet show -g "$RESOURCE_GROUP" -n "$VNET_NAME"; then
  log "Network: VNet $VNET_NAME already exists, keeping it"
else
  log "Network: VNet $VNET_NAME ($VNET_CIDR), subnet $SUBNET_NAME ($SUBNET_CIDR)"
  az network vnet create -g "$RESOURCE_GROUP" -n "$VNET_NAME" -l "$LOCATION" \
    --address-prefixes "$VNET_CIDR" --subnet-name "$SUBNET_NAME" --subnet-prefixes "$SUBNET_CIDR" -o none
fi

log "Firewall: NSG $NSG_NAME, SSH only from $MY_IP"
exists network nsg show -g "$RESOURCE_GROUP" -n "$NSG_NAME" || \
  az network nsg create -g "$RESOURCE_GROUP" -n "$NSG_NAME" -l "$LOCATION" -o none
az network nsg rule create -g "$RESOURCE_GROUP" --nsg-name "$NSG_NAME" -n allow-ssh-from-my-ip \
  --priority 100 --direction Inbound --access Allow --protocol Tcp \
  --source-address-prefixes "$MY_IP/32" --destination-port-ranges 22 -o none
az network vnet subnet update -g "$RESOURCE_GROUP" --vnet-name "$VNET_NAME" -n "$SUBNET_NAME" \
  --network-security-group "$NSG_NAME" -o none

for (( i = 1; i <= NODE_COUNT; i++ )); do
  name="$NODE_PREFIX-$i"; ip="${PRIVATE_IP_PREFIX}$((10 + i))"
  if exists vm show -g "$RESOURCE_GROUP" -n "$name"; then log "VM $name already exists, keeping it"; continue; fi
  log "Creating VM $name ($VM_SIZE, private IP $ip)"
  az vm create -g "$RESOURCE_GROUP" -n "$name" -l "$LOCATION" \
    --image "$OS_IMAGE" --size "$VM_SIZE" --storage-sku "$OS_DISK_SKU" \
    --admin-username "$ADMIN_USER" --ssh-key-values "$SSH_KEY.pub" \
    --vnet-name "$VNET_NAME" --subnet "$SUBNET_NAME" --private-ip-address "$ip" --nsg "" \
    --public-ip-sku Standard --public-ip-address-allocation static \
    --custom-data "$TMP/cloud-init.yaml" --no-wait --only-show-errors -o none
done

for (( i = 1; i <= NODE_COUNT; i++ )); do
  name="$NODE_PREFIX-$i"
  az vm wait -g "$RESOURCE_GROUP" -n "$name" --created
  # --location: without it the schedule takes the resource group's region, which the student
  # region policy may block. Some regions (e.g. malaysiawest) don't offer auto-shutdown at all.
  # Not fatal: the VMs work without it, you just must stop them yourself.
  if err=$(az vm auto-shutdown -g "$RESOURCE_GROUP" -n "$name" --time "$AUTO_SHUTDOWN_UTC" \
             --location "$LOCATION" --only-show-errors -o none 2>&1); then
    log "$name ready (auto-shutdown $AUTO_SHUTDOWN_UTC UTC)"
  else
    case "$err" in
      *LocationNotAvailableForResourceType*) why="auto-shutdown is not offered in $LOCATION" ;;
      *RequestDisallowedByAzure*)            why="blocked by your subscription's region policy" ;;
      *)                                     why=$(echo "$err" | head -1) ;;
    esac
    log "$name ready, but NO auto-shutdown ($why). Always run ./azure/vm_power.sh stop after a session."
  fi
done

"$HERE/refresh_nodes.sh"
load_nodes
for (( i = 0; i < ${#NODE_NAMES[@]}; i++ )); do
  log "Waiting for cloud-init on ${NODE_NAMES[$i]} (installs Docker, pulls $SPARK_IMAGE; ~3-6 min)"
  for _ in $(seq 1 30); do on_node "$i" true 2>/dev/null && break; sleep 10; done
  on_node "$i" "cloud-init status --wait >/dev/null; cloud-init status"
done
log "All VMs ready. Next: ./tests/check_network.sh, then ./cluster/cluster.sh up"
