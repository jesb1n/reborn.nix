# reborn.nix

Declarative infrastructure for a hybrid NixOS fleet spanning Oracle Cloud, a home lab, a Raspberry Pi, and two nix-darwin workstations. OpenTofu provisions OCI resources; Nix flakes configure machines; k3s runs applications, applied from an operator Mac with `just`.

This repository is operator-specific. It is useful as a reference, but values such as OCI compartments, hostnames, encrypted secrets, Tailnet addresses, and DNS zones must be replaced before reuse.

## Repository Map

| Path | Purpose |
| --- | --- |
| [`IaC/`](IaC/) | OpenTofu configuration for OCI networks and compute in the `beijns`, `beijnseu` and `beijnsuk` environments |
| [`anywhere/`](anywhere/) | NixOS and nix-darwin flake, deploy-rs targets, SOPS declarations, and Kubernetes resources |
| [`anywhere/k8s/`](anywhere/k8s/) | Kubernetes application manifests, applied with [`anywhere/justfile`](anywhere/justfile) |
| [`docs/`](docs/) | Architecture, prerequisites, setup, and CI/CD guidance |

## Current Architecture

```text
OCI India + OCI Europe ─┐
nuc7i3 (home) ──────────┼── Tailscale mesh ── k3s: 3 embedded-etcd servers
Raspberry Pi ───────────┘                     (oracle-in-arm1, oracle-eu-arm1, rpi)
                                                   ├── Traefik ingress + Cloudflare DNS-01
                                                   ├── node-local storage, pinned per app
                                                   └── workloads across servers and agents

pro-darwin ── OpenTofu / deploy-rs / kubectl / just / SOPS operator workstation
air-darwin ── second operator Mac (same tooling, holds the `mark` SOPS key)
```

- The control plane is three k3s servers with embedded etcd: `oracle-in-arm1` (cluster init), `oracle-eu-arm1`, and `rpi`. `s145`, the former single control plane, was retired on 2026-12-08.
- The four OCI E2.1.Micro instances are 1 GB agents in India and Europe, tainted `tiny`.
- `nuc7i3` is an on-premises agent and the x86_64 builder; `oracle-eu-arm1` is the aarch64 builder. `pro-darwin` and `air-darwin` are managed separately with nix-darwin.
- Cluster networking and management traffic use Tailscale. Traefik and Cloudflare Tunnel provide application ingress.
- OpenTofu state is stored in a private Cloudflare R2 bucket (`tofu-backend`) with native locking; it is not in OCI Object Storage or a local file.

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the full host and service topology.

## Safe Operator Workflow

### OCI infrastructure

The checked-in environment files are SOPS-encrypted and decrypted only in memory. OCI authentication uses expiring SecurityToken profiles.

```bash
make -C IaC ENV=beijns check-auth
make -C IaC ENV=beijns init
make -C IaC fmt
tofu -chdir=IaC validate
make -C IaC ENV=beijns plan
```

Use `ENV=beijnseu` for Frankfurt and `ENV=beijnsuk` for London. `deploy` changes OCI resources and must follow plan review.

### NixOS fleet

Run from `anywhere/`:

```bash
nix flake check
nix eval --raw .#nixosConfigurations.oracle-eu-micro2.config.networking.hostName
nix build -L .#nixosConfigurations.oracle-eu-micro2.config.system.build.toplevel
nix develop -c deploy .#oracle-eu-micro2
```

Routine changes use deploy-rs from a Mac; there is no NixOS CI. `nixos-anywhere` is destructive installation tooling, not a deployment command.

### Kubernetes

Run from `anywhere/` (direnv sets `KUBECONFIG=~/.kube/homelab.yaml`):

```bash
kubectl get nodes
just diff cloudflared
just deploy cloudflared  # state-changing
```

Nothing in the cluster watches Git; a change is live only after `just deploy <app>`. Consult each app README before manual operations.

## Documentation

| Document | Scope |
| --- | --- |
| [`docs/PREREQUISITES.md`](docs/PREREQUISITES.md) | Required accounts, tools, credentials, and network access |
| [`docs/SETUP.md`](docs/SETUP.md) | Initial operator and environment setup |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Infrastructure, fleet, networking, storage, and application delivery |
| [`docs/CICD.md`](docs/CICD.md) | Current GitHub Actions behavior and limitations |
| [`anywhere/README.md`](anywhere/README.md) | NixOS, nix-darwin, deploy-rs, and SOPS usage |
| [`anywhere/MAINTENANCE.md`](anywhere/MAINTENANCE.md) | Day-to-day fleet and cluster runbook |
| [`anywhere/k8s/README.md`](anywhere/k8s/README.md) | Kubernetes application ownership and validation |

## Safety Boundaries

- Never commit plaintext secrets, age private keys, OCI credentials, Terraform state, plans, or PEM files.
- Treat `tofu apply`, `tofu destroy`, deploy-rs activation, `darwin-rebuild switch`, `kubectl apply` / `just deploy`, and SOPS re-keying as state-changing operations.
- Review an OpenTofu plan before applying it. OCI micro cloud-init is one-shot and existing instances ignore `metadata["user_data"]` changes.
- Deploy canaries before workers when updating shared Nix inputs, and the three k3s servers one at a time.
- Keep stateful Kubernetes workloads on the intended storage node and retain namespace-local Traefik middleware references.
