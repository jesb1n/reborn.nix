# Journal

Append-only log of what actually happened: rollouts, incidents, migrations. Dated entries, newest at the bottom, each with a timeline, root cause where relevant, the fix and how it was verified. Earlier history lives in `git log` and the historical runbooks in `anywhere/docs/` (`K3S-S145-MIGRATION.md`, `RPI4-KEXEC-FIX.md`, `ORACLE-IN-MICRO-NIXOS.md`).

## 2026-11-19: Mumbai VCN made dual-stack; SSH over the tailnet lost and recovered

**What.** Enabled IPv6 on the `beijns` (ap-mumbai-1) VCN in place, following the Oracle docs and the provider source (commit `74988d5`). Garage on s145 was down, so OpenTofu ran against a local copy of the last Garage state via a temporary `backend_override.tf`.

**Timeline.**
- Pass 1 apply: VCN got `2603:c021:400e:1e00::/56`; the security list part of the same apply aborted with "Provider produced inconsistent final plan" because the prefix became known mid-apply. Harmless; nothing destroyed.
- Pass 2 apply: subnet /64, `::/0` route, IPv6 security rules, three `oci_core_ipv6` objects. All three hosts picked up addresses by DHCPv6 within minutes.
- Within minutes SSH to all three hosts hung; `tailscale ping` still answered, now via the hosts' new IPv6 addresses. The ARM host's first check (before its lease arrived) looked like a missing address, which was a red herring.
- Diagnosis from pro-darwin: `tailscale ping --tsmp` fine, `--size 1200` fine over IPv6, `--size 1300` no reply, `--size 1400` answered only after Tailscale fell back to IPv4. s145 (also on Jio) was on the same IPv6 path, so no jump host existed.
- Fix applied from OpenTofu (the only thing still reachable): IPv6 egress split so UDP from port 41641 is not allowed (`tailscale_ipv6_underlay = false`). After the tracked UDP flows timed out, Tailscale returned to IPv4 direct and SSH worked on all three hosts. IPv6 egress from the hosts verified with `curl -6 https://ifconfig.co`.

**Root cause.** Path MTU black hole on the Jio ↔ OCI Mumbai IPv6 path for packets around 1300–1360 bytes, which is exactly WireGuard's size with Tailscale's 1280-byte tunnel MTU. Packet Too Big messages do not arrive at either end.

**Also.** Pass 1 removed a console-added SSH rule for `103.141.57.36/32` that was not in the tfvars.

## 2026-11-20: Frankfurt VCN made dual-stack without incident

**What.** Same change on `beijnseu` (eu-frankfurt-1), prefix `2603:c020:802d:a600::/56`. Pass 1 was run targeted (`TARGET=oci_core_vcn.vcn`, new Makefile option) so no "inconsistent final plan". Pass 2 included the Tailscale egress exclusion from the start.

**Verification.** SSH stayed up throughout. `micro1` had its address immediately; `micro2` and `arm1` after `nmcli device reapply`; `arm1`'s default route arrived with the next router advertisement. All three reach the IPv6 internet; Tailscale stayed on IPv4 direct.

**Also.** Pass 2 removed a console-added inbound UDP 41641 rule ("Tailsclae") from the EU security list; whether to add it back is on the roadmap.

## 2026-11-20: OpenTofu state moved from Garage to Cloudflare R2

**What.** R2 enabled on the Cloudflare account (dashboard checkout), bucket `tofu-backend` created with the `cf` CLI, a user API token scoped to that bucket, credentials written into both sops env files without ever being printed, `IaC/backend.tf` rewritten, both local state copies migrated with `tofu init -migrate-state` (commit `3f0226d`). Account budget alert lowered from USD 10 to USD 1 with the account email added.

**Hiccups.** `cf cli search` output was unusable on `cf` 0.15.0, so commands were found via `--help`. The account-level token endpoint was unauthorized for the OAuth login; a user-level token worked. The first migration attempts failed five times with `remote error: tls: handshake failure`, then succeeded on retry, once with and once without `GODEBUG=tlsmlkem=0,tls13kyber=0`; cause not pinned down, treated as transient.

