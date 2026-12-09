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

## 2026-12-08: Push-based cluster deploys instead of Flux

**Context.** The cluster was rebuilt as a fresh three-server k3s cluster; Flux had not been bootstrapped on it. One operator, a handful of apps, and every Flux registration needed a commit, a push to `main`, an in-cluster age key and a dependency graph. A comparable homelab (`rithviknishad/systems.nix`) runs without GitOps.

**Options.** (a) Re-bootstrap Flux as before. (b) Push from the Mac: `kubectl apply -k` per app wrapped in a `justfile`, Helm charts through k3s's built-in helm-controller (`HelmChart`), sops secrets decrypted only in the pipe at apply time.

**Decision.** (b), chosen by the user. `anywhere/operator/` and `anywhere/clusters/` deleted; monitoring's HelmRelease converted to a `HelmChart`; in-cluster secrets re-keyed to `pro_darwin` + `mark` (the `s145_cluster` recipient is gone); `just` replaces `flux` in the dev shell.

**Consequences.** Nothing extra runs in the cluster and no key for Git or sops lives there. Changes go live only when applied; drift is not corrected. The helm-controller installs chart CRDs only on first install, so chart major bumps need their CRDs applied by hand.

## 2026-12-08: Remove the NixOS CI release/reconcile pipeline

**Context.** `nixos-ci.yml` + `nixos-reconcile.yml` (`scripts/fleet-release`, `scripts/fleet-reconcile`, `ciDeploy`) had been `workflow_dispatch`-only for weeks and assumed a single k3s server, so they refused the new inventory.

**Options.** (a) Rework them for several servers. (b) Keep only eval checks in CI. (c) Remove all NixOS CI.

**Decision.** (c), chosen by the user. deploy-rs from a Mac is the only rollout path; `nix-cache-keys.yml` and the IaC workflows remain.

**Consequences.** Less code and no second deploy topology to keep in sync. No CI gate on Nix changes — `nix flake check` / the fleet invariants are run locally before deploying.

## 2026-12-08: Retire s145; nuc7i3 becomes the x86_64 builder

**Context.** s145's root NVMe fails under sustained I/O (journal 2026-11-22 to 24); the control plane already moved off it.

**Decision.** Remove s145 from the repo entirely (fleet 9 → 8 hosts). nuc7i3 replaces it as the x86_64 distributed builder; until nuc7i3 is back online the micros build themselves (`deploy --remote-build`). Its secrets recipient was dropped from the shared k3s/Tailscale files.

**Consequences.** No large disk anywhere in the fleet: Immich and Vaultwarden wait for a storage design. Its salvage (`/Users/duck/s145-salvage/` on air-darwin) remains the only copy of its data.

## 2026-12-08: Dedicated, command-restricted Nix builder key

**Context.** `/etc/nix/fleet-builder-key` was a copy of `~/.ssh/id_ed25519`, which no host authorized any more (interactive SSH moved to a 1Password-held key), so every offloaded build failed.

**Options.** (a) Authorize the old personal key fleet-wide. (b) A dedicated key per Mac, authorized only on builder hosts and only for `nix-daemon --stdio`.

**Decision.** (b): `~/.ssh/nix-builder_ed25519` copied to `/etc/nix/fleet-builder-key` by each Mac's postActivation; `profiles/nix-builder.nix` adds it with `restrict,command="…/nix-daemon --stdio"`.

**Consequences.** A leaked builder key can only submit builds, not log in. Personal and build credentials rotate independently. air-darwin needs its own key generated and added.

## 2026-12-08: Remove Garage, omniroute, immich-public-proxy, litellm and Pi-hole

**Context.** Cleanup of the restructured homelab: remove what no longer has a purpose.

**Decision.** Garage removed (OpenTofu state is in R2; its data was empty and its layout broken). omniroute, immich-public-proxy, litellm and Pi-hole removed at the user's request. Immich stays in the repo, parked.

**Consequences.** Fewer apps, secrets and sops rules. Re-adding any of them starts from git history.

## 2026-12-08: CARE test instance: images built on the Mac, plugs on the app origin

**Context.** The user wants a disposable CARE instance to test their own plugs (backend Django apps and frontend module-federation remotes), modelled on rithviknishad/systems.nix.

