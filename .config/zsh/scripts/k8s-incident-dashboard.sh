#!/usr/bin/env bash
# k8s-incident-dashboard.sh — on-call incident view, grouped by workload
# (Deployment / Rollout / StatefulSet / DaemonSet / CronJob / workflow)
# instead of one line per pod. Run under viddy:
#   viddy -n 60 -d ~/.config/zsh/scripts/k8s-incident-dashboard.sh            # whole cluster (~25s)
#   viddy -n 30 -d ~/.config/zsh/scripts/k8s-incident-dashboard.sh mowx rtb   # only these namespaces
#
# Sections:
#   SUMMARY               pod counts by state, one line
#   UNHEALTHY WORKLOADS   workloads with any pod not Running+fully-ready,
#                         per-state breakdown, worst first
#   CRASHLOOPING          CrashLoopBackOff / OOMKilled / restarting pods per
#                         workload, with one pod to `kubectl logs --previous`
#   NODES                 NotReady / cordoned counts, NotReady per node pool
#   HPA                   only HPAs pinned at max or still scaling
#   PENDING PVCS
#   WARNING EVENTS        last 10m, grouped by namespace + reason + object.
#                         Only with namespace args: cluster-wide events take
#                         ~3min here (50k+ events). EVENTS=1 forces them on.
#
# Noise filters (env vars):
#   IGNORE_NS   namespaces left out of the workload sections when running
#               cluster-wide (default "kube-system alloy": DaemonSets there
#               churn with spot nodes). IGNORE_NS= shows everything.
#   Pods left behind by preempted/shut-down nodes (NodeShutdown,
#   ContainerStatusUnknown, Init:ContainerStatusUnknown) are counted once in
#   SUMMARY as "ghost" and not listed per workload.
#
# Pods are listed once (kubectl's table output, the cheap server-side one)
# and every pod section is computed from that single listing. Workload is
# derived from the pod name: hash/ordinal suffixes are stripped, and so are
# all-digit segments of 6+ chars (CronJob / workflow run ids), so every run
# of a CronJob groups together.
#
# All kubectl calls run concurrently and print in a fixed order once all
# have returned. "(Xs)" is that query's own elapsed time.

set -uo pipefail

SECONDS=0
TOP=${TOP:-15}                       # rows per section
IGNORE_NS=${IGNORE_NS-kube-system alloy}
EVENTS_MAX_MIN=10                    # warning events seen within N minutes

