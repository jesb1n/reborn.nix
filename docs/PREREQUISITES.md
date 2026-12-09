# Prerequisites

This repository operates existing, personal infrastructure. It is not a turnkey free-tier template: account limits, DNS zones, hostnames, Tailnet addresses, secrets, and OCI capacity are environment-specific.

## Access

You need authorized access to:

- the OCI tenancies, compartments, and regions represented by `beijns`, `beijnseu` and `beijnsuk`;
- OCI CLI SecurityToken profiles with those names in `~/.oci/config`;
- the Tailscale network containing the fleet;
- the SOPS age identity configured by `SOPS_AGE_KEY_FILE`;
- the GitHub repository and Actions secrets if using the IaC workflows;
- the Cloudflare account used for DNS-01 and tunnel routes;
- SSH to `oracle-in-arm1` to write the k3s kubeconfig to `~/.kube/homelab.yaml` (`just kubeconfig`).

## Tools

The operator workstation needs:

| Tool | Use |
| --- | --- |
| OpenTofu | OCI plans and applies |
| OCI CLI | SecurityToken session authentication |
| SOPS and age | Encrypted IaC, host, and Kubernetes data |
| Nix with flakes | NixOS/nix-darwin evaluation and builds |
| deploy-rs | Routine NixOS activation |
| kubectl | Cluster inspection and applies |
| just | Cluster app recipes in `anywhere/justfile` (provided by `nix develop`) |
| Git and SSH | Source control and host access |

Most NixOS tooling is available through `nix develop` in `anywhere/`. `direnv` sets `KUBECONFIG` and `SOPS_AGE_KEY_FILE`, but does not enter the dev shell.

Check the local tools without changing infrastructure:

```bash
tofu version
oci --version
sops --version
nix --version
kubectl version --client
```

## OCI SecurityToken Profiles

The provider uses `auth = "SecurityToken"`; API-key environment variables are not the supported local path. Authenticate each environment before planning:

```bash
make -C IaC ENV=beijns check-auth
make -C IaC ENV=beijnseu check-auth
make -C IaC ENV=beijnsuk check-auth
```

The command opens OCI session authentication when a profile has expired. Never commit OCI session tokens or generated private keys.

## SOPS Identity

The expected operator identity file is:

```text
~/.config/sops/age/keys.txt
```

Set it explicitly when not using the repository environment:

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"
```

Verify access without printing plaintext:

```bash
sops -d IaC/beijns.tfvars >/dev/null
sops -d IaC/secrets/beijns.env >/dev/null
sops -d anywhere/secrets/k3s/secrets.yaml >/dev/null
```

Do not display decrypted content in logs or create plaintext tfvars as a workaround.

## Backend Connectivity

OpenTofu state uses Cloudflare R2 (bucket `tofu-backend`, `IaC/backend.tf`) with native locking; no Tailscale connection is needed. Before `init`, `plan`, or state commands, confirm the encrypted backend environment file (`IaC/secrets/<env>.env`, holding the R2 key pair) exists and decrypts for the selected environment.

A connectivity failure is not a reason to switch to local state. Changing the backend without a deliberate migration can split or lose state.

## Nix and SSH

- Enable `nix-command` and `flakes`.
- Accept the flake's configured substituters where appropriate.
- Ensure `duck@<host>` resolves through Tailscale/MagicDNS.
- Keep the configured SSH key available to the operator.
- Keep `nuc7i3` (x86_64) and `oracle-eu-arm1` (aarch64) reachable for Mac-initiated builds, and the dedicated builder key `~/.ssh/nix-builder_ed25519` installed as `/etc/nix/fleet-builder-key`.

Validate access:

```bash
ssh duck@oracle-in-arm1 hostname
ssh duck@oracle-eu-arm1 hostname
cd anywhere && nix flake metadata --no-write-lock-file >/dev/null
```

## Kubernetes

```bash
export KUBECONFIG="$HOME/.kube/homelab.yaml"
kubectl cluster-info
kubectl get nodes
```

In-cluster secrets are decrypted on the Mac by `just deploy`, so the SOPS identity above is all that is needed; nothing in the cluster holds an age key.

## Before Any Change

- Read the relevant app or migration runbook.
- Check `git status` and preserve unrelated work.
- Confirm the selected OCI environment and Git branch.
- Run format/evaluation checks before state-changing commands.
- Back up state and application data before storage, Disko, or control-plane work.
