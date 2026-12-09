# Agent Rules

Primary rulebook for any agent in this repo. `CLAUDE.md` adds Claude-Code-only notes. `anywhere/hosts/pro-darwin/AGENTS.md` and `anywhere/hosts/air-darwin/AGENTS.md` override this file for those two hosts — read them before touching either.

## Hard rules

- No commit, push, delete, deploy, apply, destroy, `darwin-rebuild switch`, `kubectl apply` / `just deploy`, SOPS re-key or `nixos-anywhere` until the user explicitly confirms that action.
- When prose and config disagree, config wins: `anywhere/flake.nix`, `anywhere/lib/fleet.nix`, `IaC/backend.tf`, `IaC/provider.tf`.
- Never print or commit decrypted secrets, age private keys (`AGE-SECRET-KEY-…`), `*.tfstate*`, `*.tfplan`, `IaC/.terraform/`, `anywhere/result`. Encrypted SOPS files and `age1…` public recipients are fine to track.
- `git add` new Nix files before any eval, build or deploy — flakes ignore untracked files.
- Follow each tool's upstream conventions (OpenTofu, Nix, k8s, Helm); prefer official charts over raw manifests.
- **Keep the record.** Before non-trivial work read `docs/ROADMAP.md`. When you finish work that changes infrastructure, picks an approach, or resolves an incident, append a dated entry to `docs/JOURNAL.md` (what happened, how it was verified), add one to `docs/DECISIONS.md` if an approach was chosen over alternatives, and update the matching `docs/ROADMAP.md` status — in the same commit as the change. Those three files hold history and intent; this file holds only current state. Never edit old journal or decision entries; supersede them.

## Layout

| Path | What |
|---|---|
| `IaC/` | OpenTofu for OCI (VCN, subnets, instances). Envs: `beijns` = Mumbai (`10.10.0.0/16`), `beijnseu` = Frankfurt (`10.0.0.0/16`), `beijnsuk` = London (`10.20.0.0/16`; VCN CIDRs must not overlap) |
| `anywhere/` | Standalone Nix flake: NixOS fleet (deploy-rs), two nix-darwin Macs, k3s workloads applied with `just`. **Run Nix and `just` commands from here** |
| `anywhere/k8s/<app>/` + `anywhere/justfile` | App manifests (kustomize) and the recipes that apply them |
| `docs/ROADMAP.md`, `docs/DECISIONS.md`, `docs/JOURNAL.md` | Intent, why, and what happened — see **Keep the record** above |
| `docs/`, `anywhere/docs/` | Setup/architecture docs and runbooks |

| Host | Arch | Role | Tailscale IP |
|---|---|---|---|
| `nuc7i3` | x86_64 | k3s agent, x86_64 builder | `100.119.33.56` |
| `oracle-eu-arm1` | aarch64 | k3s server, aarch64 builder, nix-serve cache | `100.84.230.4` |
| `oracle-in-arm1` | aarch64 | k3s server (`clusterInit`; agents and other servers join it) | `100.117.227.112` |
| `oracle-{eu,in,uk}-micro{1,2}` | x86_64 | k3s agents, 1 GB RAM, tainted `tiny` | eu1 `100.96.237.114`, eu2 `100.67.95.26`, in1 `100.79.237.15`, in2 `100.91.37.26`, uk1 `100.116.44.65`, uk2 `100.66.45.77` |
| `rpi` (Pi 4, Wi-Fi only, SD card) | aarch64 | k3s server | `100.118.166.120` |

**Restructure in progress** (`docs/ROADMAP.md` "Homelab restructure"): the cluster (3 servers + 6 micros) is live; `nuc7i3` is offline and has not joined; apps are not deployed yet. `s145` is retired (2026-12-08) and no longer in the repo.

Also `pro-darwin` / `air-darwin` (`darwinConfigurations`, never deploy-rs nodes) and `travelmate` (Plasma laptop on stable `nixpkgs`; no sops, k3s or deploy node — never add it to `lib/fleet.nix`).

## Environment (operator Macs)

