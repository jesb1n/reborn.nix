# Agent Rules

Primary rulebook for any agent in this repo. `CLAUDE.md` adds Claude-Code-only notes. `anywhere/hosts/pro-darwin/AGENTS.md` and `anywhere/hosts/air-darwin/AGENTS.md` override this file for those two hosts — read them before touching either.

## Hard rules

- No commit, push, delete, deploy, apply, destroy, `darwin-rebuild switch`, `kubectl apply`, Flux reconcile, SOPS re-key or `nixos-anywhere` until the user explicitly confirms that action.
- When prose and config disagree, config wins: `anywhere/flake.nix`, `anywhere/lib/fleet.nix`, `IaC/backend.tf`, `IaC/provider.tf`.
- Never print or commit decrypted secrets, age private keys (`AGE-SECRET-KEY-…`), `*.tfstate*`, `*.tfplan`, `IaC/.terraform/`, `anywhere/result`. Encrypted SOPS files and `age1…` public recipients are fine to track.
- `git add` new Nix files before any eval, build or deploy — flakes ignore untracked files.
- Follow each tool's upstream conventions (OpenTofu, Nix, k8s, Helm); prefer official charts over raw manifests.
- **Keep the record.** Before non-trivial work read `docs/ROADMAP.md`. When you finish work that changes infrastructure, picks an approach, or resolves an incident, append a dated entry to `docs/JOURNAL.md` (what happened, how it was verified), add one to `docs/DECISIONS.md` if an approach was chosen over alternatives, and update the matching `docs/ROADMAP.md` status — in the same commit as the change. Those three files hold history and intent; this file holds only current state. Never edit old journal or decision entries; supersede them.

## Layout

| Path | What |
|---|---|
| `IaC/` | OpenTofu for OCI (VCN, subnets, instances). Envs: `beijns` = Mumbai, `beijnseu` = Frankfurt |
| `anywhere/` | Standalone Nix flake: NixOS fleet (deploy-rs), two nix-darwin Macs, Flux GitOps for k3s. **Run Nix commands from here** |
| `anywhere/k8s/<app>/` + `anywhere/clusters/s145/<app>.yaml` | App manifests and their Flux registration |
| `docs/ROADMAP.md`, `docs/DECISIONS.md`, `docs/JOURNAL.md` | Intent, why, and what happened — see **Keep the record** above |
| `docs/`, `anywhere/docs/` | Setup/architecture docs and runbooks. `docs/CICD.md` is stale about NixOS workflow triggers |

| Host | Arch | Role | Tailscale IP |
|---|---|---|---|
| `s145` (home server) | x86_64 | k3s server in config (old single control plane; becomes an agent at its rebuild), x86_64 builder, holds critical data (1 TB HDD `/home/duck/sda`) | `100.69.231.117` |
| `nuc7i3` | x86_64 | k3s agent | `100.119.33.56` |
| `oracle-eu-arm1` | aarch64 | k3s server, aarch64 builder, nix-serve cache | `100.84.230.4` |
| `oracle-in-arm1` | aarch64 | k3s server (`clusterInit`; agents and other servers join it) | `100.117.227.112` |
| `oracle-{eu,in}-micro{1,2}` | x86_64 | k3s agents, 1 GB RAM, tainted `tiny` | eu1 `100.96.237.114`, eu2 `100.67.95.26`, in1 `100.79.237.15`, in2 `100.91.37.26` |
| `rpi` (Pi 4, Wi-Fi only, SD card) | aarch64 | k3s server | `100.118.166.120` |

**Control-plane migration in progress** (`docs/ROADMAP.md` "Three-server k3s control plane"): the 3-server embedded-etcd cluster on `oracle-in-arm1`, `oracle-eu-arm1` and `rpi` is live (2026-12-08); the micros, nuc7i3 and s145 have not joined it yet, and Flux is not bootstrapped. `/etc/nix/fleet-builder-key` on the Macs is currently not authorized on any host, so offloaded builds fail — use `deploy --remote-build` until it is fixed.

