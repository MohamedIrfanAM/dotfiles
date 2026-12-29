#!/usr/bin/env bash
# k8s-all-nodepools.sh — total pods on top, then nodes per machine-type
# family, then nodes per pool, for the whole cluster. Run under viddy:
#   viddy -n 240 -d ~/.config/zsh/scripts/k8s-all-nodepools.sh
# Per-namespace view (which pools mowx / rtb pods run on):
#   k8s-nodepools-ns.sh
#
# All kubectl calls run concurrently (so total time ~= the slowest single
# call, not the sum), but printed in this fixed order only after every
# call has returned — screen layout stays stable cycle to cycle. Each
# section's "(Xs)" is that query's own elapsed time since the script
# started (via bash's $SECONDS), so you can still see which one was slow.

set -uo pipefail

SECONDS=0

tmp_total=$(mktemp)
tmp_family=$(mktemp)
tmp_pool=$(mktemp)
trap 'rm -rf "$tmp_total" "$tmp_family" "$tmp_pool"' EXIT

{
  total=$(kubectl get pods -A --no-headers 2>/dev/null | wc -l | tr -d ' ')
  printf 'TOTAL PODS: %s (%ss)' "$total" "$SECONDS" > "$tmp_total"
} &

{
  # machine-type family (c4d, n2d, n4d, ...): strip everything after the
  # first '-' from the exact instance-type label
  table=$(kubectl get nodes \
      -o custom-columns='TYPE:.metadata.labels.node\.kubernetes\.io/instance-type' \
      --no-headers 2>/dev/null \
    | sed 's/-.*//' | sort | uniq -c | sort -rn \
    | awk '{printf "%s\t%d\n", $2, $1}' \
    | { printf 'TYPE\tCOUNT\n'; cat; } \
    | column -t -s $'\t')
  printf 'NODES PER MACHINE TYPE (%ss)\n%s\n' "$SECONDS" "$table" > "$tmp_family"
} &

{
  table=$(kubectl get nodes \
      -o custom-columns='POOL:.metadata.labels.cloud\.google\.com/gke-nodepool' \
      --no-headers 2>/dev/null \
    | sort | uniq -c | sort -rn \
    | awk '{printf "%s\t%d\n", $2, $1}' \
    | { printf 'POOL\tCOUNT\n'; cat; } \
    | column -t -s $'\t')
  printf 'NODES PER POOL (%ss)\n%s\n' "$SECONDS" "$table" > "$tmp_pool"
} &

wait

printf '%s\n\n' "$(cat "$tmp_total")"
echo "$(cat "$tmp_family")"
echo
echo "$(cat "$tmp_pool")"
echo
printf 'cycle completed in %ss\n' "$SECONDS"
