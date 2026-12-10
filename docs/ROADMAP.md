# Roadmap

What we intend to do, in rough priority order. One `##` per initiative with a status line: `idea`, `active`, `done`, `dropped`. The plan for an initiative lives here as a checklist; when it finishes, the section shrinks to status, date and pointers into `JOURNAL.md` / `DECISIONS.md`. Current state of the system is **not** described here — that is `AGENTS.md`.

## Homelab restructure: HA control plane, push-based apps, cleanup
Status: **active** — since 2026-12-08. Decisions 2026-12-08 (three-server control plane, push-based deploys, NixOS CI removed, s145 retired, dedicated builder key, removals).
Cluster: `oracle-in-arm1` (clusterInit), `oracle-eu-arm1`, `rpi` as embedded-etcd servers that also run workloads; the four micros as tainted agents. Tuned 2026-12-08 (journal).
- [x] Three servers deployed, 3-member etcd healthy; rpi on the same k3s build (2026-12-08)
- [x] Four micros joined and tainted; performance tuning on all seven online nodes (2026-12-08)
- [x] Dedicated builder key for pro-darwin; nuc7i3 replaces s145 as x86_64 builder in both Macs' config (2026-12-08)
- [x] NixOS CI, Flux, s145, Garage, omniroute, immich-public-proxy, litellm, `_infra` and Pi-hole removed from the repo (2026-12-08)
- [x] Traefik on the servers (`profiles/traefik.nix`), pinned to `oracle-in-arm1`; Let's Encrypt via DNS-01 works, startup warnings fixed (2026-12-08)
- [x] `just deploy-all` (monitoring, cloudflared) and verify each (2026-12-08)
- [x] CARE test instance for plugs (`k8s/care`, `care.beijns.eu.org`, public via the tunnel), with the passkey plugs (2026-12-08)
- [x] London tenancy (`IaC` env `beijnsuk`, VCN `10.20.0.0/16`); `oracle-uk-micro{1,2}` on NixOS, joined and tainted (2026-12-09)
- [ ] `oracle-uk-arm-instance`: launch when London has A1 capacity (loop running), then IPv6 pass, clean plan, onboard as NixOS host (decide agent vs. builder)
- [ ] CARE: browser checks of the passkey plugs (handover §4); a Cloudflare Cache Rule so `/mfe-plugs/*` keeps the origin's `no-cache` on `remoteEntry.js`
- [ ] air-darwin: generate `~/.ssh/nix-builder_ed25519`, add its `.pub` to `profiles/nix-builder.nix`, deploy the builders, `darwin-rebuild switch` on air-darwin
- [ ] pro-darwin: grant the terminal App Management permission and re-run `darwin-rebuild switch` (home-manager part aborted 2026-12-08)
- [ ] nuc7i3 back online: clear its old k3s state, deploy it as agent + x86_64 builder
- [x] Storage design for stateful apps: Garage on the six micros, three zones, ~56 GiB usable (`docs/GARAGE-PLAN.md`, 2026-12-09)
- [x] Garage consumer 1: k3s etcd snapshots to S3 (bucket `k3s-etcd`, 2026-12-09)
- [ ] Garage consumer 2: restic for Grafana's PVC; test a restore of an etcd snapshot from Garage on a throwaway node
- [x] Vaultwarden deployed fresh on `oracle-in-arm1` with backups to R2 (3-hourly kept 1 day, daily kept 14 days), verify job and a restore drill passed (2026-12-09)
- [x] Vaultwarden: s145 data imported from air-darwin (WAL merged, 817 ciphers), signups closed, backup + verify passed (2026-12-09)
- [ ] Vaultwarden: after the user's login check, clear the staging copies of the vault database on `oracle-in-arm1` and air-darwin
- [ ] Notifications: ntfy for backup failures and Alertmanager alerts, plus a dead man's switch (Healthchecks.io) for "no backup in 4 h"
- [ ] Immich: still needs a filesystem for its library (Garage only for its backups); convert its HelmRelease to a `HelmChart`, drop the s145 `hostPath` PVs
- [ ] Check the home router's DHCP DNS does not still point at the Pi's LAN address
- [ ] Watch etcd for a week (leader changes, lease losses, slow fdatasync — rpi's SD card most of all); on 2026-12-08 k3s on oracle-in-arm1 lost its lease once under load (journal). If it recurs, consider the Frankfurt member's latency or moving the third server closer
- [x] Point `g1.beijns.eu.org` (Grafana, tailnet-only) at a server's Tailscale IP (via `v1` → `oracle-in-arm1`, 2026-12-08); optionally give it its own A record
- [ ] Consider `builders-use-substitutes = true` on the Macs so builders fetch from caches instead of receiving uploads from the Mac
- [ ] Later: a Tailscale Service (`svc:k8s-api`, raw TCP 6443) as a stable API/join address, plus its `--tls-san`; needs tagged servers, policy changes and an API token. Deferred 2026-12-08. Until then joins and `kubectl` depend on `oracle-in-arm1` being up

## Rebuild s145 on a new root disk
Status: **dropped** 2026-12-08 — s145 retired instead (decision 2026-12-08). Its salvage stays in `/Users/duck/s145-salvage/` on air-darwin; keep the old NVMe for a return/RMA only.

## Restore k3s storage health on s145
Status: **dropped** 2026-12-08 — superseded by the restructure: s145 retired, Garage removed, Immich parked.

## Decide the Frankfurt inbound Tailscale rule
Status: **idea**.
The IPv6 pass-2 apply removed a console-added security-list rule ("Tailsclae") that allowed inbound UDP 41641 from anywhere on the EU VCN. Direct connections still work via hole punching, but if `oracle-eu-arm1` (builder, nix-serve) should be directly reachable without it, add it to `IaC/vcn.tf` as a variable rather than recreating the drift.

## Re-enable automatic NixOS CI triggers
Status: **dropped** 2026-12-08 — NixOS CI removed (decision 2026-12-08).

## Revisit IPv6 as the Tailscale underlay
Status: **idea** — blocked on the Jio ↔ OCI IPv6 path.
`tailscale_ipv6_underlay` in `IaC/variables.tf` is `false` because that path silently drops full-size WireGuard packets (see `JOURNAL.md` 2026-11-19). If the ISP path changes, test with `tailscale ping --size 1300` from a Jio connection before flipping it.

## OCI Network Load Balancer + Gateway API
Status: **idea** — plan written 2026-08-14 in `anywhere/docs/GATEWAY-NLB-PLAN.md`, predates the 2026-12-08 restructure (s145 retired, three-server control plane); re-verify topology before acting.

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
