#!/usr/bin/env bash
# k8s-nodepools-ns.sh — which node pools each namespace's pods run on
# (default: mowx, rtb). Per pool: machine type, nodes hosting the
# namespace's pods out of the pool's total nodes, and pod count. Pods not
# yet scheduled to a node show as "<unscheduled>". Pass namespaces as args
# to override. Run under viddy:
#   viddy -n 30 -d ~/.config/zsh/scripts/k8s-nodepools-ns.sh
#   viddy -n 30 -d ~/.config/zsh/scripts/k8s-nodepools-ns.sh mowx rtb proxysql
# Whole-cluster view: k8s-all-nodepools.sh
#
# One node listing plus one pod listing per namespace, all concurrent,
# printed in arg order after every call has returned. "(Xs)" is that
# query's own elapsed time.

set -uo pipefail

SECONDS=0

namespaces=("$@")
(( ${#namespaces[@]} )) || namespaces=(mowx rtb)

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

{
  kubectl get nodes --no-headers \
    -o custom-columns='NAME:.metadata.name,POOL:.metadata.labels.cloud\.google\.com/gke-nodepool,TYPE:.metadata.labels.node\.kubernetes\.io/instance-type' \
    2>/dev/null > "$tmpdir/nodes"
} &

for ns in "${namespaces[@]}"; do
  {
    kubectl get pods -n "$ns" --no-headers -o custom-columns='NODE:.spec.nodeName' \
      2>/dev/null > "$tmpdir/$ns.pods"
    printf '%s' "$SECONDS" > "$tmpdir/$ns.t"
  } &
done

wait

echo "NODE POOLS PER NAMESPACE"
echo
for ns in "${namespaces[@]}"; do
  table=$(awk '
    # first file: nodes -> pool, type; pool node totals
    FNR == NR { pool[$1] = $2; type[$1] = $3; ptot[$2]++; ptype[$2] = $3; next }
    NF {
      if ($1 == "<none>") p = "<unscheduled>"
      else { p = ($1 in pool) ? pool[$1] : "<unknown-node>"
             if (!(($1) in seen)) { seen[$1] = 1; pnodes[p]++ } }
      pods[p]++; tot++
    }
    END {
      for (p in pods) {
        nodes = (p ~ /^</) ? "-" : pnodes[p] "/" ptot[p]
        printf "%d\t%s\t%s\t%s\n", pods[p], p, (p in ptype) ? ptype[p] : "-", nodes
      }
      printf "999999999\tTOTAL\t-\t-\t%d\n", tot   # sort key keeps TOTAL on top
    }' "$tmpdir/nodes" "$tmpdir/$ns.pods" \
    | sort -t $'\t' -k1,1nr -k2,2 \
    | awk -F '\t' '{printf "%s\t%s\t%s\t%s\n", $2, $3, $4, ($2 == "TOTAL") ? $5 : $1}' \
    | { printf 'POOL\tTYPE\tNODES(used/total)\tPODS\n'; cat; } \
    | column -t -s $'\t')
  printf '%s (%ss)\n%s\n\n' "$ns" "$(cat "$tmpdir/$ns.t")" "$table"
done
printf 'cycle completed in %ss\n' "$SECONDS"