Also `pro-darwin` / `air-darwin` (`darwinConfigurations`, never deploy-rs nodes) and `travelmate` (Plasma laptop on stable `nixpkgs`; no sops, k3s or deploy node — never add it to `lib/fleet.nix`).

**`s145` is down since 2026-11-22** (root NVMe fails under sustained I/O; see `docs/ROADMAP.md` "Rebuild s145 on a new root disk" and `docs/JOURNAL.md`). Until it is rebuilt, the s145-pinned stateful apps and the x86_64 builder are unavailable, so the four micros (`remoteBuild = false`) cannot be built from a Mac. Remove this paragraph when s145 is back.

## Environment (operator Macs)

- Nix is often not on PATH in non-interactive shells: `export PATH=/nix/var/nix/profiles/default/bin:$PATH`.
- `deploy`, `flux`, `age`, `ssh-to-age`, `nixos-anywhere`, `disko` exist only in `nix develop` (from `anywhere/`). `tofu`, `sops`, `kubectl`, `oci`, `cf` are system binaries.
- `anywhere/.envrc` only exports `KUBECONFIG=~/.kube/s145.yaml` and `SOPS_AGE_KEY_FILE` (plus a `garage` helper); it does not enter the dev shell.
- Pass `--accept-flake-config` when building from a Mac, or the flake's extra substituters are ignored.

## Commands

### Nix (from `anywhere/`)

```bash
nix flake check                                   # everything below plus deploy-rs schema/activate checks
nix build .#checks.x86_64-linux.fleet-invariants  # pure-eval assertions over fleet.nix / nixosConfigurations / deploy
nix build .#checks.x86_64-linux.ssh-access        # NixOS VM test of SSH hardening (needs x86_64-linux builder)
nix build .#checks.x86_64-linux.deploy-schema     # deploy-rs schema (also: ci-deploy-schema)
nix eval --raw .#darwinConfigurations.pro-darwin.system.drvPath   # eval a Mac after editing its files (or air-darwin)
nix build -L .#nixosConfigurations.<host>.config.system.build.toplevel
nix eval --json .#fleet                           # fleet inventory as CI sees it
nix eval --json --impure --expr '(import ./lib/binary-caches.nix).valid'   # cache inventory self-checks
bash -n scripts/fleet-release scripts/fleet-reconcile scripts/release.sh scripts/reconcile.sh
FLEET_RECONCILE_RETRY_BASE_SECONDS=0 FLEET_RECONCILE_RETRY_JITTER_SECONDS=0 bash tests/fleet-reconcile.sh

nix develop -c deploy .#<host>                    # state-changing
nix develop -c deploy --targets .#oracle-eu-micro1 .#oracle-eu-micro2
sudo darwin-rebuild switch --flake .#pro-darwin   # or .#air-darwin; `build` instead of `switch` for a dry run
```

Deploy order: `oracle-eu-micro2` (x86 canary) → `oracle-eu-arm1` (arm canary) → other workers → `s145` last. For `nixos-rebuild` remote activation use `--elevate=sudo`, not `--use-remote-sudo`.

### Kubernetes

```bash
kubectl kustomize anywhere/k8s/<app>                              # render one app offline
kubectl apply --dry-run=client -f anywhere/clusters/s145/<app>.yaml
flux reconcile kustomization <name> -n flux-system --with-source   # after commit + push to main
```

### IaC (from repo root)

```bash
make -C IaC fmt && tofu -chdir=IaC validate        # fmt touches only *.tf (recursive tofu fmt would hit encrypted tfvars)
make -C IaC ENV=<beijns|beijnseu> check-auth|init|plan|deploy   # deploy = apply; TARGET=<addr> limits an apply
```

### Lint

`pre-commit run --all-files`: hygiene, gitleaks, SOPS-encryption guard, AGE-key guard, `nix-instantiate --parse`, `tofu fmt`. nixfmt/statix/deadnix are deliberately off (tree would fail) — don't enable without a one-off cleanup commit.

