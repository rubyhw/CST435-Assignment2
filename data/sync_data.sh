#!/usr/bin/env bash
# For Person 2: copies a local dataset folder to DATA_DIR (/data) on EVERY node, then checks that
# all nodes hold identical files. Spark reads file:///data/... on each worker, so every worker
# needs its own copy at the same path (there is no shared file system such as HDFS).
#   ./data/sync_data.sh ./my-datasets
set -euo pipefail
# shellcheck source=../cluster/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../cluster/lib.sh"
load_nodes
src=${1:?usage: sync_data.sh <local-folder>}
[[ -d "$src" ]] || die "Not a folder: $src"

for (( i = 0; i < ${#NODE_NAMES[@]}; i++ )); do
  log "Copying $src -> ${NODE_NAMES[$i]}:$DATA_DIR"
  if is_local "$i"; then
    mkdir -p "$DATA_DIR" && cp -R "$src/." "$DATA_DIR/"
  else
    rsync -az -e "ssh ${SSH_OPTS[*]}" "$src/" "${ADMIN_USER}@${NODE_PUB[$i]}:$DATA_DIR/"
    on_node "$i" "chmod -R a+rX $DATA_DIR"
  fi
done

log "Checking that every node has the same files"
first=""; same=1
for (( i = 0; i < ${#NODE_NAMES[@]}; i++ )); do
  sum=$(on_node "$i" "cd $DATA_DIR && find . -type f | LC_ALL=C sort | xargs -I{} sha256sum '{}' | sha256sum | cut -c1-16")
  files=$(on_node "$i" "find $DATA_DIR -type f | wc -l | tr -d ' '")
  size=$(on_node "$i" "du -sh $DATA_DIR | cut -f1")
  printf '  %-14s %s files, %s, fingerprint %s\n' "${NODE_NAMES[$i]}" "$files" "$size" "$sum"
  [[ -z "$first" ]] && first=$sum
  [[ "$sum" == "$first" ]] || same=0
done
if (( same )); then log "PASS: identical data on all nodes"; else die "Nodes differ: re-run the sync"; fi
