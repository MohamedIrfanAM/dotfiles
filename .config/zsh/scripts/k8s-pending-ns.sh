#!/usr/bin/env bash
# k8s-pending-ns.sh — pending pod count per namespace (default: mowx, rtb).
# Same cheap server-side field-selector as k8s-pending.sh, scoped to each
# namespace. Pass namespaces as args to override. Run under viddy:
#   viddy -n 5 -d ~/.config/zsh/scripts/k8s-pending-ns.sh
#   viddy -n 5 -d ~/.config/zsh/scripts/k8s-pending-ns.sh mowx rtb rtb-staging
#
# One kubectl call per namespace, all concurrent, printed in arg order
# after every call has returned. "(Xs)" is that query's own elapsed time.

set -uo pipefail

SECONDS=0

namespaces=("$@")
(( ${#namespaces[@]} )) || namespaces=(mowx rtb)

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

for ns in "${namespaces[@]}"; do
  {
    pending=$(kubectl get pods -n "$ns" --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l | tr -d ' ')
    printf '%s\t%s\t(%ss)\n' "$ns" "$pending" "$SECONDS" > "$tmpdir/$ns"
  } &
done

wait

echo "PENDING PODS PER NAMESPACE"
{
  printf 'NAMESPACE\tPENDING\tTIME\n'
  for ns in "${namespaces[@]}"; do cat "$tmpdir/$ns"; done
} | column -t -s $'\t'
echo
printf 'cycle completed in %ss\n' "$SECONDS"