**Options.** (a) Upstream's published images: the backend has multi-arch images, but care_fe publishes none, and plugs must be baked into the backend image at build time. (b) Build both from source on the Mac and import them into the node's containerd (systems.nix's approach). (c) A registry plus CI builds.

**Decision.** (b), chosen by the user, with no backups or redundancy (plain `local-path`). Namespace `care`, everything pinned to `oracle-eu-arm1`. Plugs are listed in two files: `plugs.json` (backend, which is both the `ADDITIONAL_PLUGS` build arg and the runtime env) and `fe-plugs.json` (frontend). All frontend plugs are built into one nginx image and served at `/mfe-plugs/<slug>/` on the CARE origin, so no CORS or CSP changes are needed. Public through the Cloudflare Tunnel to Traefik over HTTPS.

**Consequences.** Building takes Docker on a Mac and an SSH upload to the node; there is no registry and no CI. The `:local` images exist only on `oracle-eu-arm1`. The data is disposable.

## 2026-12-09: Third OCI tenancy (`beijnsuk`, London) as another IaC environment

**Context.** The user opened a new OCI account and wants the same infrastructure there.

**Options.** (a) A third tfvars/state pair on the same `.tf` files, as `beijns`/`beijnseu`. (b) A module per region. (c) Hand-built resources.

**Decision.** (a): `ENV=beijnsuk`, state `beijnsuk.tfstate` in the same R2 bucket, same shapes (A1 2/12 + two micros). VCN CIDRs are kept non-overlapping (`10.10/16` Mumbai, `10.0/16` Frankfurt, `10.20/16` London; not `10.42/10.43`, the k3s pod/service ranges) so the VCNs could be peered later. The ARM instance's AD became a variable because A1 capacity is per AD. The London micros join the existing cluster as `tiny` agents, like the other micros.

**Consequences.** Every IaC change now needs a plan and apply per three envs. New 1 GB micros on Ubuntu's 7.0 kernel need a one-off boot into 6.8 before `nixos-anywhere` (runbook).

## 2026-12-09: Storage for stateful apps: Garage on the micros, outside k8s

**Context.** No node has a large disk; Vaultwarden and Immich are parked on "a storage design", and the only k3s etcd snapshots live on the servers themselves. The six 1 GB micros have ~40 GB free each, two per region.

**Options.** (a) Garage as a NixOS service on the micros. (b) Garage as a k8s StatefulSet on the micros (its Helm chart is only published inside its git repo). (c) Longhorn or Rook/Ceph (far beyond 1 GB nodes). (d) Keep node-local volumes only.

**Decision.** (a), with the recommendations in `docs/GARAGE-PLAN.md`: one zone per region, replication 3, 30 GB per node, tailnet-only, no public S3 endpoint and no off-site copy to R2 (user's call). Running outside k8s keeps storage up through cluster trouble and lets it hold the etcd snapshots without a circular dependency.

**Consequences.** ~56 GiB usable that survives a node or a whole region. Writes from Frankfurt/London are fast (~20 ms quorum); Mumbai clients pay 160–230 ms. Garage has no object versioning and there is no off-site copy, so history must come from the clients (restic, Litestream, k3s snapshot retention). Pods on the micros get ~150 MiB less. Immich still needs a filesystem and stays parked.

## 2026-12-09: Vaultwarden backups to Cloudflare R2 with ttionya/vaultwarden-backup

**Context.** Vaultwarden is the one app whose data must not be lost. The Garage plan had it streaming to Garage with Litestream; an older, never-implemented plan (`.opencode/plans/BACKUP-PLAN.md`: K8up + `rclone serve restic` to Google Drive, Flux/s145-era) is obsolete.

**Options.** (a) Litestream to Garage (plan step 3). (b) `ttionya/vaultwarden-backup` (MIT, purpose-built: online SQLite backup plus attachments, sends, RSA keys and config, 7z-encrypted, rclone upload) to R2. (c) K8up/restic.

**Decision.** (b) to Cloudflare R2, chosen by the user: off the cluster and off OCI, so it survives losing `oracle-in-arm1`, Garage, or the whole cluster. Two sidecars because the tool only keeps "N days": every 3 h kept 1 day, daily kept 14 days (user's retention). A CronJob restores the newest archive every 6 h and checks it. Bucket-scoped R2 token (`vaultwarden-backup-rclone`); credentials and the archive password only in sops (and the password in 1Password). Supersedes plan step 3 of `docs/GARAGE-PLAN.md` for Vaultwarden.

**Consequences.** Worst-case loss is the last 3 hours of changes (clients keep an offline copy). The archive password is a single point of failure for the backups. Failures raise `KubeJobFailed`, but nothing delivers alerts yet (notifications are a roadmap item).
