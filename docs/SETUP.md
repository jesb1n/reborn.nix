# Setup

This guide prepares an authorized operator to work with the existing repository. Creating new OCI accounts, Tailnets, DNS zones, or replacement secrets is outside the normal setup path.

## 1. Clone and Enter the Repository

```bash
git clone git@github.com:jesb1n/reborn.nix.git
cd reborn.nix
```

Do not copy decrypted files or age private keys into the checkout.

## 2. Configure the Operator Age Identity

```bash
install -d -m 700 "$HOME/.config/sops/age"
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"
```

Provision the authorized identity through a secure out-of-band channel, then verify it without emitting plaintext:

```bash
sops -d IaC/beijns.tfvars >/dev/null
sops -d IaC/secrets/beijns.env >/dev/null
```

## 3. Configure OCI CLI Sessions

Create OCI CLI profiles named `beijns`, `beijnseu` and `beijnsuk` using the authorized tenancy identities. The OpenTofu provider consumes OCI SecurityToken sessions, not an inline PEM variable.

```bash
make -C IaC ENV=beijns check-auth
make -C IaC ENV=beijnseu check-auth
make -C IaC ENV=beijnsuk check-auth
```

Re-run `check-auth` whenever OCI reports an expired or invalid session.

## 4. Initialize an OpenTofu Environment

```bash
make -C IaC ENV=beijns init
make -C IaC fmt
tofu -chdir=IaC validate
make -C IaC ENV=beijns plan
```

`init` decrypts the selected tfvars and backend credentials only for the command, sets the state key to `<environment>.tfstate`, and selects the matching OCI profile. Repeat with `ENV=beijnseu` (Frankfurt) and `ENV=beijnsuk` (London).

Review plans for replacements, public IP changes, boot-volume changes, and unexpected cross-environment resources. Apply only after review:

```bash
make -C IaC ENV=beijns deploy
```

## 5. Prepare the Nix Workspace

```bash
cd anywhere
direnv allow                 # optional: exports KUBECONFIG and SOPS_AGE_KEY_FILE
nix develop                  # supplies deploy-rs, just, age, Disko, and install tools
nix flake check
```

New Nix files must be staged before flake evaluation because flakes ignore untracked files.

Evaluate one host before activation:

```bash
nix eval --raw .#nixosConfigurations.oracle-eu-micro2.config.networking.hostName
nix build -L .#nixosConfigurations.oracle-eu-micro2.config.system.build.toplevel
```

## 6. Routine NixOS Deployment

Use deploy-rs from `anywhere/`:

```bash
nix develop -c deploy .#oracle-eu-micro2
nix develop -c deploy .#oracle-eu-arm1
```

For shared input updates, deploy the canaries (`oracle-eu-micro2`, then `oracle-eu-arm1`) first, then the workers; deploy the three k3s servers (`oracle-in-arm1`, `oracle-eu-arm1`, `rpi`) one at a time so etcd keeps quorum. When deploying from an Apple Silicon Mac, the four micro targets build through the `nuc7i3` builder and `oracle-in-arm1`/`rpi` through the `oracle-eu-arm1` builder; the two builder hosts build on the target. While `nuc7i3` is offline, deploy micros with `nix develop -c deploy --remote-build .#<micro>`.

Do not use `nixos-anywhere` for routine updates. It runs Disko and can erase the target disk. Follow a host-specific reinstall runbook only when a destructive reinstall is intended.

## 7. Configure Cluster Access

Write the kubeconfig from the `clusterInit` server (reads `/etc/rancher/k3s/k3s.yaml` over SSH and points it at `oracle-in-arm1`'s Tailscale IP, mode 600):

```bash
cd anywhere
nix develop -c just kubeconfig
export KUBECONFIG="$HOME/.kube/homelab.yaml"
kubectl get nodes -o wide
```

The repository's `anywhere/.envrc` exports this path automatically after `direnv allow`.

## 8. Cluster App Changes

Nothing in the cluster watches Git; apps are applied from the Mac.

1. Edit resources in `anywhere/k8s/<app>/`.
2. From `anywhere/`, render and diff: `just render <app>`, `just diff <app>`.
3. Apply: `just deploy <app>` decrypts the app's `*secret.yaml` files into `kubectl apply`, then runs `kubectl apply -k`.
4. Commit the change so the repository matches the cluster.

`just deploy` changes the live cluster. Do not apply unreviewed changes.

## Troubleshooting

### OCI authentication fails

Run `make -C IaC ENV=<environment> check-auth` and complete browser authentication. Confirm the OCI profile name matches the encrypted environment.

### Backend initialization fails

State is in Cloudflare R2 (`IaC/backend.tf`). Verify the selected encrypted backend environment file decrypts. On a transient `tls: handshake failure`, retry or prefix the command with `GODEBUG=tlsmlkem=0,tls13kyber=0`. Do not replace the backend with local state.

### SOPS reports no matching key

Confirm `SOPS_AGE_KEY_FILE`, file permissions, and that the encrypted file contains the operator's public recipient. Never copy a host private key into the repository.

### A micro-node build fails locally

Confirm `nuc7i3` is online, reachable over SSH, and still configured as the x86_64 distributed builder on the Mac (`nix store info --store 'ssh-ng://duck@nuc7i3'`); while it is offline, use `deploy --remote-build`. For an ARM target (`oracle-in-arm1`, `rpi`), confirm `oracle-eu-arm1` the same way — `nix store info --store 'ssh-ng://duck@oracle-eu-arm1'` should report `Trusted: 1`.

### A k3s node does not join

Check Tailscale first, then `systemctl status k3s` on the agent. Agents and joining servers register through `https://100.117.227.112:6443` (`oracle-in-arm1`). Reapply the `tiny=true:NoSchedule` taint (`just taint-tiny`) after rebuilding a micro node.
