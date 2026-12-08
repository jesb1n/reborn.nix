# Decisions

Append-only. One `## YYYY-MM-DD: title` per decision with context, options, choice and consequences. Never edit an entry; a change of mind is a new entry that names the one it supersedes. Newest at the bottom.

## 2026-11-19: Enable IPv6 on the existing OCI VCNs in place

**Context.** Both VCNs were IPv4-only. Oracle allows enabling IPv6 on an existing VCN and subnet, and the OCI Terraform provider marks `is_ipv6enabled` and the subnet `ipv6cidr_block` as in-place updates, but `create_vnic_details.assign_ipv6ip` as ForceNew.

**Options.** (a) Recreate VCNs and instances dual-stack. (b) Enable in place and add addresses to the existing VNICs. (c) Stay IPv4-only.

**Decision.** (b). VCN `is_ipv6enabled = true`, one Oracle-allocated /56, the public subnet takes the first /64, `::/0` via the Internet Gateway, explicit IPv6 security rules, and one `oci_core_ipv6` per instance attached to the primary VNIC found through `oci_core_vnic_attachments`. `assign_ipv6ip` is never set.

**Consequences.** No instance was replaced. IPv6 cannot be disabled again on OCI. The rollout is two passes (`TARGET=oci_core_vcn.vcn` first) because the provider leaves `ipv6cidr_blocks` empty at plan time; an untargeted first pass fails with "inconsistent final plan" after the VCN update has already succeeded. Hosts needed no NixOS change: NetworkManager picks up DHCPv6 and router advertisements.

## 2026-11-19: Keep Tailscale on the IPv4 underlay for the OCI hosts

**Context.** Minutes after the Mumbai hosts got global IPv6 addresses, Tailscale on both Jio-connected machines (pro-darwin, s145) switched to direct IPv6 paths. Small packets passed, packets above about 1300 bytes vanished, so SSH over the tailnet hung at key exchange while `tailscale ping` succeeded. ICMPv6 Packet Too Big was allowed inbound and the hosts were healthy; the loss is on the Jio ↔ OCI path and a reboot changes nothing.

**Options.** (a) Lower route MTU on the hosts (fixes one direction only, needs SSH we did not have). (b) nftables rule on the hosts to drop UDP 41641 over IPv6 (needs SSH). (c) Make the OCI security list's IPv6 egress skip UDP from the Tailscale port so hosts never discover an IPv6 endpoint. (d) Roll IPv6 back (impossible on OCI).

**Decision.** (c), as `tailscale_ipv6_underlay = false` (default) in `IaC/variables.tf`: IPv6 egress is split into TCP, ICMPv6 and UDP from source ports 1–41640 and 41642–65535. Chosen because it was the only fix applicable from OpenTofu while locked out, and it is a reversible toggle.

**Consequences.** Tailscale uses IPv4 direct paths again; everything else on the hosts has full IPv6. Frankfurt inherited the rule before its pass 2 and never lost SSH. The toggle must not be "simplified" back to a single `::/0` rule.

## 2026-11-20: Store OpenTofu state in Cloudflare R2

**Context.** The Garage S3 endpoint on s145 stopped answering (cluster storage unhealthy, two dead layout nodes). State was temporarily driven from local copies of the last Garage snapshots. A backend was needed that does not depend on the home cluster being up or on Tailscale.

**Options.** (a) Commit sops-encrypted state to git (plaintext window on every apply, no locking, fights the existing guards). (b) Commit state with OpenTofu's native encryption and a passphrase from the sops env file (cleaner, still no locking, manual commit discipline). (c) OCI Object Storage S3 endpoint (static customer keys per tenancy; previously avoided). (d) Cloudflare R2 S3 endpoint (account already in use, free tier, reachable anywhere, atomic conditional writes so `use_lockfile` gives real locking).

**Decision.** (d). Private bucket `tofu-backend`, user API token scoped to object read/write on that bucket only, S3 key pair derived from it and stored in `IaC/secrets/<env>.env`, `IaC/backend.tf` with `region = "auto"` and `use_lockfile = true`. The account budget alert was lowered to the minimum USD 1.

**Consequences.** `make init|plan|deploy` work unchanged from either Mac. Garage is no longer needed for IaC and its future is a roadmap item. Cloudflare has no hard spend cap, only alerts. A transient `tls: handshake failure` was seen on the first migration; retrying (optionally with `GODEBUG=tlsmlkem=0,tls13kyber=0`) resolved it.

## 2026-11-22: One rulebook for all agents, three record files for history

**Context.** `CLAUDE.md`, `AGENTS.md`, the Copilot instructions and the pro-darwin host file overlapped, disagreed (Garage vs R2, timezone), and together ran to about 600 lines. History and intent lived only in commit messages and a few plan documents of unclear status.

**Decision.** `AGENTS.md` is the single present-tense rulebook; `CLAUDE.md` imports it and adds only Claude-Code specifics; the Copilot file points at it. History goes in three single files: `docs/ROADMAP.md` (intent, living), `docs/DECISIONS.md` (this file, append-only), `docs/JOURNAL.md` (what happened, append-only). Every agent reads the roadmap before non-trivial work and appends to the journal and decisions as part of the change.

**Consequences.** Rulebook roughly halved. Existing plan documents under `anywhere/docs/` keep their detail and are indexed from the roadmap with a status. `AGENTS.md` never carries narrative; these files never carry current state.

## 2026-12-08: Three-server embedded-etcd control plane on the ARM nodes and rpi

**Context.** s145, the only k3s server (SQLite datastore), has been down since 2026-11-22 with a failing root NVMe, taking the whole cluster with it. Seven nodes are still online: both Oracle A1.Flex instances (2 OCPU / 12 GB), the four 1 GB micros, and rpi. nuc7i3 is offline.

**Options.** (a) Wait for the s145 rebuild and keep a single server. (b) Promote one ARM node to the sole server. (c) Three servers on embedded etcd: `oracle-in-arm1`, `oracle-eu-arm1`, `rpi`. (d) Three servers including nuc7i3 (offline, so no quorum today).

**Decision.** (c), chosen by the user. `oracle-in-arm1` bootstraps (`clusterInit`); the other servers and all agents register through its Tailscale IP. etcd runs with `heartbeat-interval=500` and `election-timeout=5000` because peers span Mumbai, Frankfurt and home over Tailscale. rpi's Pi-hole is removed to free it for the control plane. rpi was flagged as a weak member (SD-card store, Wi-Fi only, under-voltage reports) and kept at the user's request.

**Consequences.** Survives losing any one server. Fresh cluster: Flux rebuilds apps from Git; the s145 SQLite state is not migrated. Apps pinned to s145 stay down until re-pinned or s145 returns. `scripts/fleet-reconcile` assumes one server and refuses the inventory until reworked. Traefik's NixOS-delivered config still targets s145 only. Home/tailnet DNS must move off rpi before it is deployed.