**Verification.** `tofu state list` shows 17 resources per env from R2; a Frankfurt `plan` acquired and released the lock and reported no changes. Local pre-migration copies kept, gitignored, as a fallback.

## 2026-11-22: Agent instruction files consolidated; history files created

**What.** `AGENTS.md` rewritten as the single rulebook (commit `9b2819a`); `CLAUDE.md` reduced to the import plus Claude-Code notes; Copilot instructions reduced to a pointer; pro-darwin host rules cut from 271 to 81 lines without dropping a rule; README backend line fixed. Then `docs/ROADMAP.md`, `docs/DECISIONS.md` and this file were created and seeded from the week's work, and a record-keeping rule was added to `AGENTS.md`.

## 2026-11-22 to 24: s145 NVMe drops again during a deploy; root disk salvaged

**What.** Tried to deploy s145 to persist the NVMe kernel parameters (`hosts/s145/configuration.nix`) and catch up six weeks of config. The host had run 5 days clean with the parameters typed at the boot menu.

**Timeline.**
- Pre-deploy inspection: every earlier crash (15 Nov, 17 Nov x3) ran without the parameters; SMART healthy (0 media errors, 17% used) but 2301 unsafe shutdowns; `pcie_aspm=off` was inert (firmware owns ASPM, L1 substates still enabled); APST confirmed disabled.
- deploy-rs dry-activate failed on s145 with `genericBuild: command not found`: the auto-upgrade build in flight during the 17 Nov crash left 31 store paths registered but truncated (`stdenv-linux-no-cc/setup` was 0 bytes) plus one registered-but-missing path. None were in the running closure. `nix store verify --all` found them (it later hung on a daemon pipe and had to be killed; careful: `pgrep -f` on that string matches your own shell). `nix store repair` re-fetched all 31 from cache.nixos.org; `nix-store --verify --repair` fixed the missing one. Dry-activate then passed; new closure = kernel 6.18.59, auto-upgrade timer removed.
- Real deploy (`--skip-checks`, since the full `nix flake check` was building all nine hosts on the ARM builder): about six minutes into activation, while copying 1547 paths and switching, the NVMe dropped. Host still answered ping from the router and nuc7i3, but SSH reset at `kex_exchange_identification` and the console showed journald EIO, the same signature as 15/17 Nov. Rollback could not run (root gone). Deploy cancelled on the Mac. The host needed a power cycle.
- NVMe moved to pro-darwin over a JMicron USB-C bridge. SMART not passed by the bridge. `e2fsck -n`: only crash leftovers (unreplayed journal, free counts off, orphan flag), no structural damage. A full sequential `dd` read stalled after a few minutes with `dd` in uninterruptible wait and zero throughput: the drive drops under sustained load on a different host, bus and PSU too.
- After replug, salvaged read-only with `debugfs rdump` (no mount, no writes): sops age key, SSH host keys, machine-id, Tailscale state, k3s tokens/TLS/creds/manifests, k3s SQLite db (+WAL), `/var/lib/nixos`, NetworkManager + systemd state, Samba, root and duck homes, the Traefik (acme.json), Vaultwarden (7.8 MB, integrity ok, 817 ciphers) and Garage (meta 472 KB, data 12 KB) local-path volumes, and 3.6 GB of journals. k3s `state.db` had freelist corruption; `.recover` produced a clean copy with 4472/4476 rows (`state.db.recovered`). Archive: `~/s145-root-salvage-2026-11-24.tgz` in `~/s145-salvage/` on pro-darwin, 1.3 GB, sha256 in `SHA256SUMS`.

**Root cause.** The GIGABYTE GP-GSM2NE3256GNTD (Phison E13) stops responding under sustained I/O regardless of host or power-state settings. Not APST, not the laptop. The kernel parameters stay in the config (harmless) but are not the fix.

**Open.** s145 is down (k3s control plane and all stateful apps with it). It needs a new root disk; see ROADMAP "Rebuild s145 on a new root disk".

## 2026-12-08: Old k3s cluster state deleted on the seven online nodes

