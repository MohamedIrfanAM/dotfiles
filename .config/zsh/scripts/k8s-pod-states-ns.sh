#!/usr/bin/env bash
# k8s-pod-states-ns.sh — pod count per STATUS (Running split by READY, e.g.
# "Running (2/2)", "Running (1/2)"; CrashLoopBackOff, Pending, ...) per
# namespace (default: mowx, rtb), plus TOTAL. Pass namespaces as args to
# override.
# Run under viddy:
#   viddy -n 5 -d ~/.config/zsh/scripts/k8s-pod-states-ns.sh
#   viddy -n 5 -d ~/.config/zsh/scripts/k8s-pod-states-ns.sh mowx rtb rtb-staging
#
# STATUS is kubectl's display column, so it mixes pod phases with container
# reasons: a CrashLoopBackOff pod is NOT counted under Running.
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
    # one row per STATUS; Running is further split by READY, e.g.
    # "Running (1/2)". Other states are ~always 0/N, so READY is noise there.
    table=$(kubectl -n "$ns" get pods --no-headers 2>/dev/null \
      | awk 'NF { n++; s[$3 == "Running" ? $3 " (" $2 ")" : $3]++ }
        END {
          for (k in s) printf "%s\t%d\n", k, s[k]
          printf "TOTAL\t%d\n", n
        }' \
      | sort -t $'\t' -k2 -nr \
      | { printf 'STATUS\tPODS\n'; cat; } \
      | column -t -s $'\t')
    printf '%s (%ss)\n%s\n' "$ns" "$SECONDS" "$table" > "$tmpdir/$ns"
  } &
done

wait

echo "POD STATES PER NAMESPACE"
echo
for ns in "${namespaces[@]}"; do
  cat "$tmpdir/$ns"
  echo
done
printf 'cycle completed in %ss\n' "$SECONDS"
