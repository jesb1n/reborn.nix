#!/usr/bin/env bash
# Read-only health snapshot of the NixOS fleet and the s145 k3s cluster.
# Nothing here changes state: only `kubectl get` and a fixed read-only SSH
# probe. Works with the macOS system bash (3.2).
#
# Usage: fleet-health.sh [--cluster-only|--hosts-only] [host ...]
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel 2>/dev/null) || {
  echo "fleet-health: not inside the repo" >&2; exit 2; }
FLEET_FILE="$REPO_ROOT/anywhere/lib/fleet.nix"
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/s145.yaml}"
SSH_USER=${FLEET_SSH_USER:-duck}
K="kubectl --request-timeout=15s"

do_cluster=1 do_hosts=1 hosts=""
for arg in "$@"; do
  case "$arg" in
    --cluster-only) do_hosts=0 ;;
    --hosts-only) do_cluster=0 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    -*) echo "fleet-health: unknown option $arg" >&2; exit 2 ;;
    *) hosts="$hosts $arg" ;;
  esac
done

# The inventory is the top-level attribute names of lib/fleet.nix.
fleet_hosts=$(sed -n 's/^  \([a-z0-9-]*\) = {$/\1/p' "$FLEET_FILE")
micros=$(awk '/^  [a-z0-9-]+ = \{$/ {h=$1} /class = "micro"/ {print h}' "$FLEET_FILE")
[ -n "$hosts" ] || hosts=$fleet_hosts

problems=0
section() { printf '\n== %s ==\n' "$1"; }
flag() { problems=$((problems + 1)); printf 'PROBLEM: %s\n' "$1"; }

if [ "$do_cluster" = 1 ]; then
  section "k3s nodes"
  if nodes=$($K get nodes --no-headers \
      -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,VERSION:.status.nodeInfo.kubeletVersion,TAINTS:.spec.taints[*].key' 2>&1); then
    printf '%s\n' "$nodes"
    printf '%s\n' "$nodes" | awk '$2 != "True" {print $1}' | while read -r n; do
      echo "PROBLEM: node $n is not Ready"; done
    problems=$((problems + $(printf '%s\n' "$nodes" | awk '$2 != "True"' | wc -l)))
    for h in $fleet_hosts; do
      printf '%s\n' "$nodes" | awk '{print $1}' | grep -qx "$h" || flag "fleet host $h is not a cluster node"
    done
    for m in $micros; do
      printf '%s\n' "$nodes" | awk -v m="$m" '$1 == m' | grep -q 'tiny' \
        || flag "micro $m is missing the tiny=true:NoSchedule taint"
    done
  else
    flag "kubectl cannot reach the cluster: $nodes"
    do_cluster=0
  fi
fi

if [ "$do_cluster" = 1 ]; then
  section "pods not Running/Completed"
  bad=$($K get pods -A --no-headers 2>&1 | awk '$4 != "Running" && $4 != "Completed"')
  if [ -n "$bad" ]; then printf '%s\n' "$bad"; problems=$((problems + $(printf '%s\n' "$bad" | wc -l)))
  else echo "none"; fi

  section "pods with high restart counts (>= 5)"
  $K get pods -A --no-headers 2>/dev/null | awk '$5 + 0 >= 5 {print $1, $2, "restarts=" $5, $6, $7, $8}' | grep . || echo "none"

  section "Flux kustomizations"
  ks=$($K get kustomizations.kustomize.toolkit.fluxcd.io -n flux-system --no-headers \
      -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,SUSPENDED:.spec.suspend,REVISION:.status.lastAppliedRevision,MESSAGE:.status.conditions[?(@.type=="Ready")].message' 2>&1)
  printf '%s\n' "$ks"
  n=$(printf '%s\n' "$ks" | awk '$2 != "True"' | grep -c .)
  [ "$n" = 0 ] || flag "$n Flux kustomization(s) not Ready"
  n=$(printf '%s\n' "$ks" | awk '$3 == "true"' | grep -c .)
  [ "$n" = 0 ] || flag "$n Flux kustomization(s) suspended: pushes to main will not deploy until resumed"

  section "Flux HelmReleases"
  hr=$($K get helmreleases.helm.toolkit.fluxcd.io -A --no-headers \
      -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,MESSAGE:.status.conditions[?(@.type=="Ready")].message' 2>&1)
  printf '%s\n' "$hr"
  n=$(printf '%s\n' "$hr" | awk '$3 != "True"' | grep -c .)
  [ "$n" = 0 ] || flag "$n HelmRelease(s) not Ready"

  section "Flux source vs local main"
  rev=$($K get gitrepositories.source.toolkit.fluxcd.io -n flux-system flux-system \
      -o jsonpath='{.status.artifact.revision}' 2>/dev/null)
  echo "cluster: ${rev:-unknown}"
  [ "$($K get gitrepositories.source.toolkit.fluxcd.io -n flux-system flux-system -o jsonpath='{.spec.suspend}' 2>/dev/null)" != true ] \
    || flag "Flux GitRepository flux-system is suspended: the cluster is not following main"
  echo "origin/main (last fetched): $(git -C "$REPO_ROOT" rev-parse origin/main 2>/dev/null)"
  echo "local HEAD: $(git -C "$REPO_ROOT" rev-parse HEAD)"
fi

if [ "$do_hosts" = 1 ]; then
  section "hosts (over SSH as $SSH_USER)"
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  # One fixed, read-only remote command; output is key=value lines.
  probe='echo state=$(systemctl is-system-running 2>/dev/null)
echo failed=$(systemctl --failed --no-legend --plain 2>/dev/null | awk "{print \$1}" | paste -sd, -)
echo system=$(readlink -f /run/current-system | sed "s|/nix/store/[a-z0-9]*-||")
[ "$(readlink -f /run/booted-system/kernel)" = "$(readlink -f /run/current-system/kernel)" ] && echo reboot=no || echo reboot=needed
echo disk=$(df -P / | awk "NR==2 {print \$5}")
echo mem=$(free -m | awk "/^Mem:/ {printf \"%d/%dM\", \$3, \$2}")
echo up=$(awk "{printf \"%dd%dh\", \$1/86400, (\$1%86400)/3600}" /proc/uptime)'
  for h in $hosts; do
    ( ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes \
        "$SSH_USER@$h" "$probe" >"$tmp/$h.out" 2>"$tmp/$h.err"; echo $? >"$tmp/$h.rc" ) &
  done
  wait
  printf '%-18s %-9s %-7s %-5s %-11s %-8s %s\n' HOST STATE REBOOT DISK MEM UPTIME SYSTEM
  for h in $hosts; do
    if [ "$(cat "$tmp/$h.rc")" != 0 ]; then
      printf '%-18s %s\n' "$h" "UNREACHABLE ($(head -1 "$tmp/$h.err"))"
      flag "$h unreachable over SSH"
      continue
    fi
    get() { sed -n "s/^$1=//p" "$tmp/$h.out"; }
    printf '%-18s %-9s %-7s %-5s %-11s %-8s %s\n' "$h" "$(get state)" "$(get reboot)" \
      "$(get disk)" "$(get mem)" "$(get up)" "$(get system)"
    [ "$(get state)" = running ] || flag "$h is $(get state); failed units: $(get failed)"
    d=$(get disk); d=${d%\%}
    [ "${d:-0}" -lt 85 ] || flag "$h root filesystem at ${d}%"
  done
fi

section "summary"
if [ "$problems" = 0 ]; then echo "no problems found"; else echo "$problems problem(s) flagged above"; fi
[ "$problems" = 0 ]