**What.** First step of the three-server control-plane migration (ROADMAP "Three-server k3s control plane", decision 2026-12-08). On `oracle-in-arm1`, `oracle-eu-arm1`, `rpi` and the four micros: stopped k3s, killed leftover `containerd-shim` processes (the unit uses `KillMode=process`), lazily unmounted `/run/k3s`, kubelet and CNI netns mounts, deleted `/var/lib/rancher/k3s`, `/var/lib/kubelet`, `/var/lib/cni`, `/run/k3s`, `/run/flannel`, and removed the `cni0` / `flannel.1` links. Deleted rather than moved aside at the user's request.

**Before.** Every node's local-path directory (`/var/lib/rancher/k3s/storage`) was empty, so no app data was on these nodes; the old state was mostly container images (eu-arm1 14 GB, in-arm1 5.8 GB, rpi 5.6 GB, micros 1.2–1.5 GB). The cluster had been dead since s145 failed on 2026-11-22.

**Verification.** On each node: k3s inactive, zero k3s/kubelet mounts, zero shims, `/var/lib/rancher` empty. `nuc7i3` and `s145` were offline and still hold old state. k3s on these nodes stays stopped until the new config is deployed; a reboot before then restarts it with the old s145 address, which fails harmlessly.

**Gotcha.** `pkill -f containerd-shim` run through `sudo` matches its own command line and kills itself; match the process name (`pkill containerd-shim`) instead.

## 2026-12-08: Three-server control plane up on oracle-in-arm1, oracle-eu-arm1 and rpi

**What.** Deployed the new k3s config (uncommitted working tree, `--skip-checks` because the deploy-rs checks need the x86 builder on s145). `oracle-in-arm1` first (`clusterInit`), then `oracle-eu-arm1` and `rpi` in parallel. Pi-hole removed from rpi in the same activation.

**Hiccup.** The first `oracle-in-arm1` attempt failed to build: the Mac's nix-daemon could not log in to the `oracle-eu-arm1` builder (`Permission denied (publickey)`). `/etc/nix/fleet-builder-key` is a copy of `~/.ssh/id_ed25519` (`SHA256:dNso8…`), which is not in `profiles/base.nix`; the maintainer's interactive SSH goes through the 1Password agent with a different, authorized key (`jesbin@Duck.local`, `SHA256:3rQb6…`). Worked around with `deploy --remote-build` for `oracle-in-arm1` and `rpi`; `oracle-eu-arm1` builds itself anyway. The builder key itself is still broken.

**Verification.** All three nodes `Ready` with roles `control-plane,etcd`; `etcdctl member list` shows three started voting members, `endpoint status` one leader (`oracle-in-arm1`), raft term 2 after both joins (no extra elections), effective `heartbeat-interval: 500` / `election-timeout: 5000`. `/readyz` ok; API reachable from pro-darwin over the tailnet. On rpi `pihole-ftl` is inactive and nothing listens on port 53; 988 MiB of 3.7 GiB RAM used. k3s's bundled Traefik installed with default settings (no Cloudflare ACME config yet).

## 2026-12-08: rpi's k3s aligned with the other servers

**What.** rpi had joined on k3s v1.35.8: it is built by `nixos-raspberrypi.lib.nixosSystem`, whose nixpkgs tracks stable 26.05 (even the latest `nixos-raspberrypi`, 2026-11-19, only reaches 1.35.10). `flake.nix` now sets rpi's `services.k3s.package` to `nixpkgs-unstable`'s k3s, the same store path as the ARM servers. Deployed with `--remote-build`.

**Verification.** All three nodes `Ready` on v1.36.5+k3s1; etcd still three members with `oracle-in-arm1` leading; k3s re-ran its bundled Traefik helm install on rpi after the restart, as it does on every server start.

## 2026-12-08: Micros joined the new cluster; fleet performance tuning

