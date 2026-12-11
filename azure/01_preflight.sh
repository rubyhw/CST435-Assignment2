#!/usr/bin/env bash
# Checks, before creating anything, that the chosen region and VM size will work on a
# student subscription: allowed regions, VM size offered, and enough vCPU quota.
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
need_az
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
  else echo "  FAIL  $LOCATION is NOT in the allowed list: set LOCATION=<an allowed region> in config/local.env"; OK=0; fi
fi

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
NEED=$(( NODE_COUNT * 2 ))   # vCPUs needed for NODE_COUNT 2-vCPU VMs

# Lists 2-vCPU x64 sizes (4-8 GiB) that this subscription can create in $LOCATION
# AND whose VM family still has enough vCPU quota for the whole cluster.
suggest_sizes() {
  [[ -s "$TMP/skus.json" ]] || az vm list-skus --location "$LOCATION" --resource-type virtualMachines -o json > "$TMP/skus.json"
  [[ -s "$TMP/usage.json" ]] || az vm list-usage --location "$LOCATION" -o json > "$TMP/usage.json"
  echo "  Sizes that WILL work in $LOCATION (2 vCPUs, 4-8 GiB, family quota for $NEED vCPUs):"
  python3 - "$TMP/skus.json" "$TMP/usage.json" "$NEED" <<'PY'
import json, sys
skus = json.load(open(sys.argv[1])); usage = json.load(open(sys.argv[2])); need = int(sys.argv[3])
free = {u["name"]["value"].lower(): int(u["limit"]) - int(u["currentValue"]) for u in usage}
pref = ["Standard_B2als_v2", "Standard_B2as_v2", "Standard_B2s_v2", "Standard_B2s", "Standard_B2ms",
        "Standard_D2als_v6", "Standard_D2as_v6", "Standard_D2als_v5", "Standard_D2as_v5",
        "Standard_D2s_v6", "Standard_D2s_v5", "Standard_D2s_v3", "Standard_DS2_v2"]
found = {}
for s in skus:
    if any(r.get("type") == "Location" for r in s.get("restrictions") or []):
        continue
    c = {x["name"]: x["value"] for x in s.get("capabilities") or []}
    try:
        v, m = int(c.get("vCPUs", 0)), float(c.get("MemoryGB", 0))
    except ValueError:
        continue
    fam = s.get("family", "")
    if v == 2 and 4 <= m <= 8 and c.get("CpusArchitectureType", "x64") == "x64" and free.get(fam.lower(), 0) >= need:
        found[s["name"]] = (m, fam, free[fam.lower()])
names = sorted(found, key=lambda n: (pref.index(n) if n in pref else 99, n))[:10]
for n in names:
    m, fam, f = found[n]
    print(f"    {n:<24} {m:g} GiB   family {fam}: {f} vCPUs free")
if not names:
    print("    none in this region: set LOCATION=<another allowed region> in config/local.env")
PY
  echo "  Fix: set VM_SIZE=<first size above> in config/local.env, then run this again."
}

echo; echo "== VM size $VM_SIZE in $LOCATION"
sku=$(az vm list-skus --location "$LOCATION" --size "$VM_SIZE" --resource-type virtualMachines -o json)
vcpus=2; family=""
if [[ "$(echo "$sku" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')" == 0 ]]; then
  echo "  FAIL  $VM_SIZE is not available to this subscription in $LOCATION"; OK=0
  suggest_sizes
  if [[ -n "$allowed" ]]; then
    echo "  Or keep $VM_SIZE and set LOCATION=<one of these regions> in config/local.env:"
    for r in $allowed; do
      if az vm list-skus --location "$r" --size "$VM_SIZE" --resource-type virtualMachines -o json | python3 -c '
import json,sys
ok=[s for s in json.load(sys.stdin) if s["name"].lower()==sys.argv[1].lower()
    and not any(x.get("type")=="Location" for x in s.get("restrictions") or [])]
sys.exit(0 if ok else 1)' "$VM_SIZE"; then echo "    $r"; fi
    done
  fi
else
  IFS=$'\t' read -r vcpus family restricted < <(echo "$sku" | python3 -c '
import json,sys
s=[x for x in json.load(sys.stdin) if x["name"].lower()==sys.argv[1].lower()] or [{}]
s=s[0]
caps={c["name"]:c["value"] for c in s.get("capabilities",[])}
r=[x.get("reasonCode","?") for x in s.get("restrictions",[]) if x.get("type")=="Location"]
print(caps.get("vCPUs","2"), s.get("family","") or "-", ",".join(r) or "none", sep="\t")' "$VM_SIZE")
  if [[ "$restricted" == none ]]; then echo "  PASS  offered ($vcpus vCPUs, family $family)"
  else echo "  FAIL  restricted for this subscription: $restricted"; OK=0; suggest_sizes; fi
fi

echo; echo "== vCPU quota in $LOCATION"
need=$(( NODE_COUNT * vcpus ))
az vm list-usage --location "$LOCATION" -o json > "$TMP/usage.json"
if ! python3 - "$TMP/usage.json" "$need" "$family" <<'PY'
import json, sys
usage = json.load(open(sys.argv[1])); need = int(sys.argv[2]); fam = sys.argv[3].lower(); ok = True
for u in usage:
    n = u["name"]["value"].lower()
    if n == "cores" or (fam not in ("", "-") and n == fam):
        used, lim = int(u["currentValue"]), int(u["limit"])
        res = "PASS" if lim - used >= need else "FAIL"; ok &= lim - used >= need
        print(f"  {res}  {u['name']['localizedValue']}: used {used}/{lim}, need {need}")
sys.exit(0 if ok else 1)
PY
then
  OK=0
  suggest_sizes
fi

echo
if (( OK )); then echo "Preflight PASSED: run ./azure/02_create_vms.sh"
else echo "Preflight FAILED: fix the items above in config/local.env (LOCATION, VM_SIZE or NODE_COUNT), then run this again."; exit 1; fi
