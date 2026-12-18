#!/usr/bin/env bash
# Checks that LOCATION, VM_SIZE and NODE_COUNT are allowed on this subscription before creating anything.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "$0")/../cluster/lib.sh"
need_az
OK=1

allowed=$(az policy assignment list --disable-scope-strict-match \
  --query "[].parameters.listOfAllowedLocations.value[]" -o tsv 2>/dev/null | sort -u | tr '\n' ' ' || true)
echo "Allowed regions: ${allowed:-no restriction found}"
if [[ -n "$allowed" && " $allowed " != *" $LOCATION "* ]]; then
  echo "FAIL  $LOCATION is not allowed. Set LOCATION in config/local.env."; OK=0
fi

family=$(az vm list-skus -l "$LOCATION" --size "$VM_SIZE" --resource-type virtualMachines -o json | python3 -c '
import json, sys
s = [x for x in json.load(sys.stdin) if x["name"] == sys.argv[1]]
if s and not any(r.get("type") == "Location" for r in s[0].get("restrictions") or []): print(s[0]["family"])
' "$VM_SIZE")
if [[ -z "$family" ]]; then
  echo "FAIL  $VM_SIZE is not available in $LOCATION. To list sizes: az vm list-skus -l $LOCATION --size Standard_B2 -o table"
  OK=0
else
  echo "PASS  $VM_SIZE is available in $LOCATION"
fi

need=$((NODE_COUNT * 2))
while read -r name used limit; do
  if (( limit - used < need )); then echo "FAIL  quota $name: $((limit - used)) vCPUs free, $need needed"; OK=0
  else echo "PASS  quota $name: $((limit - used)) vCPUs free"; fi
done < <(az vm list-usage -l "$LOCATION" --query "[].[name.value, currentValue, limit]" -o tsv \
  | awk -v f="$family" 'tolower($1) == "cores" || tolower($1) == tolower(f)')

if (( OK )); then echo "Preflight PASSED"; else echo "Preflight FAILED"; exit 1; fi