**What.** `oracle-eu-micro2` (canary), then `oracle-eu-micro1` and `oracle-in-micro1` deployed as agents with `--remote-build` (no x86 builder) and tainted `tiny=true:NoSchedule`; `oracle-in-micro2` was still compiling at the time of writing. A remote build on a micro fetches ~650 MiB from cache.nixos.org and compiles only deploy-rs's activation helper (Rust, not in any public cache; s145 used to build it) — slow on 1 GB but completes. Then tuning, from measurements (micro: ~400 MiB used by k3s-agent, containerd, tailscaled, systemd of 954 MiB; journals 2.7–3.9 GB per host; zram nodes at swappiness 60):
- `profiles/base.nix`: journald `SystemMaxUse=1G` (via `settings.Journal` on unstable, where `extraConfig` is now an eval error; `extraConfig` on rpi's stable nixpkgs); `vm.swappiness=180` and `vm.page-cluster=0` wherever zram is the swap.
- `profiles/k3s-agent-tiny.nix`: kubelet `system-reserved=memory=350Mi`, `eviction-hard=memory.available<100Mi`.
- `profiles/k3s-server.nix`: kubelet `system-reserved=cpu=500m,memory=1Gi` (servers also run workloads).
- `hosts/rpi/disko-config.nix`: root mounted `noatime` (SD card shared with etcd).
Servers rolled one at a time, waiting for `Ready` between them; micros in parallel.

**Verification.** All six nodes `Ready`. Allocatable memory: micros 505 MiB of 955, rpi 2.7 GiB of 3.7, ARM servers 10.6 GiB of 11.6; server allocatable CPU 1500m / 3500m. Micros and rpi report swappiness 180 / page-cluster 0; rpi root is `noatime`; journals trimmed to ~1 GB. All three etcd endpoints healthy after the server restarts.

## 2026-12-08: Homelab restructure — s145 retired, Flux and NixOS CI removed, builder key fixed

**What.** Decisions 2026-12-08. Repo: s145 removed (fleet 9 → 8 hosts; its recipient dropped from `secrets/k3s` and `secrets/tailscale` with `sops updatekeys`); NixOS CI removed (`nixos-ci.yml`, `nixos-reconcile.yml`, `scripts/`, `ciDeploy`, release packages, CI invariants); Flux removed (`operator/`, `clusters/`); monitoring converted to a k3s `HelmChart`; in-cluster secrets re-keyed to `pro_darwin` + `mark`; `anywhere/justfile` added; Garage, litellm, omniroute, immich-public-proxy, `_infra` and Pi-hole removed; Immich and Vaultwarden parked. Traefik's config moved from `hosts/s145/traefik.nix` to `profiles/traefik.nix` on every server (pinned to `oracle-in-arm1`), its Cloudflare token re-encrypted from the old s145 file (via git history, piped, never printed) into `secrets/k3s-servers/secrets.yaml`. Kubeconfig renamed `~/.kube/homelab.yaml`. Docs and skills rewritten for the new model.

**Builder key.** New `~/.ssh/nix-builder_ed25519` on pro-darwin, authorized on builder hosts as `restrict,command="/run/current-system/sw/bin/nix-daemon --stdio"` (`profiles/nix-builder.nix`), deployed to `oracle-eu-arm1`, installed by `darwin-rebuild switch` (system part; the home-manager part aborted on missing App Management permission). Verified: the key alone gets `Trusted: 1` from `nix store info`, gets no shell, and a real aarch64 build offloaded from root's daemon. Mac builder lists now name `nuc7i3` (host key pinned from `~/.ssh/known_hosts`) instead of s145.

**Apps.** `just deploy-all` first failed (secret applied before its namespace existed; `deploy` now applies `namespace.yaml` first) and lacked a wait for the Prometheus Operator CRDs (added). Then: kube-prometheus-stack installed by the helm-controller Job, pinned components on `oracle-in-arm1`, node-exporter on all seven nodes. cloudflared was rejected (`Invalid tunnel secret`) because the user had rotated the token in Cloudflare; after the user re-encrypted the new token, `just deploy cloudflared` (now restarting Deployments when a secret changes) brought up 3 pods with 12 registered edge connections (bom, fra).

**etcd under load.** In the hour around the monitoring install all three servers logged thousands of "apply request took too long" (every write crosses Mumbai/Frankfurt/home, above etcd's 100 ms warning threshold), plus "waiting for ReadIndex" retries and slow fdatasyncs (rpi 12, oracle-in-arm1 3). At 16:06 IST k3s on `oracle-in-arm1` exited after the controller-manager lost its lease (`leaderelection lost`) and was restarted by systemd; the cluster recovered without intervention.

**Correction.** The 2026-11-22 to 24 entry says the s145 salvage is on pro-darwin; it is in `/Users/duck/s145-salvage/` (and `/Users/duck/k3s-backup/`) on air-darwin.

**Open.** Traefik rollout to the servers was still building when this was committed (`sops-install-secrets` compiles on the builder because builders do not substitute from caches); `g1.beijns.eu.org` and `v1.beijns.eu.org` still point at s145's Tailscale IP.

## 2026-12-08: Traefik on the new control plane; startup warnings fixed

**What.** Traefik (k3s-bundled, 3.7.13) came up on `oracle-in-arm1` from `profiles/traefik.nix` and issued a Let's Encrypt certificate for `g1.beijns.eu.org` (DNS: `v1` → `100.117.227.112`, `g1` a CNAME to it). Its log then warned that `aliasHeadersStrategy` was unset on every entrypoint and that `kubernetescrd.safeNaming` was off. Added `--entryPoints.{web,websecure,traefik,metrics}.http.aliasHeadersStrategy=delete` (drops headers whose names alias another, e.g. `X_Auth_User`) and `--providers.kubernetescrd.safeNaming=true` (no IngressRoute references generated names). Rolled to the three servers one at a time, waiting for `Ready` between them.

**Verification.** New Traefik pod on `oracle-in-arm1` logs no alias-header or safe-naming warnings (one informational "encoded characters" notice remains, left as is); `https://g1.beijns.eu.org/login` returns 200 with a verified LE certificate (expires 2027-03-08); all three servers `Ready`.

## 2026-12-08: CARE test instance with the passkey plugs

**What.** New app `anywhere/k8s/care` (decision 2026-12-08): care_fe, the backend (API, Celery worker and beat), Postgres 17, Redis and a VersityGW S3 gateway in namespace `care` on `oracle-eu-arm1`, at `https://care.beijns.eu.org` (Cloudflare Tunnel route → `https://traefik.kube-system:443`, origin server name set). New `just` recipes `care-backend-image`, `care-fe-image`, `care-plugs-fe-image` (parallel via `care-images`) and `care-register-fe-plugs`. `care-secret.yaml` was generated with random values piped into sops, never printed. Demo data was loaded with upstream `load_fixtures`, which needed Faker installed in the pod and `DJANGO_DEBUG=true` for that one command. Its superuser `admin`/`admin` was locked straight away because the site is public.

Plugs: `care_passkeys` `f29d2e9` (backend) and `care_passkeys_fe` `68c1fc5` (frontend, `REACT_MFE_REGISTERED_COMPONENTS=Login`), following the plug's `handover-deploy.md`.
- The first attempt at `dae920e` pulled `pyOpenSSL 26.5.1` (released 2026-12-02), which upgraded `cryptography` to 51 against core's `<49` pin. The deploy stopped as the handover requires, and the author pinned `pyOpenSSL<26.3`.
- Two bugs in the plug image build, both fixed:
  - `docker build --output` writes directories `0700`, so nginx returned 403; the image now runs `chmod`.
  - BuildKit's context transfer reused a cached `remoteEntry.js` with the same size and the 1980 mtime, mixing builds; the recipe now refreshes the mtimes.
- `just deploy` restarted every Deployment on each run, because `kubectl apply` always reports a `stringData` Secret as "configured". It now compares the secret's `resourceVersion` before and after.

**Verification.** All pods `Running` on `oracle-eu-arm1`. Login page 200; demo login via the public API works; `admin`/`admin` → 401. The backend has `cryptography 48.0.1`, `pyOpenSSL 26.2.0` and `webauthn 2.8.0`; `pip check` is clean apart from the python-magic platform note. `care_passkeys` `0001_initial` is applied and `manage.py check` reports no issues. `POST /api/care_passkeys/authenticate/options/` → 200 with `rpId=care.beijns.eu.org`. The plug's `remoteEntry.js`, its exposed module, CSS and all chunks → 200 publicly. Browser checks (passkey registration and sign-in) are not done yet.

## 2026-12-09: London OCI tenancy (`beijnsuk`) and the first two London micros

**What.** New OpenTofu environment `beijnsuk` for a new OCI tenancy, home region `uk-london-1` (decision 2026-12-09). `IaC/beijnsuk.tfvars` and `IaC/secrets/beijnsuk.env` were created by piping Frankfurt's decrypted values through `sed` into `sops -e` (never on disk in plaintext); the tenancy OCID was filled in from the new CLI profile the same way. VCN `10.20.0.0/16` (public `10.20.0.0/24`), non-overlapping with Mumbai `10.10.0.0/16` and Frankfurt `10.0.0.0/16`. Applied in the documented two passes (`TARGET=oci_core_vcn.vcn`, then full): VCN, subnet, gateway, route table, security list, `oracle-uk-micro{1,2}` (AD-1) with IPv6. The ARM instance failed with `Out of host capacity` in AD-2 and then AD-1. `IaC/instance.tf` got `arm_availability_domain_index` (default 1, the previous behaviour; Mumbai still clamps to its only AD). A launch loop then ran from the Mac: single `LaunchInstance` calls with `--no-retry`, rotating AD × fault domain, backing off on 429, and `tofu import` on success. Its first version let the OCI CLI retry each call up to seven times, which drew `429 Too many requests for the tenant`; fixed with `--no-retry` and a cool-down.

**Micros onto NixOS.** New hosts `oracle-uk-micro{1,2}` (copies of `oracle-eu-micro2`; fleet 8 → 10 hosts), age keys generated into `~/.config/sops/age/hosts/`, recipients added, `secrets/k3s` and `secrets/tailscale` re-keyed. The user replaced the Tailscale auth key first: the one in the IaC tfvars had expired (the Ubuntu images came up logged out). With no x86 builder, `oracle-eu-micro2` was the runner: the Mac evaluated, micro2 built (`--store ssh-ng://`), and `nixos-anywhere --store-paths` ran there.
- kexec failed every time on Ubuntu's `7.0.0-1013-oracle` kernel: OOM-killed `kexec`, then `kexec_load failed: Out of memory` and `page allocation failure: order:0`, with the 25.11 (418 MB) and 25.05 (348 MB) images, with `kexec_load` and `kexec_file_load`, and right after a fresh boot.
- Installing Ubuntu's `6.8.0-1071-oracle` kernel with `dpkg` (debs fetched on micro2; the regional mirror crawled) and booting it once with `grub-reboot` fixed it; both installs then completed with the 25.05 image. Runbook updated.
- Hosts start with `tailscaleIP = null` (k3s off); after the first join the IPs were set and both deployed (`deploy --skip-checks --remote-build`), then tainted `tiny`. Staged age keys deleted from micro2 after each install.

**Verification.** `tofu` plan for `beijnsuk` before each apply: 1 then 10 to add, 0 change/destroy. Both micros: NixOS `running`, no failed units, Tailscale `100.116.44.65` / `100.66.45.77`, deploy-rs "Deployment confirmed". `kubectl get nodes`: nine nodes `Ready`, the London micros with their Tailscale IPs as InternalIP, taint `tiny`, 504 MiB allocatable, node-exporter running. The other seven nodes were untouched.

**Open.** `oracle-uk-arm-instance` not created yet (London A1 out of capacity); the launch loop keeps trying. After it lands: full `deploy` for its IPv6 address, a clean plan, then onboarding as a NixOS host.

## 2026-12-09: Garage on the six micros

**What.** Garage 2.5.0 (`pkgs.garage_2`) as a NixOS service on all six micros (`profiles/garage.nix`; plan and decision in `docs/GARAGE-PLAN.md`): replication 3, consistent mode, LMDB with 6 h metadata snapshots, RPC/S3/admin on the tailnet only, `MemoryHigh=160M`/`MemoryMax=256M`. Secrets in the new `secrets/garage/secrets.yaml` (generated with `openssl rand` straight into sops; recipients the two operator keys and the six micros). The micros' kubelet reservation went from 350Mi to 500Mi (allocatable ~363 MiB). Deployed `oracle-eu-micro2` first, then `oracle-in-micro1` + `oracle-uk-micro1`, then the other three (`deploy --skip-checks --remote-build`). Nodes joined with `garage node connect`, layout v1: zones `eu`, `in`, `uk`, 30 GB (27.9 GiB) each, zone redundancy maximum, effective capacity 55.9 GiB. k8s app `garage`: selector-less Service + EndpointSlice with the Tailscale IPs, ServiceMonitor (metrics token from `garage-metrics-secret.yaml`), three alert rules; added to `deploy-all`.

Snags: `garage layout assign … -t <tag> <id>` swallows the ID into the variadic `--tag` (ID first). A heredoc test script stopped silently because the first `ssh` read the rest of the script from stdin (`ssh -n`). The ServiceMonitor found no targets until `serviceDiscoveryRole: EndpointSlice` was set (the operator defaults to `Endpoints` objects, and there are none for a hand-written EndpointSlice).

**Verification.** `garage status`: six healthy nodes, three zones, resync queues draining to near zero. Public IP of a micro: port 3900 closed; tailnet: open. With a throwaway bucket and key (deleted afterwards): a 5 MiB object written via Frankfurt read back with matching SHA-256 via London and Mumbai; with both Mumbai nodes stopped a write took 5 s and reads still worked; after restarting them Mumbai served the object written meanwhile. Pods on `oracle-eu-arm1`, `oracle-in-arm1` and `rpi` reach `garage.garage.svc:3900` (unauthenticated 403 as expected; 6–240 ms from Frankfurt, 340–600 ms from Mumbai, 680–1040 ms from rpi). Prometheus: six targets up, `cluster_healthy` 1, the three rules loaded and inactive. Garage's official Grafana dashboard (v2.5.0 tag) added to the monitoring HelmChart's Apps folder; after `just deploy monitoring` the helm-install Job completed and Grafana loaded `garage.json`. Garage RSS 31–81 MB per micro; all nine nodes `Ready`.

**Open.** Consumers: k3s etcd snapshots to S3 next, then restic for Grafana, then Vaultwarden with Litestream.

## 2026-12-09: k3s etcd snapshots to Garage

**What.** First Garage consumer (`docs/GARAGE-PLAN.md`). Garage bucket `k3s-etcd` with its own key (read/write on that bucket only); the key went into `secrets/k3s-servers/secrets.yaml` through a decrypt → append → encrypt pipe, never printed. `profiles/k3s-server.nix`: `--etcd-snapshot-compress` (27 MB → ~4.6 MB), and `--etcd-s3` with `--etcd-s3-insecure` (HTTP on the tailnet), path-style lookup, region `garage`, `--etcd-s3-retention=28` (14 days at the default 12 h schedule, per server); each server uploads through its nearest micro (`oracle-in-arm1` → `in-micro1`, `oracle-eu-arm1` → `eu-micro1`, `rpi` → `in-micro2`). Credentials come from a sops-rendered `EnvironmentFile` (`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`), not the command line. Deployed one server at a time (`oracle-eu-arm1`, `oracle-in-arm1`, `rpi`), each `Ready` with etcd healthy before the next.

Note: `k3s etcd-snapshot save` from a shell does not use the running server's flags; the first manual snapshot therefore stayed local. With the `--etcd-s3*` flags and the env file sourced it uploaded.

**Verification.** Key tested from the Mac first: put, list and delete in `k3s-etcd` worked, and the key sees no other bucket. After the canary: `manual-garage-test-oracle-eu-arm1-*.zip` (4.6 MB) listed at `s3://k3s-etcd/`, and the running server registered it as an `ETCDSnapshotFile` with an `s3://` location. After all three: nine nodes `Ready`, `/readyz` etcd ok, each server's unit shows its endpoint and the env file. Two manual test snapshots (one local, one in S3) were left in place.

**Open.** First scheduled uploads at the next 00:00/12:00; a restore drill from Garage on a throwaway node.

## 2026-12-09: Vaultwarden deployed fresh, backups to R2

**What.** `anywhere/k8s/vaultwarden` un-parked as a fresh instance (decision 2026-12-09): `vaultwarden/server:1.37.5`, one pod pinned to `oracle-in-arm1`, SQLite on a 4 Gi local-path volume, tailnet-only at `https://v1.beijns.eu.org` (Traefik, Let's Encrypt), signups open until the old data is imported. Two `ttionya/vaultwarden-backup:1.27.3` sidecars upload 7z/AES archives with rclone to the new R2 bucket `vaultwarden-backup` (APAC): `3h/` every 3 hours kept 1 day, `daily/` at 03:30 IST kept 14 days. `vaultwarden-backup-verify` CronJob every 6 h. R2 access through a user API token created with the `cf` CLI, scoped to Object Read/Write on that bucket; its S3 keys (token id, SHA-256 of the value) and a random 40-character archive password went straight into `vaultwarden-backup-secret.yaml` (sops), never printed. A first token (`vaultwarden-backup-r2`) was orphaned when the sops step failed (run outside `anywhere/`, no creation rule); its value was never stored, and the user deleted it in the dashboard.

**Verification.** From the Mac, the R2 keys could put/list/delete in `vaultwarden-backup` and were denied on `tofu-backend`. Pod 3/3 running; `https://v1.beijns.eu.org/alive` → 200 with a valid certificate via `100.117.227.112`. Manual run of both sidecars uploaded `backup.20261209-2331.7z` and `backup.20261209.7z` (database + RSA keys; no attachments yet). Verify job: both under a minute old, decrypted, `integrity_check` ok, RSA keys present, 0 users. Restore drill: a throwaway pod on `oracle-eu-arm1` fetched the newest archive from R2, unpacked it into an empty volume and started Vaultwarden 1.37.5 (Ready); its `rsa_key.pem` matched the live one (sha256 `35bf6080…`). Drill pod removed. During the drill the API server on `oracle-in-arm1` timed out for a few seconds (TLS handshake timeout, Tailscale ping 1.1 s), then recovered on its own.

**Open.** Import the s145 data, close signups; notifications (ntfy, dead man's switch).

## 2026-12-09: Vaultwarden data imported from the s145 salvage

**What.** Compared the two copies of the old volume (`pvc-05cb62f7-…_vaultwarden-data`), reading only counts and timestamps from temporary copies: `/Users/jesbin/s145-backup` on pro-darwin (snapshot 2026-09-02; 815 ciphers, last change 2026-08-17) and `/Users/duck/s145-salvage` on air-darwin (salvaged 2026-11-24; 817 ciphers, last change 2026-11-17, devices seen 2026-11-18, 103 KB un-checkpointed WAL). Same RSA key, both `integrity_check` ok, no attachments or sends in either. Imported the air-darwin copy. To keep the WAL's changes, a copy was checkpointed into a single-file database on air-darwin; the merged file alone still showed 817 ciphers and the 2026-11-17 18:30:42 change. `db.sqlite3`, `rsa_key.pem` and `config.json` (only `_duo_akey`) were streamed over SSH to a root-only staging dir on `oracle-in-arm1` (checksums matched), then, with Vaultwarden scaled to 0, the test instance's files were moved to `/var/lib/vaultwarden-pre-import-20261209T235227/` and the import installed as UID 1000. `SIGNUPS_ALLOWED` set to `"false"` and deployed. Also confirmed air-darwin's age key derives to the `mark` recipient.

**Verification.** Checksums of the installed files matched the merged originals. Vaultwarden 1.37.5 started without migrations or errors; `/alive` 200. Both sidecars uploaded new archives (database, `config.json`, RSA keys); `verify-after-import` decrypted the newest one from R2: `integrity_check` ok, users=1, ciphers=817. Full comparison afterwards, per table (row count + SHA-256 of all rows, same `sqlite3` binary in the backup sidecar) between the unmerged source (byte-identical to the salvage, WAL applied on read) and the live database: all 29 tables identical except `__diesel_schema_migrations` (56 → 58: Vaultwarden 1.37.5 applied `20260902120000` and `20261007120000` on start) and `users`, whose only difference is the new `key_id` column those migrations added; every existing column matches.

**Open.** The user logs in with the existing account. Then clear the copies of the vault database left in `/var/lib/vaultwarden-import`, `/var/lib/vaultwarden-import-merged` and `/var/lib/vaultwarden-pre-import-*` on `oracle-in-arm1` and `/tmp/vw-import.*` on air-darwin.
