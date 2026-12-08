---
name: fleet-health
description: Read-only health check and triage for this repo's infrastructure - the eight NixOS hosts (the three k3s servers oracle-in-arm1, oracle-eu-arm1 and rpi, the four Oracle micros, nuc7i3) and the k3s cluster. Use whenever the user asks whether something is up, healthy, broken, slow, degraded, down or unreachable; asks "what's the state of the fleet/cluster", "why is <app> not working", "did the deploy land", "check the nodes", "is etcd healthy"; or before and after any deploy or apply, even when they don't say "health check".
---

# Fleet health

Everything here only reads state, so it needs no confirmation. Fixing what it
finds usually does (restart, deploy, apply, taint): report first, then ask.

## Start with the snapshot

```bash
.claude/skills/fleet-health/scripts/fleet-health.sh              # cluster + all hosts, ~20 s
.claude/skills/fleet-health/scripts/fleet-health.sh --cluster-only
.claude/skills/fleet-health/scripts/fleet-health.sh --hosts-only rpi nuc7i3
```

It prints node readiness and taints, unhealthy pods, restart counts, k3s
`HelmChart`s, failed Jobs (including `helm-install-*`), Ready control-plane
servers, and per host: systemd state, failed units, running generation, pending
reboot, root disk, memory, uptime. Lines starting with `PROBLEM:` are the
findings; the exit code is non-zero when there are any.

It uses `kubectl` with `~/.kube/homelab.yaml` (`just kubeconfig` in
`anywhere/` rewrites it) and SSH as `duck@<host>` over the
tailnet. If everything is unreachable, check `tailscale status` on the Mac
before suspecting the fleet.

## Reading the result

- **Nothing watches Git.** The cluster runs whatever was last applied with
  `just deploy <app>`; a committed change is not live until then. Use
  `just diff <app>` (from `anywhere/`) to see whether the repo and the cluster
  differ.
- **Fewer than three Ready servers.** `oracle-in-arm1`, `oracle-eu-arm1` and
  `rpi` form the embedded-etcd control plane; with one down the cluster still
  works, with two down etcd has lost quorum and the API stops accepting writes.
- **`nuc7i3` is not a cluster node.** Known: it is offline and has not joined
  yet. Treat it as noise until it is back.
- **`degraded` host.** Look at the failed units before judging: a failed
  `nixos-upgrade.service` is noise from a timer, a failed `k3s` or
  `tailscaled` is an outage.
- **Uptime of minutes on `nuc7i3`** means it lost power again (known issue:
  hard power loss during network/power events), not a clean reboot.
- **Micro without the `tiny` taint.** The taint lives outside NixOS and is
  lost when a node re-registers. Restoring it is a change: ask, then
  `just taint-tiny` from `anywhere/`.
- **Restart counts** are cumulative since pod creation. Check the "ago" column
  before calling something a crash loop.

## Drilling in

```bash
export KUBECONFIG=~/.kube/homelab.yaml
kubectl -n <ns> describe pod <pod>            # events at the bottom are usually the answer
kubectl -n <ns> logs <pod> --previous --tail=100
kubectl get events -A --sort-by=.lastTimestamp | tail -30
kubectl -n <ns> get helmchart <name> -o yaml      # k3s HelmChart; status.jobName is the install Job
kubectl -n <ns> logs job/helm-install-<name> --tail=100   # the install Job runs in the HelmChart's namespace

ssh duck@<host> 'systemctl --failed; journalctl -u <unit> -n 80 --no-pager'
ssh duck@<host> 'journalctl -b -1 -n 50 --no-pager'    # tail of the previous boot (unexpected reboots)
ssh duck@<host> 'sudo tailscale status | head; sudo tailscale netcheck'
```

Where to look by symptom:

| Symptom | Look at |
|---|---|
| Public hostname down, cert errors | Traefik (`kube-system`, pinned to `oracle-in-arm1`), `profiles/traefik.nix`; ACME is DNS-01 through Cloudflare, no cert-manager |
| Pod `Pending` | `nodeSelector` pinning vs node readiness, the `tiny` taint, PVC bound to another node (local-path) |
| Node `NotReady` | `tailscaled` and `k3s` on that host; agents register through `oracle-in-arm1`'s Tailscale IP (`100.117.227.112`) over `tailscale0` |
| API slow or timing out | etcd across Mumbai/Frankfurt/home: `journalctl -u k3s` on the servers for `slow` / `leader` messages |
| SSH hangs but `tailscale ping` works | IPv6 underlay PMTU black hole between Jio and OCI; see the IaC notes in `AGENTS.md` |
| Service "not configured" on a host | missing `anywhere/secrets/<host>/secrets.yaml` silently disables it |
| Grafana / Prometheus | pinned to `oracle-in-arm1`; installed by the `kube-prometheus-stack` HelmChart |

Hosts are minimal. For a missing diagnostic tool use
`nix shell nixpkgs#<pkg>` on the host instead of adding it to the config.

## Reporting

Lead with the verdict (healthy, or what is broken and since when), then the
evidence, then the proposed fix and which step needs the user's go-ahead.
Separate real faults from known noise so the user does not have to.