- Nix is often not on PATH in non-interactive shells: `export PATH=/nix/var/nix/profiles/default/bin:$PATH`.
- `deploy`, `just`, `age`, `ssh-to-age`, `nixos-anywhere`, `disko` exist only in `nix develop` (from `anywhere/`). `tofu`, `sops`, `kubectl`, `oci`, `cf` are system binaries.
- `anywhere/.envrc` only exports `KUBECONFIG=~/.kube/homelab.yaml` and `SOPS_AGE_KEY_FILE`; it does not enter the dev shell. `just kubeconfig` (re)writes that kubeconfig from `oracle-in-arm1`.
- Pass `--accept-flake-config` when building from a Mac, or the flake's extra substituters are ignored.

## Commands

### Nix (from `anywhere/`)

```bash
nix flake check                                   # everything below plus deploy-rs schema/activate checks
nix build .#checks.x86_64-linux.fleet-invariants  # pure-eval assertions over fleet.nix / nixosConfigurations / deploy
nix build .#checks.x86_64-linux.ssh-access        # NixOS VM test of SSH hardening (needs x86_64-linux builder)
nix build .#checks.x86_64-linux.deploy-schema     # deploy-rs schema
nix eval --raw .#darwinConfigurations.pro-darwin.system.drvPath   # eval a Mac after editing its files (or air-darwin)
nix build -L .#nixosConfigurations.<host>.config.system.build.toplevel
nix eval --json .#fleet                           # fleet inventory (order = deploy order)
nix eval --json --impure --expr '(import ./lib/binary-caches.nix).valid'   # cache inventory self-checks

nix develop -c deploy .#<host>                    # state-changing
nix develop -c deploy --targets .#oracle-eu-micro1 .#oracle-eu-micro2
sudo darwin-rebuild switch --flake .#pro-darwin   # or .#air-darwin; `build` instead of `switch` for a dry run
```

Deploy order: `oracle-eu-micro2` (x86 canary) → `oracle-eu-arm1` (arm canary) → other workers; the three servers one at a time, waiting for `Ready` in between, so etcd keeps quorum. While `nuc7i3` (the x86 builder) is offline, micros need `deploy --remote-build`: they build themselves; the first build compiles deploy-rs's activation helper (slow on 1 GB, then cached on the host). For `nixos-rebuild` remote activation use `--elevate=sudo`, not `--use-remote-sudo`.

### Kubernetes

```bash
just render <app>      # kubectl kustomize, offline
just diff <app>        # kubectl diff against the live cluster (secrets excluded)
just deploy <app>      # state-changing: sops-decrypt *secret.yaml into kubectl apply, then kubectl apply -k
just deploy-all        # monitoring, then cloudflared, then garage
just taint-tiny        # re-apply tiny=true:NoSchedule to the six micros
```

### IaC (from repo root)

```bash
make -C IaC fmt && tofu -chdir=IaC validate        # fmt touches only *.tf (recursive tofu fmt would hit encrypted tfvars)
make -C IaC ENV=<beijns|beijnseu|beijnsuk> check-auth|init|plan|deploy   # deploy = apply; TARGET=<addr> limits an apply
```

### Lint

`pre-commit run --all-files`: hygiene, gitleaks, SOPS-encryption guard, AGE-key guard, `nix-instantiate --parse`, `tofu fmt`. nixfmt/statix/deadnix are deliberately off (tree would fail) — don't enable without a one-off cleanup commit.

## Nix fleet

