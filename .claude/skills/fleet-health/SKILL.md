---
name: fleet-health
description: Read-only health check and triage for this repo's infrastructure - the nine NixOS hosts (s145, nuc7i3, rpi, the Oracle arm and micro nodes), the k3s cluster on s145, and Flux. Use whenever the user asks whether something is up, healthy, broken, slow, degraded, down or unreachable; asks "what's the state of the fleet/cluster", "why is <app> not working", "is flux synced", "did the deploy land", "check the nodes"; or before and after any deploy, reconcile or apply, even when they don't say "health check".
---

# Fleet health

Everything here only reads state, so it needs no confirmation. Fixing what it
finds usually does (restart, reconcile, deploy, taint): report first, then ask.

## Start with the snapshot

```bash
.claude/skills/fleet-health/scripts/fleet-health.sh              # cluster + all hosts, ~20 s
.claude/skills/fleet-health/scripts/fleet-health.sh --cluster-only
.claude/skills/fleet-health/scripts/fleet-health.sh --hosts-only rpi nuc7i3
```

It prints node readiness and taints, unhealthy pods, restart counts, Flux
kustomizations and HelmReleases, the revision Flux has applied against local
`main`, and per host: systemd state, failed units, running generation, pending
reboot, root disk, memory, uptime. Lines starting with `PROBLEM:` are the
findings; the exit code is non-zero when there are any.

It uses `kubectl` with `~/.kube/s145.yaml` and SSH as `duck@<host>` over the
tailnet. If everything is unreachable, check `tailscale status` on the Mac
before suspecting the fleet.

## Reading the result

- **Flux suspended.** Kustomizations or the `flux-system` GitRepository with
  `suspend: true` mean the cluster is frozen at the listed revision and pushes
  to `main` do nothing. That is sometimes deliberate (paused during a
  migration), so ask before resuming.
- **Revision behind `main`.** Compare the applied SHA with `git log`. A
  kustomization stuck on an older SHA than its siblings failed at that commit;
  its message says why.
- **`dependency ... is not ready`** is a symptom. Fix the dependency (`infra`
  is the root; `immich-public-proxy` waits on `immich`).
- **`degraded` host.** Look at the failed units before judging: a failed
  `nixos-upgrade.service` is noise from a timer, a failed `k3s` or
  `tailscaled` is an outage.
- **Uptime of minutes on `nuc7i3`** means it lost power again (known issue:
  hard power loss during network/power events), not a clean reboot.
- **Micro without the `tiny` taint.** The taint lives outside NixOS and is
  lost when a node re-registers. Restoring it is a change: ask, then
  `ssh duck@s145 'sudo k3s kubectl taint node <micro> tiny=true:NoSchedule --overwrite'`.
- **Restart counts** are cumulative since pod creation. Check the "ago" column
  before calling something a crash loop.

## Drilling in

```bash
export KUBECONFIG=~/.kube/s145.yaml
kubectl -n <ns> describe pod <pod>            # events at the bottom are usually the answer
kubectl -n <ns> logs <pod> --previous --tail=100
kubectl get events -A --sort-by=.lastTimestamp | tail -30
kubectl -n flux-system describe kustomization <name>
kubectl -n <ns> describe helmrelease <name>

ssh duck@<host> 'systemctl --failed; journalctl -u <unit> -n 80 --no-pager'
ssh duck@<host> 'journalctl -b -1 -n 50 --no-pager'    # tail of the previous boot (unexpected reboots)
ssh duck@<host> 'sudo tailscale status | head; sudo tailscale netcheck'
```

`flux` is not on PATH outside the dev shell; `kubectl get kustomizations.kustomize.toolkit.fluxcd.io`
shows the same status, or use `nix develop -c flux get all -A` from `anywhere/`.

Where to look by symptom:

| Symptom | Look at |
|---|---|
| Public hostname down, cert errors | Traefik on s145 (`kube-system`), `hosts/s145/traefik.nix`; ACME is DNS-01 through Cloudflare, no cert-manager |
| `immich-public-proxy` down | `cloudflared` pods and the tunnel, not Traefik |
| Pod `Pending` | `nodeSelector` pinning vs node readiness, the `tiny` taint, PVC bound to another node (local-path) |
| Agent `NotReady` | `tailscaled` and `k3s` on that host; agents reach s145 at its Tailscale IP over `tailscale0` |
| SSH hangs but `tailscale ping` works | IPv6 underlay PMTU black hole between Jio and OCI; see the IaC notes in `AGENTS.md` |
| Service "not configured" on a host | missing `anywhere/secrets/<host>/secrets.yaml` silently disables it |
| Grafana / Prometheus | pinned to `oracle-in-arm1` |

Hosts are minimal. For a missing diagnostic tool use
`nix shell nixpkgs#<pkg>` on the host instead of adding it to the config.

## Reporting

Lead with the verdict (healthy, or what is broken and since when), then the
evidence, then the proposed fix and which step needs the user's go-ahead.
Separate real faults from known noise so the user does not have to.
