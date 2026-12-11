#!/usr/bin/env bash
# Checks, before creating anything, that the chosen region and VM size will work on a
# student subscription: allowed regions, VM size offered, and enough vCPU quota.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
command -v az >/dev/null || die "Azure CLI not found. Install it or use Azure Cloud Shell."
[[ -n "$SUBSCRIPTION_ID" ]] && az account set --subscription "$SUBSCRIPTION_ID"
OK=1

echo "== Subscription"
az account show --query "{name:name, id:id, user:user.name}" -o table

echo; echo "== Allowed regions (Azure Policy)"
allowed=$(az policy assignment list --disable-scope-strict-match \
  --query "[?parameters.listOfAllowedLocations].parameters.listOfAllowedLocations.value[]" -o tsv 2>/dev/null | sort -u || true)
if [[ -z "$allowed" ]]; then
  echo "  No region policy found (or no permission to read it). Portal: Policy > Assignments."
else
  echo "  $(echo "$allowed" | tr '\n' ' ')"
  if echo "$allowed" | grep -qx "$LOCATION"; then echo "  PASS  $LOCATION is allowed"
  else echo "  FAIL  $LOCATION is NOT in the allowed list: change LOCATION in config/cluster.env"; OK=0; fi
fi

echo; echo "== VM size $VM_SIZE in $LOCATION"
sku=$(az vm list-skus --location "$LOCATION" --size "$VM_SIZE" --resource-type virtualMachines -o json)
if [[ "$(echo "$sku" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')" == 0 ]]; then
  echo "  FAIL  $VM_SIZE is not offered in $LOCATION"; OK=0; vcpus=2; family=""
else
  IFS=$'\t' read -r vcpus family restricted < <(echo "$sku" | python3 -c '
import json,sys
s=[x for x in json.load(sys.stdin) if x["name"].lower()==sys.argv[1].lower()] or [None]
s=s[0]
caps={c["name"]:c["value"] for c in s.get("capabilities",[])}
r=[x.get("reasonCode","?") for x in s.get("restrictions",[]) if x.get("type")=="Location"]
print(caps.get("vCPUs","2"), s.get("family","") or "-", ",".join(r) or "none", sep="\t")' "$VM_SIZE")
  if [[ "$restricted" == none ]]; then echo "  PASS  offered ($vcpus vCPUs, family $family)"
  else echo "  FAIL  restricted for this subscription: $restricted. Try another size or region."; OK=0; fi
fi

echo; echo "== vCPU quota in $LOCATION"
need=$(( NODE_COUNT * vcpus ))
az vm list-usage --location "$LOCATION" -o json | python3 -c '
import json,sys
need=int(sys.argv[1]); fam=sys.argv[2]; ok=True
for u in json.load(sys.stdin):
    n=u["name"]["value"]
    if n=="cores" or (fam and n.lower()==fam.lower()):
        used=int(u["currentValue"]); lim=int(u["limit"]); label=u["name"]["localizedValue"]
        res="PASS" if lim-used>=need else "FAIL"; ok&=lim-used>=need
        print(f"  {res}  {label}: used {used}/{lim}, need {need}")
sys.exit(0 if ok else 1)' "$need" "$family" || OK=0

echo
if (( OK )); then echo "Preflight PASSED: run ./azure/02_create_vms.sh"
else echo "Preflight FAILED: fix the items above (region, VM_SIZE or NODE_COUNT in config/cluster.env)."; exit 1; fi
