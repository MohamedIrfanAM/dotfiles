#!/usr/bin/env bash
# k8s-dashboard.sh — total+pending pods (+ mowx/rtb pending breakdown) on top, then nodes per machine-type
# family, then nodes per pool. Run under viddy:
#   viddy -n 240 -d ~/.config/zsh/scripts/k8s-dashboard.sh
#
# All kubectl calls run concurrently (so total time ~= the slowest single
# call, not the sum), but printed in this fixed order only after every
# call has returned — screen layout stays stable cycle to cycle. Each
# section's "(Xs)" is that query's own elapsed time since the script
# started (via bash's $SECONDS), so you can still see which one was slow.

set -uo pipefail

SECONDS=0

tmp_total=$(mktemp)
tmp_pending=$(mktemp)
tmp_family=$(mktemp)
tmp_pool=$(mktemp)
pending_ns=(mowx rtb)
tmp_ns=$(mktemp -d)
trap 'rm -rf "$tmp_total" "$tmp_pending" "$tmp_family" "$tmp_pool" "$tmp_ns"' EXIT

{
  total=$(kubectl get pods -A --no-headers 2>/dev/null | wc -l | tr -d ' ')
  printf 'TOTAL PODS: %s (%ss)' "$total" "$SECONDS" > "$tmp_total"
} &

{
  pending=$(kubectl get pods -A --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l | tr -d ' ')
  printf 'PENDING PODS: %s (%ss)' "$pending" "$SECONDS" > "$tmp_pending"
} &

# per-namespace pending breakdown (same cheap field-selector, one call each)
for ns in "${pending_ns[@]}"; do
  {
    n=$(kubectl get pods -n "$ns" --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l | tr -d ' ')
    printf '%s: %s (%ss)' "$ns" "$n" "$SECONDS" > "$tmp_ns/$ns"
  } &
done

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

printf '%s\t\t%s\n' "$(cat "$tmp_total")" "$(cat "$tmp_pending")"
printf '  %s\n\n' "$(for ns in "${pending_ns[@]}"; do printf '%s    ' "$(cat "$tmp_ns/$ns")"; done)"
echo "$(cat "$tmp_family")"
echo
echo "$(cat "$tmp_pool")"
echo
printf 'cycle completed in %ss\n' "$SECONDS"