namespaces=("$@")
events=${EVENTS:-$(( ${#namespaces[@]} > 0 ))}
(( ${#namespaces[@]} )) && IGNORE_NS=""   # explicit namespaces: show them all

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

GHOST='^(NodeShutdown|ContainerStatusUnknown|Init:ContainerStatusUnknown)$'

# pod name -> workload name (see header). Shared by pod + event sections.
WL_AWK='
function wl(name,   a, n, last, prev, out, i, keep) {
  if (name ~ /^kube-proxy-/) return "kube-proxy"
  n = split(name, a, "-")
  if (n < 2) return name
  last = a[n]; prev = a[n-1]
  if (n >= 3 && length(last) == 5 && length(prev) >= 6 && length(prev) <= 10 && prev ~ /^[a-z0-9]+$/ && prev ~ /[0-9]/)
    keep = n - 2                      # deployment / rollout / cronjob
  else if (last ~ /^[0-9]+$/ || length(last) == 5)
    keep = n - 1                      # statefulset / daemonset / job / workflow
  else
    keep = n
  out = ""
  for (i = 1; i <= keep; i++) {
    if (i > 1 && a[i] ~ /^[0-9]+$/ && length(a[i]) >= 6) continue   # run ids
    out = (out == "") ? a[i] : out "-" a[i]
  }
  return out
}'

# ---- fetch everything concurrently ----
{
  if (( ${#namespaces[@]} )); then
    for ns in "${namespaces[@]}"; do
      kubectl get pods -n "$ns" --no-headers 2>/dev/null | awk -v ns="$ns" '{print ns, $1, $2, $3, $4}' &
    done
    wait
  else
    kubectl get pods -A --no-headers 2>/dev/null | awk '{print $1, $2, $3, $4, $5}'
  fi > "$tmp/pods"
  printf '%s' "$SECONDS" > "$tmp/pods.t"
} &

{
  kubectl get nodes --no-headers 2>/dev/null > "$tmp/nodes"
  printf '%s' "$SECONDS" > "$tmp/nodes.t"
} &

{
  kubectl get hpa -A --no-headers \
    -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,MIN:.spec.minReplicas,MAX:.spec.maxReplicas,CUR:.status.currentReplicas,DES:.status.desiredReplicas' \
    2>/dev/null > "$tmp/hpa"
  printf '%s' "$SECONDS" > "$tmp/hpa.t"
} &

{
  kubectl get pvc -A --field-selector=status.phase=Pending --no-headers 2>/dev/null > "$tmp/pvc"
  printf '%s' "$SECONDS" > "$tmp/pvc.t"
} &

if (( events )); then
  {
    # table output: NS LAST-SEEN TYPE REASON OBJECT MESSAGE...
    if (( ${#namespaces[@]} )); then
      for ns in "${namespaces[@]}"; do
        kubectl get events -n "$ns" --field-selector type=Warning --no-headers 2>/dev/null \
          | awk -v ns="$ns" '{print ns, $1, $3, $4}' &
      done
      wait
    else
      kubectl get events -A --field-selector type=Warning --no-headers 2>/dev/null \
        | awk '{print $1, $2, $4, $5}'
    fi > "$tmp/events"
    printf '%s' "$SECONDS" > "$tmp/events.t"
  } &
fi

wait

# keep rows whose first column (namespace) is wanted
ns_filter() {
  if (( ${#namespaces[@]} )); then
    awk -v list=" ${namespaces[*]} " 'index(list, " " $1 " ")'
  else
    awk -v list=" $IGNORE_NS " '!index(list, " " $1 " ")'
  fi
}

# print a tab-separated file as a table under a header, capped at TOP rows
table() {   # table <file> <header>
  if [[ -s "$1" ]]; then
    { printf '%s\n' "$2"; head -n "$TOP" "$1"; } | column -t -s $'\t'
    local more=$(( $(wc -l < "$1") - TOP ))
    (( more > 0 )) && echo "... $more more"
  else
    echo "<none>"
  fi
  return 0
}

# ---- SUMMARY ----
printf 'SUMMARY (%ss)  ' "$(cat "$tmp/pods.t")"
awk -v ghost="$GHOST" '{
    n++
    split($3, r, "/")
    if ($4 == "Running" && r[1] == r[2]) ok++
    else if ($4 == "Running") nr++
    else if ($4 == "Completed") done++
    else if ($4 ~ ghost) gh++
    else s[$4]++
  }
  END {
    printf "total %d | healthy %d | running-notready %d | ghost %d | completed %d", n, ok, nr, gh, done
    for (k in s) printf " | %s %d", k, s[k]
    print ""
  }' "$tmp/pods"
[[ -n "$IGNORE_NS" ]] && echo "(workload sections skip: $IGNORE_NS — IGNORE_NS= to include)"
echo

# ---- UNHEALTHY WORKLOADS ----
echo "UNHEALTHY WORKLOADS (worst first)"
ns_filter < "$tmp/pods" | awk -v ghost="$GHOST" "$WL_AWK"'
  {
    w = $1 SUBSEP wl($2)
    if ($4 ~ ghost || $4 == "Completed") next
    pods[w]++
    split($3, r, "/")
    if ($4 == "Running" && r[1] == r[2]) { ok[w]++; next }
    st = ($4 == "Running") ? "NotReady(" $3 ")" : $4
    bad[w]++
    if (!((w, st) in c)) states[w] = states[w] " " st
    c[w, st]++
  }
  END {
    for (w in bad) {
      split(w, k, SUBSEP)
      m = split(substr(states[w], 2), sl, " ")
      prob = ""
      for (i = 1; i <= m; i++) prob = prob sl[i] ":" c[w, sl[i]] " "
      printf "%d\t%s\t%s\t%d/%d\t%s\n", bad[w], k[1], k[2], ok[w], pods[w], prob
    }
  }' | sort -t $'\t' -k1,1nr -k2,2 -k3,3 > "$tmp/unhealthy"
table "$tmp/unhealthy" $'BAD\tNAMESPACE\tWORKLOAD\tHEALTHY\tPROBLEMS'
echo

# ---- CRASHLOOPING ----
echo "CRASHLOOPING / OOMKILLED / RESTARTING"
ns_filter < "$tmp/pods" | awk "$WL_AWK"'
  {
    split($3, r, "/")
    healthy = ($4 == "Running" && r[1] == r[2]) || $4 == "Completed"
    rs = $5 + 0
    if (!($4 ~ /CrashLoopBackOff|OOMKilled/ || (!healthy && rs >= 3))) next
    w = $1 SUBSEP wl($2)
    n[w]++
    if (!(w in max) || rs > max[w]) { max[w] = rs; pod[w] = $2 }
  }
  END {
    for (w in n) {
      split(w, k, SUBSEP)
      printf "%d\t%s\t%s\t%d\t%s\n", n[w], k[1], k[2], max[w], pod[w]
    }
  }' | sort -t $'\t' -k1,1nr -k2,2 -k3,3 > "$tmp/crash"
table "$tmp/crash" $'PODS\tNAMESPACE\tWORKLOAD\tMAX-RESTARTS\tEXAMPLE-POD (kubectl logs --previous)'
echo

# ---- NODES ----
printf 'NODES (%ss)  ' "$(cat "$tmp/nodes.t")"
awk '{ n++; if ($2 !~ /^Ready/) nr++; if ($2 ~ /SchedulingDisabled/) cd++ }
  END { printf "total %d | notready %d | cordoned %d\n", n, nr, cd }' "$tmp/nodes"
# node name minus the trailing -xxxx is its instance group, i.e. pool+zone
awk '$2 !~ /^Ready/ { sub(/-[a-z0-9]+$/, "", $1); c[$1]++ }
  END { for (p in c) printf "%d\t%s\n", c[p], p }' "$tmp/nodes" \
  | sort -t $'\t' -k1,1nr -k2,2 -k3,3 > "$tmp/nodes.f"
[[ -s "$tmp/nodes.f" ]] && table "$tmp/nodes.f" $'NOTREADY\tNODE-GROUP'
echo

# ---- HPA ----
echo "HPA AT MAX OR SCALING ($(cat "$tmp/hpa.t")s)"
ns_filter < "$tmp/hpa" \
  | awk '$5 ~ /^[0-9]+$/ && ($5 + 0 >= $4 + 0 || $6 != $5) {
      flag = ($5 + 0 >= $4 + 0) ? "AT-MAX" : (($6 + 0 > $5 + 0) ? "SCALING-UP" : "SCALING-DOWN")
      printf "%s\t%s\t%s\t%s\t%s\t%s\n", $1, $2, $5, $6, $3 "-" $4, flag
    }' > "$tmp/hpa.f"
table "$tmp/hpa.f" $'NAMESPACE\tHPA\tCURRENT\tDESIRED\tMIN-MAX\tFLAG'
echo

# ---- PENDING PVCS ----
echo "PENDING PVCS ($(cat "$tmp/pvc.t")s)"
ns_filter < "$tmp/pvc" | awk '{printf "%s\t%s\n", $1, $2}' > "$tmp/pvc.f"
table "$tmp/pvc.f" $'NAMESPACE\tPVC'
echo

# ---- WARNING EVENTS ----
if (( events )); then
  echo "WARNING EVENTS, last ${EVENTS_MAX_MIN}m ($(cat "$tmp/events.t")s)"
  ns_filter < "$tmp/events" \
    | awk -v maxm="$EVENTS_MAX_MIN" "$WL_AWK"'
        # $2 is LAST SEEN: 45s, 3m17s, 12m, 5h, 2d ...
        $2 ~ /^[0-9]+s$/ || ($2 ~ /^[0-9]+m([0-9]+s)?$/ && $2 + 0 <= maxm) {
          split($4, o, "/")
          obj = (o[1] == "pod") ? wl(o[2]) : $4
          c[$1 "\t" $3 "\t" obj]++
        }
        END { for (k in c) printf "%d\t%s\n", c[k], k }' \
    | sort -t $'\t' -k1,1nr -k2,2 -k3,3 > "$tmp/events.f"
  table "$tmp/events.f" $'EVENTS\tNAMESPACE\tREASON\tOBJECT'
else
  echo "WARNING EVENTS: skipped cluster-wide (~3min). Pass namespaces, or EVENTS=1."
fi
echo

printf 'cycle completed in %ss\n' "$SECONDS"