## Nix fleet

- **`lib/fleet.nix` is the inventory** (system, role, wave, order, timeouts, `remoteBuild`, `fastConnection`). `deploy.nodes`, `ciDeploy.nodes`, release packages and `#fleet` derive from it; `nixosConfigurations` in `flake.nix` are hand-listed. Adding a host touches `lib/fleet.nix`, `flake.nix`, `hosts/<name>/`, `.sops.yaml`, and the host count in `tests/fleet-invariants.nix` (currently 9).
- Fleet hosts use `nixpkgs-unstable`; stable `nixpkgs` is for the devShell and `travelmate`. `rpi` uses `nixos-raspberrypi.lib.nixosSystem` and keeps activationTimeout 900 / confirmTimeout 180 (Wi-Fi reassociation) — don't normalize.
- Shared config lives in `profiles/`; hosts set only hostname, k3s nodeName/nodeIP, Tailscale flags and hardware/boot overrides (`s145` forces systemd-boot). Optional pieces: `fleet.binaryCache` (eu-arm1 only), `fleet.pihole` (`profiles/pihole.nix`, currently imported by no host; removed from rpi 2026-12-08), `k3s-cni.nix` (relinks CNI binaries on start), `smartd.nix` (bare metal), `s145` extras `samba.nix`, `traefik.nix`, `wifi-watchdog.nix`. `profiles/hermes-agent.nix` was removed on purpose — don't recreate it.
- **Secret gating is per file:** profiles check `builtins.pathExists` on `secrets/<host>/secrets.yaml` for Tailscale, k3s, binary cache, Pi-hole and Wi-Fi. A missing file silently disables the service instead of failing eval — check for the file before concluding something is "not configured".
- **Builders:** both Macs register `s145` (x86_64-linux) and `oracle-eu-arm1` (aarch64-linux). `remoteBuild = false` on micros, `oracle-in-arm1`, `rpi`; `true` on `s145`, `oracle-eu-arm1`, `nuc7i3`. A builder host must keep `remoteBuild = true` (asserted; keep `builderHosts` in sync with `/etc/nix/machines`). Builders need `programs.ssh.knownHosts` entries and all share `/etc/nix/fleet-builder-key` (copy of the maintainer's `~/.ssh/id_ed25519`) — rotating it breaks every builder.
- **Binary caches** (`lib/binary-caches.nix`): scopes `fleet`, `rpi`, `arm`; `flake.nix` `nixConfig` must stay a literal copy of `flakeNixConfig` (checked) — edit both together. `arm` is the tailnet-only nix-serve on `oracle-eu-arm1`; `oracle-in-arm1` is intentionally absent until it has a keypair (a placeholder breaks eval).
- **Two rollout paths:** deploy-rs from a Mac (supervised), or GitHub Actions `nixos-ci.yml` (per-arch release closures via `scripts/fleet-release`) + `nixos-reconcile.yml` (`scripts/fleet-reconcile`: verify, preflight over SSH, activate canary → workers → control-plane with rollback; default `check-only`). Both are `workflow_dispatch`-only. `fleet-reconcile` still assumes exactly one `role = "server"` host and refuses the current multi-server inventory until it is reworked.
- `nixos-anywhere` is destructive (disko reformat) — never for routine updates. For 1 GB micros run it from `s145` with 2 G swap on the target; see `anywhere/docs/ORACLE-IN-MICRO-NIXOS.md`.

## Kubernetes (k3s, Flux)

- **Everything under `anywhere/k8s/` is Flux-managed** via `anywhere/clusters/s145/<app>.yaml`; a new directory deploys nothing until registered, and `kubectl apply` on Flux-owned resources is reverted. `infra` is the dependency root — reconcile it first; it feeds `cloudflared`, `garage`, `immich` → `immich-public-proxy`, `litellm`, `monitoring`, `omniroute`, `vaultwarden`.
- Stateful apps pin `nodeSelector: kubernetes.io/hostname: s145` (local-path PVCs). Exceptions: `monitoring` → `oracle-in-arm1`, `litellm` → `oracle-eu-arm1` (NodePort), `omniroute` → `nuc7i3` (tailnet NodePorts).
- Traefik is the only ingress (Cloudflare DNS-01 ACME, no cert-manager). Its HelmChartConfig and ACME secret come from NixOS activation on s145 (`hosts/s145/traefik.nix`), not Flux. Middleware is namespace-scoped: reference `security-headers` in the app's own namespace. `immich-public-proxy` is reached through the Cloudflare Tunnel, not Traefik.
- The `tiny=true:NoSchedule` taint is not in NixOS; re-apply after rebuilds: `ssh duck@s145 'sudo k3s kubectl taint node <micro> tiny=true:NoSchedule --overwrite'`.
- Agents and joining servers register through `oracle-in-arm1`'s Tailscale IP, hardcoded in both `profiles/k3s-agent.nix` and `profiles/k3s-server.nix` (keep in sync). Servers use embedded etcd with raised timeouts (`heartbeat-interval=500`, `election-timeout=5000`) because peers span Mumbai, Frankfurt and home. Cluster traffic uses `--flannel-iface=tailscale0`.

## Secrets (SOPS + age)

- `export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"` before any `sops` command. After editing `.sops.yaml`, run `sops updatekeys <file>`. Never let a formatter rewrite a SOPS file (MAC covers exact bytes).
- Host keys are pre-provisioned at `/var/lib/sops-nix/key.txt` (`sops.age.generateKey = false`).
- In-cluster secrets (`anywhere/k8s/<app>/*secret.yaml`) use the `s145_cluster` recipient and each need their **own** `creation_rules` entry in `anywhere/.sops.yaml` with `encrypted_regex: "^(data|stringData)$"`.
- IaC secrets (`IaC/*.tfvars`, `IaC/secrets/*.env`) are encrypted to `mark` + `pro_darwin` only; `master` is retired. `mark` lives on `air-darwin`. Legacy tracked `anywhere/secrets/*/key.txt` files are not a pattern to copy.

## IaC (OpenTofu)

- Always go through the Makefile: it decrypts tfvars/env in memory with `sops exec-file`; never create plaintext tfvars. There is no test suite — `tofu validate` is the static check, `make plan` the behavioral one.
- OCI auth is `SecurityToken` sessions that expire after ~1 h; `check-auth` re-authenticates through a browser login on `localhost:8181`, so only one `oci session authenticate` can run at a time.
- State backend is Cloudflare R2 (bucket `tofu-backend`, `IaC/backend.tf`, no Tailscale needed) with native `use_lockfile` locking; the S3 key pair is in `IaC/secrets/<env>.env`. Garage on s145 is no longer used. On a transient `tls: handshake failure` against R2, retry or prefix with `GODEBUG=tlsmlkem=0,tls13kyber=0`.
- Both VCNs are dual-stack (`IaC/ipv6.tf`). Enabling IPv6 on a VCN is two passes: `make -C IaC ENV=<env> TARGET=oci_core_vcn.vcn deploy`, then a normal `deploy` (the provider leaves `ipv6cidr_blocks` empty at plan time). Never set `create_vnic_details.assign_ipv6ip` — ForceNew, replaces the instance; `oci_core_ipv6` on the existing VNIC is used instead.
- IPv6 egress deliberately excludes UDP from the Tailscale port (`tailscale_ipv6_underlay = false`): the Jio↔OCI IPv6 path drops full-size WireGuard packets, breaking SSH over the tailnet while `tailscale ping` still works. Don't collapse it back into one `::/0` rule.
- Instances `ignore_changes` on `availability_domain` and `metadata["user_data"]`; micro cloud-init is one-shot (re-provision needs `taint` + apply).

## CI

All workflows are `workflow_dispatch`-only except `nix-cache-keys.yml` (PR paths + push to main on the cache inventory, plus daily at 04:17 UTC; validates, never rotates keys). `apply.yml` / `destroy.yml` are the IaC equivalents.
