#!/usr/bin/env bash
# k8s-pending.sh — just the pending pod count, plus a mowx/rtb breakdown. This is the cheap query
# (server-side field-selector, ~5s on this cluster) so it's fine on a
# tight interval. Run under viddy:
#   viddy -n 5 -d ~/.config/zsh/scripts/k8s-pending.sh

set -uo pipefail

SECONDS=0

pending_ns=(mowx rtb)
tmp_ns=$(mktemp -d)
tmp_pending=$(mktemp)
trap 'rm -rf "$tmp_pending" "$tmp_ns"' EXIT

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

wait

printf '%s\n' "$(cat "$tmp_pending")"
printf '  %s\n' "$(for ns in "${pending_ns[@]}"; do printf '%s    ' "$(cat "$tmp_ns/$ns")"; done)"