- **`lib/fleet.nix` is the inventory** (system, role, wave, order, timeouts, `remoteBuild`, `fastConnection`). `deploy.nodes` and `#fleet` derive from it; `nixosConfigurations` in `flake.nix` are hand-listed. Adding a host touches `lib/fleet.nix`, `flake.nix`, `hosts/<name>/`, `.sops.yaml`, and the host count in `tests/fleet-invariants.nix` (currently 10).
- Fleet hosts use `nixpkgs-unstable`; stable `nixpkgs` is for the devShell and `travelmate`. `rpi` uses `nixos-raspberrypi.lib.nixosSystem` and keeps activationTimeout 900 / confirmTimeout 180 (Wi-Fi reassociation) — don't normalize.
- Shared config lives in `profiles/`; hosts set only hostname, k3s nodeName/nodeIP, Tailscale flags and hardware/boot overrides. Optional pieces: `fleet.binaryCache` (eu-arm1 only), `k3s-cni.nix` (relinks CNI binaries on start), `smartd.nix` (bare metal: nuc7i3), `nix-builder.nix` (builder hosts). `profiles/hermes-agent.nix` was removed on purpose — don't recreate it.
- **Secret gating is per file:** profiles check `builtins.pathExists` on `secrets/<host>/secrets.yaml` for Tailscale, k3s, binary cache and Wi-Fi. A missing file silently disables the service instead of failing eval — check for the file before concluding something is "not configured".
- **Builders:** both Macs register `nuc7i3` (x86_64-linux) and `oracle-eu-arm1` (aarch64-linux). `remoteBuild = false` on micros, `oracle-in-arm1`, `rpi`; `true` on `oracle-eu-arm1`, `nuc7i3`. A builder host must keep `remoteBuild = true` (asserted; keep `builderHosts` in sync with `/etc/nix/machines`). Builders need `programs.ssh.knownHosts` entries on the Macs (the nix-daemon offloads as root). Each Mac's daemon uses `/etc/nix/fleet-builder-key`, copied from a dedicated `~/.ssh/nix-builder_ed25519` (not the interactive key — that lives in 1Password) and authorized only on builder hosts, only for `nix-daemon --stdio` (`profiles/nix-builder.nix`). air-darwin's key is not generated yet.
- **Binary caches** (`lib/binary-caches.nix`): scopes `fleet`, `rpi`, `arm`; `flake.nix` `nixConfig` must stay a literal copy of `flakeNixConfig` (checked) — edit both together. `arm` is the tailnet-only nix-serve on `oracle-eu-arm1`; `oracle-in-arm1` is intentionally absent until it has a keypair (a placeholder breaks eval).
- **One rollout path:** deploy-rs from a Mac. The GitHub Actions release/reconcile pipeline was removed 2026-12-08.
- `nixos-anywhere` is destructive (disko reformat) — never for routine updates. For 1 GB micros run it from an x86_64 host (`nuc7i3`, or an existing micro with `--store-paths`) with 2 G swap on the target and the target booted into Ubuntu's 6.8 kernel (kexec on the 7.0 kernel runs out of memory); see `anywhere/docs/ORACLE-IN-MICRO-NIXOS.md`.

## Kubernetes (k3s)

- **Push-based, no GitOps** (decision 2026-12-08): nothing in the cluster watches Git. A change is live only after `just deploy <app>` from a Mac; drift is not reverted. Deployed apps: `monitoring` (k3s `HelmChart`, pinned to `oracle-in-arm1`), `cloudflared`, `garage` (only a Service + EndpointSlice and monitoring for the Garage that runs on the micros, see below), `vaultwarden` (pinned to `oracle-in-arm1`, tailnet-only at `v1.beijns.eu.org`, backups to Cloudflare R2 by two sidecars, verified every 6 h; see `k8s/vaultwarden/README.md`), and `care` (a disposable CARE test instance for plugs, pinned to `oracle-eu-arm1`; its images are built on the Mac and imported with `just care-images`, so it is not in `deploy-all`; see `k8s/care/README.md`). Parked, not deployed: `immich` (still uses Flux `HelmRelease` and s145 `hostPath` volumes — must be converted before use).
- **Garage** (S3, `docs/GARAGE-PLAN.md`) runs as a NixOS service on the six micros (`profiles/garage.nix`), not in k8s: zones `eu`/`in`/`uk` (one per region), replication 3, 30 GB per node (~56 GiB usable), tailnet-only on 3900 (S3), 3901 (RPC), 3903 (admin/metrics). Pods use `http://garage.garage.svc:3900` (a selector-less Service whose EndpointSlice lists the micros' Tailscale IPs; update it if a micro's IP changes). The layout lives in Garage's metadata: change it with `sudo garage layout …` on any micro, never by reinstalling two micros of one zone at once. The micros' kubelet reserves 500Mi for it, leaving ~350 MiB allocatable.
- Helm charts go through k3s's built-in helm-controller (`helm.cattle.io/v1` `HelmChart`, values inline in `valuesContent`); there is no Flux `HelmRelease`/`HelmRepository`. The controller installs chart CRDs only on first install.
- Stateful apps use node-local `local-path` PVCs, so each pins `nodeSelector: kubernetes.io/hostname: <node>`; there is no shared or replicated storage.
- Traefik is the only ingress (Cloudflare DNS-01 ACME, no cert-manager), pinned to `oracle-in-arm1` (its `acme.json` is on a local-path PVC). Its HelmChartConfig and Cloudflare Secret come from NixOS on every server (`profiles/traefik.nix`, token in `secrets/k3s-servers/secrets.yaml`). Middleware is namespace-scoped: reference `security-headers` in the app's own namespace.
- The `tiny=true:NoSchedule` taint is not in NixOS; re-apply after a node (re)joins: `kubectl taint node <micro> tiny=true:NoSchedule --overwrite`.
- Agents and joining servers register through `oracle-in-arm1`'s Tailscale IP, hardcoded in both `profiles/k3s-agent.nix` and `profiles/k3s-server.nix` (keep in sync). Servers use embedded etcd with raised timeouts (`heartbeat-interval=500`, `election-timeout=5000`) because peers span Mumbai, Frankfurt and home. etcd snapshots (every 12 h, compressed) stay local (keep 5) and also go to Garage bucket `k3s-etcd` (keep 28 per server), each server through its nearest micro (`profiles/k3s-server.nix`, key in `secrets/k3s-servers`). `k3s etcd-snapshot save|list` from the shell ignores the server's flags: pass the `--etcd-s3*` flags and source `/run/secrets/rendered/k3s-etcd-s3.env` to reach S3. Cluster traffic uses `--flannel-iface=tailscale0`.

