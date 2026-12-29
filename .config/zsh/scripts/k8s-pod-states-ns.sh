#!/usr/bin/env bash
# k8s-pod-states-ns.sh — pod count per STATUS (Running split by READY, e.g.
# "Running (2/2)", "Running (1/2)"; CrashLoopBackOff, Pending, ...) per
# namespace (default: mowx, rtb), broken down by fleet (Argo Rollout:
# mowx, mowx-a, mowx-b, rtb-common, rtb-common-a, rtb-ebda, ...). Only
# fleets that currently have pods get a column; pods not owned by a Rollout
# (apm, crons, canary-analysis, ...) go under "other". Pass namespaces as
# args to override.
# Run under viddy:
#   viddy -n 5 -d ~/.config/zsh/scripts/k8s-pod-states-ns.sh
#   viddy -n 5 -d ~/.config/zsh/scripts/k8s-pod-states-ns.sh mowx rtb rtb-staging
#
# STATUS is kubectl's display column, so it mixes pod phases with container
# reasons: a CrashLoopBackOff pod is NOT counted under Running.
#
# Below the pod states, each fleet's KEDA scaling inputs, read from the
# HPA KEDA generates for it (keda-hpa-<scaledobject>), as current/target:
#   CPU           mowx: avg cores per pod (AverageValue, e.g. 11.3/10.3)
#                 rtb:  avg utilisation of requests (e.g. 76%/75%)
#   CONC-REQ/POD  app_concurrent_requests (KEDA prometheus trigger), avg per pod
#   REPLICAS      current->desired [min-max]
# A fleet whose current is over target on either metric is scaling up.
# "-" = no HPA (e.g. ScaledObject paused). Needs jq.
#
# Three kubectl calls per namespace (pods, rollout names, HPAs), all
# concurrent, printed in arg order after every call has returned. "(Xs)" is
# that namespace's own elapsed time.

set -uo pipefail

SECONDS=0

namespaces=("$@")
(( ${#namespaces[@]} )) || namespaces=(mowx rtb)

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

# HPA JSON -> "rollout \t cpu \t conc-req \t replicas" per HPA
HPA_JQ='
def q: if . == null then null else tostring
  | if endswith("m") then (.[0:-1] | tonumber / 1000)
    elif endswith("k") then (.[0:-1] | tonumber * 1000)
    else tonumber end end;
def r1: if . == null then "?" else (. * 10 | round / 10 | tostring) end;
.items[]
| (.spec.metrics // []) as $sm
| (.status.currentMetrics // []) as $cm
| ([$sm[] | select(.type == "Resource" and .resource.name == "cpu") | .resource.target][0]) as $ct
| ([$cm[] | select(.type == "Resource" and .resource.name == "cpu") | .resource.current][0]) as $cc
| ([$sm[] | select(.type == "External") | .external.target.averageValue][0] | q) as $et
| ([$cm[] | select(.type == "External") | .external.current.averageValue][0] | q) as $ec
| [ .spec.scaleTargetRef.name,
    (if $ct == null then "-"
     elif $ct.type == "Utilization" then "\($cc.averageUtilization // "?")%/\($ct.averageUtilization)%"
     else "\($cc.averageValue | q | r1)/\($ct.averageValue | q | r1)" end),
    (if $et == null then "-" else "\($ec | r1)/\($et | r1)" end),
    "\(.status.currentReplicas // "?")->\(.status.desiredReplicas // "?") [\(.spec.minReplicas)-\(.spec.maxReplicas)]"
  ] | @tsv'

for ns in "${namespaces[@]}"; do
  {
    kubectl -n "$ns" get rollouts.argoproj.io -o name 2>/dev/null \
      | sed 's|.*/||' > "$tmpdir/$ns.rollouts" &
    kubectl -n "$ns" get pods --no-headers 2>/dev/null > "$tmpdir/$ns.pods" &
    kubectl -n "$ns" get hpa -o json 2>/dev/null \
      | jq -r "$HPA_JQ" 2>/dev/null > "$tmpdir/$ns.hpa" &
    wait

    # matrix: rows = STATUS, columns = TOTAL + each fleet with pods + other.
    # A pod belongs to rollout R if its name is R-<rs-hash>-<xxxxx>.
    # First input file is the HPA metrics, second the pods.
    table=$(awk -v rollouts="$(tr '\n' ' ' < "$tmpdir/$ns.rollouts")" -v hpafile="$tmpdir/$ns.hpa" '
      BEGIN { nr = split(rollouts, ra, " "); for (i = 1; i <= nr; i++) isro[ra[i]] = 1 }
      FILENAME == hpafile {
        if (split($0, h, "\t") >= 4) { cpu[h[1]] = h[2]; conc[h[1]] = h[3]; reps[h[1]] = h[4] }
        next
      }
      NF {
        st = ($3 == "Running") ? $3 " (" $2 ")" : $3
        f = $1; sub(/-[a-z0-9]+-[a-z0-9]+$/, "", f)
        if (!(f in isro)) f = "other"
        tot++; fc[f]++; sc[st]++; c[st, f]++
      }
      END {
        # columns: fleets by pod count desc, "other" last (only if there are fleets)
        nf = 0
        for (f in fc) if (f != "other") cols[++nf] = f
        for (i = 1; i <= nf; i++) for (j = i + 1; j <= nf; j++)
          if (fc[cols[j]] > fc[cols[i]]) { t = cols[i]; cols[i] = cols[j]; cols[j] = t }
        if (nf && ("other" in fc)) cols[++nf] = "other"

        # rows: statuses by count desc
        ns_ = 0
        for (s in sc) rows[++ns_] = s
        for (i = 1; i <= ns_; i++) for (j = i + 1; j <= ns_; j++)
          if (sc[rows[j]] > sc[rows[i]]) { t = rows[i]; rows[i] = rows[j]; rows[j] = t }

        printf "STATUS\tTOTAL"; for (i = 1; i <= nf; i++) printf "\t%s", cols[i]; print ""
        printf "TOTAL\t%d", tot; for (i = 1; i <= nf; i++) printf "\t%d", fc[cols[i]]; print ""
        for (r = 1; r <= ns_; r++) {
          printf "%s\t%d", rows[r], sc[rows[r]]
          for (i = 1; i <= nf; i++) printf "\t%s", ((rows[r], cols[i]) in c) ? c[rows[r], cols[i]] : "-"
          print ""
        }

        # KEDA scaling inputs per fleet (only if any shown fleet has an HPA)
        any = 0
        for (i = 1; i <= nf; i++) if (cols[i] in cpu) any = 1
        if (!any) exit
        printf "--\t--"; for (i = 1; i <= nf; i++) printf "\t--"; print ""
        printf "CPU (cur/target)\t-";         for (i = 1; i <= nf; i++) printf "\t%s", (cols[i] in cpu)  ? cpu[cols[i]]  : "-"; print ""
        printf "CONC-REQ/POD (cur/target)\t-"; for (i = 1; i <= nf; i++) printf "\t%s", (cols[i] in conc) ? conc[cols[i]] : "-"; print ""
        printf "REPLICAS cur->des [min-max]\t-"; for (i = 1; i <= nf; i++) printf "\t%s", (cols[i] in reps) ? reps[cols[i]] : "-"; print ""
      }' "$tmpdir/$ns.hpa" "$tmpdir/$ns.pods" | column -t -s $'\t')
    printf '%s (%ss)\n%s\n' "$ns" "$SECONDS" "${table:-<no pods>}" > "$tmpdir/$ns"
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
