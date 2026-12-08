# Roadmap

What we intend to do, in rough priority order. One `##` per initiative with a status line: `idea`, `active`, `done`, `dropped`. The plan for an initiative lives here as a checklist; when it finishes, the section shrinks to status, date and pointers into `JOURNAL.md` / `DECISIONS.md`. Current state of the system is **not** described here — that is `AGENTS.md`.

## Three-server k3s control plane
Status: **active** — since 2026-12-08. Decision 2026-12-08.
Servers deployed 2026-12-08 (journal): `oracle-in-arm1` (clusterInit), `oracle-eu-arm1` and `rpi` are embedded-etcd servers; agents register through `oracle-in-arm1`. Pi-hole removed from rpi in the same change. A fresh cluster; nothing is restored from s145.
- [x] Before deploying rpi: move DNS off Pi-hole (tailnet DNS was already AdGuard; home router not checked) — Tailscale admin → DNS (global nameserver `100.118.166.120` / "Override local DNS") and the home router's DHCP DNS, if either points at the Pi
- [ ] Fix the operator Mac's SSH agent (refuses to sign) and verify `oracle-in-micro2`'s missing host key out of band
- [x] Clear old-cluster state on the seven online nodes (2026-12-08; no local-path data was on them; journal 2026-12-08)
- [ ] Same for `nuc7i3` when it is back online (it may hold `omniroute` data — check `/var/lib/rancher/k3s/storage` first)
- [x] Deploy the three servers; 3-member etcd healthy (2026-12-08)
- [ ] Deploy the four micros as agents (need an x86 builder: s145/nuc7i3 back, or the nixos-ci release path) and re-apply `tiny` taints
- [ ] Fix `/etc/nix/fleet-builder-key` on both Macs: it is `~/.ssh/id_ed25519`, which no host authorizes (journal 2026-12-08); a dedicated builder key is the preferred fix
- [ ] Watch rpi's etcd (leader changes, slow fsync warnings) for a week
- [ ] Deliver Traefik's HelmChartConfig + Cloudflare ACME secret to the servers (today only `hosts/s145/traefik.nix` does it)
- [ ] Bootstrap Flux on the new cluster; re-apply the `tiny` taints; new kubeconfig in `~/.kube/`
- [ ] Re-pin or park the s145-pinned apps (`immich`, `immich-public-proxy`, `vaultwarden`); restore Vaultwarden from `~/s145-salvage/`
- [ ] Rework `scripts/fleet-reconcile` for several servers (it validates exactly one and routes health checks through it)
- [ ] Turn s145 into an agent at its rebuild; with the current config it would join as a fourth server
- [ ] Later: a Tailscale Service (`svc:k8s-api`, raw TCP 6443) as a stable API/join address, plus its `--tls-san`; needs tagged servers, policy changes and an API token. Deferred 2026-12-08. Until then joins and `kubectl` depend on `oracle-in-arm1` being up

## Rebuild s145 on a new root disk
Status: **active** — since 2026-11-24. Journal 2026-11-22 to 24.
The root NVMe drops under sustained I/O on any host; s145 is down. Essential state is salvaged to `~/s145-salvage/` on pro-darwin (age key, SSH host keys, Tailscale, k3s tokens + recovered SQLite, Traefik acme.json, Vaultwarden, Garage meta, journals).
- [ ] Choose the new root: the 500 GB WD Blue SATA already in the laptop (data currently on it must move first), or a replacement NVMe
- [ ] `nixos-anywhere` install (fleet-add-host skill) with the salvaged `/var/lib/sops-nix/key.txt`, `/etc/ssh` host keys and `/etc/machine-id` restored before first boot so sops, known_hosts and builder trust keep working
- [ ] Restore `/var/lib/tailscale`, `/var/lib/nixos`, the k3s server dir with `state.db.recovered`, and the three local-path volumes; bootstrap Flux; re-apply the `tiny` taints
- [ ] Decide whether to keep Garage at all (its NVMe data volume was empty)
- [ ] Commit the s145 config (kernel params kept, harmless) once the host is back; keep the old NVMe for a return/RMA, never as a disk again

## Restore k3s storage health on s145
Status: **idea** — observed 2026-11-19, no plan yet.
Garage has two dead layout nodes and Immich's data is missing on the 500 GB data disk; the workload replicas were scaled down during the IPv6 work (`~/k3s-backup/replicas-before-scaledown.txt` on pro-darwin). Needs a decision on whether Garage stays at all now that OpenTofu state no longer depends on it.
- [ ] Inventory what is on the data disk and what each PVC expects
- [ ] Decide Garage's future (keep for app storage, or remove `k8s/garage` and its Flux registration)
- [ ] Restore or re-create Immich data, then scale replicas back up

## Decide the Frankfurt inbound Tailscale rule
Status: **idea**.
The IPv6 pass-2 apply removed a console-added security-list rule ("Tailsclae") that allowed inbound UDP 41641 from anywhere on the EU VCN. Direct connections still work via hole punching, but if `oracle-eu-arm1` (builder, nix-serve) should be directly reachable without it, add it to `IaC/vcn.tf` as a variable rather than recreating the drift.

## Re-enable automatic NixOS CI triggers
Status: **idea**.
`nixos-ci.yml` and `nixos-reconcile.yml` are `workflow_dispatch`-only and `docs/CICD.md` still describes PR/push/schedule triggers. Either restore the triggers or rewrite `docs/CICD.md` to match.

## Revisit IPv6 as the Tailscale underlay
Status: **idea** — blocked on the Jio ↔ OCI IPv6 path.
`tailscale_ipv6_underlay` in `IaC/variables.tf` is `false` because that path silently drops full-size WireGuard packets (see `JOURNAL.md` 2026-11-19). If the ISP path changes, test with `tailscale ping --size 1300` from a Jio connection before flipping it.

## OCI Network Load Balancer + Gateway API
Status: **idea** — plan written 2026-08-14 in `anywhere/docs/GATEWAY-NLB-PLAN.md`, predates the s145 control-plane migration; re-verify topology before acting.

## Read-only Kubernetes MCP viewer
Status: **idea** — design draft in `anywhere/docs/MCP-VIEWER-PLAN.md` (2026-08-14), not approval to create credentials. A read-only `kubernetes-mcp-server` already runs on pro-darwin; decide whether the in-cluster variant is still wanted.

## OpenWrt bridge mode to remove double NAT at home
Status: **idea** — plan in `anywhere/docs/OPENWRT-BRIDGE-PLAN.md` (2026-10-06). Note the live router is the jidu6101 (JioRouter AX6000, OpenWrt 25.12), not the jidu6811 the plan names.

## Dual-stack OCI VCNs
Status: **done** 2026-11-20. Journal 2026-11-19 and 2026-11-20; decision 2026-11-19 (IPv6 in place) and 2026-11-19 (Tailscale stays on IPv4).

## OpenTofu state off the home cluster
Status: **done** 2026-11-20. Journal 2026-11-20; decision 2026-11-20 (Cloudflare R2).

## Single agent rulebook
Status: **done** 2026-11-22. Journal 2026-11-22; decision 2026-11-22.