## Secrets (SOPS + age)

- `export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"` before any `sops` command. After editing `.sops.yaml`, run `sops updatekeys <file>`. Never let a formatter rewrite a SOPS file (MAC covers exact bytes).
- Host keys are pre-provisioned at `/var/lib/sops-nix/key.txt` (`sops.age.generateKey = false`).
- In-cluster secrets (`anywhere/k8s/<app>/*secret.yaml`) are encrypted to `pro_darwin` + `mark` only and decrypted on the Mac by `just deploy`; they are not listed in the app's `kustomization.yaml`. Each needs its **own** `creation_rules` entry in `anywhere/.sops.yaml` with `encrypted_regex: "^(data|stringData)$"`.
- IaC secrets (`IaC/*.tfvars`, `IaC/secrets/*.env`) are encrypted to `mark` + `pro_darwin` only; `master` is retired. `mark` lives on `air-darwin`. Legacy tracked `anywhere/secrets/*/key.txt` files are not a pattern to copy.

## IaC (OpenTofu)

- Always go through the Makefile: it decrypts tfvars/env in memory with `sops exec-file`; never create plaintext tfvars. There is no test suite — `tofu validate` is the static check, `make plan` the behavioral one.
- OCI auth is `SecurityToken` sessions that expire after ~1 h; `check-auth` re-authenticates through a browser login on `localhost:8181`, so only one `oci session authenticate` can run at a time.
- State backend is Cloudflare R2 (bucket `tofu-backend`, `IaC/backend.tf`, no Tailscale needed) with native `use_lockfile` locking; the S3 key pair is in `IaC/secrets/<env>.env`. Garage is not used for state. On a transient `tls: handshake failure` against R2, retry or prefix with `GODEBUG=tlsmlkem=0,tls13kyber=0`.
- Both VCNs are dual-stack (`IaC/ipv6.tf`). Enabling IPv6 on a VCN is two passes: `make -C IaC ENV=<env> TARGET=oci_core_vcn.vcn deploy`, then a normal `deploy` (the provider leaves `ipv6cidr_blocks` empty at plan time). Never set `create_vnic_details.assign_ipv6ip` — ForceNew, replaces the instance; `oci_core_ipv6` on the existing VNIC is used instead.
- IPv6 egress deliberately excludes UDP from the Tailscale port (`tailscale_ipv6_underlay = false`): the Jio↔OCI IPv6 path drops full-size WireGuard packets, breaking SSH over the tailnet while `tailscale ping` still works. Don't collapse it back into one `::/0` rule.
- Instances `ignore_changes` on `availability_domain` and `metadata["user_data"]`; micro cloud-init is one-shot (re-provision needs `taint` + apply).

## CI

Only three workflows: `nix-cache-keys.yml` (PR paths + push to main on the cache inventory, plus daily at 04:17 UTC; validates, never rotates keys) and the manual IaC `apply.yml` / `destroy.yml`. There is no NixOS CI.
