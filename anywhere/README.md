# Fleet and cluster configuration

`anywhere/` is the standalone Nix flake that configures the eight NixOS fleet
hosts (plus the standalone `travelmate` laptop), the `pro-darwin` and
`air-darwin` operator Macs, and the Kubernetes resources running on the k3s
cluster.

- Routine NixOS updates use deploy-rs. Hosts do not upgrade themselves;
  pushing to `main` changes nothing on a host until it is deployed.
- `pro-darwin` and `air-darwin` use `darwin-rebuild`, not deploy-rs.
- New installations may use `nixos-anywhere`; it is destructive and is never a
  routine update command.
- Cluster applications under `k8s/` are applied from a Mac with `just deploy <app>`;
  nothing in the cluster watches Git.

See [MAINTENANCE.md](./MAINTENANCE.md) for day-to-day commands and the
[repository architecture](../docs/ARCHITECTURE.md) for the complete system
model.

## Directory map

| Path | Purpose |
| --- | --- |
| `flake.nix` | Inputs, host outputs, dev shells, and deploy-rs nodes |
| `lib/` | `fleet.nix` host inventory and `binary-caches.nix` cache trust inventory |
| `profiles/` | Shared NixOS behavior: base, server, Tailscale, k3s roles, Traefik, binary cache, Nix builder, smartd |
| `hosts/<name>/` | Host identity, disks, hardware overrides, and secret declarations |
| `secrets/` | SOPS-encrypted host and shared credentials |
| `k8s/` | Kubernetes app manifests (kustomize), one directory per app |
| `justfile` | `render`, `diff`, `deploy`, `deploy-all`, `taint-tiny`, `kubeconfig` recipes for the cluster |
| `tests/` | Fleet invariants and the SSH-access VM test |
| `docs/` | Installation, migration, and technical runbooks |

## Host outputs

| Host | Platform | Role | Build placement |
| --- | --- | --- | --- |
| `oracle-in-arm1` | `aarch64-linux` | k3s server (`clusterInit`), Traefik, monitoring | `oracle-eu-arm1` for Mac-initiated builds |
| `oracle-eu-arm1` | `aarch64-linux` | k3s server, ARM binary cache (`nix-serve`), distributed aarch64 Nix builder | target host (is the builder) |
| `nuc7i3` | `x86_64-linux` | k3s agent, distributed x86_64 Nix builder (currently offline) | target host (is the builder) |
| four Oracle micro nodes | `x86_64-linux` | resource-limited k3s agents, tainted `tiny` | `nuc7i3` for Mac-initiated builds (`--remote-build` while it is offline) |
| `rpi` | `aarch64-linux` | k3s server, exit node and LAN subnet router | `oracle-eu-arm1` for Mac-initiated builds |
| `travelmate` | `x86_64-linux` | standalone Plasma laptop; not in the fleet, not a deploy-rs node | local |
| `pro-darwin` | `aarch64-darwin` | operator workstation (MacBook Pro) | local Mac |
| `air-darwin` | `aarch64-darwin` | operator workstation (MacBook Air) | local Mac |

Two distributed builders are registered on each Mac, one per Linux
architecture: `nuc7i3` for `x86_64-linux` and `oracle-eu-arm1` for
`aarch64-linux`. The Mac's nix-daemon connects as root with
`/etc/nix/fleet-builder-key`, a dedicated key that builder hosts accept only
for `nix-daemon --stdio` (`profiles/nix-builder.nix`). The four micro nodes, `oracle-in-arm1`, and `rpi` use
`remoteBuild = false`, so the Mac evaluates the flake and the matching
builder compiles the closure.

`nuc7i3` and `oracle-eu-arm1` keep `remoteBuild = true` because each is itself a
registered builder — building on the target is building on the builder.
Flipping either to `false` would make Nix offload to that host, fetch the
outputs back to the Mac, then push the same closure back again.
`tests/fleet-invariants.nix` asserts this and fails `nix flake check` otherwise.
While `nuc7i3` is offline, deploy the micros with `deploy --remote-build` so
each builds its own closure.

## Management shell

From this directory:

```bash
direnv allow
nix develop
```

`direnv` only sets `KUBECONFIG` and `SOPS_AGE_KEY_FILE`; it does not enter the
dev shell. You can also run individual tools with `nix develop -c <command>`.

## Validate a change

Run the narrowest useful evaluation first, then the full flake check when Nix
files changed:

```bash
nix eval --raw .#nixosConfigurations.oracle-in-arm1.config.networking.hostName
nix build -L .#nixosConfigurations.oracle-in-arm1.config.system.build.toplevel
nix flake check
```

Git flakes do not include untracked files. Stage newly created Nix files before
evaluation.

For Kubernetes resources, render and diff one application:

```bash
just render <app>
just diff <app>
```

## Deploy NixOS

Deployment changes live state. Review the diff and validation output first.
Canaries first (`oracle-eu-micro2`, then `oracle-eu-arm1`), then workers; the
three k3s servers one at a time, waiting for `Ready` in between so etcd keeps
quorum:

```bash
nix develop -c deploy .#oracle-eu-micro2
nix develop -c deploy --targets \
  .#oracle-eu-micro1 .#oracle-in-micro1 .#oracle-in-micro2
nix develop -c deploy .#oracle-in-arm1   # then .#oracle-eu-arm1, then .#rpi, one by one
```

Use `nix develop -c deploy .` only when a fleet-wide activation is intentional;
it does not pace the servers.

`pro-darwin` and `air-darwin` are separate nix-darwin outputs:

```bash
sudo darwin-rebuild build --flake .#pro-darwin   # or .#air-darwin
sudo darwin-rebuild switch --flake .#pro-darwin  # or .#air-darwin
```

## Secrets

Hosts read their age private key from `/var/lib/sops-nix/key.txt` and decrypt
only the files for which their public `age1...` recipient is listed in
`.sops.yaml`. Shared values are stored in:

- `secrets/k3s/secrets.yaml`
- `secrets/tailscale/secrets.yaml`
- `secrets/k3s-servers/secrets.yaml` (servers only: Traefik's Cloudflare token)

Use an authorized operator identity when editing or re-keying:

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"
sops secrets/k3s/secrets.yaml
sops updatekeys secrets/k3s/secrets.yaml
```

Never commit plaintext secrets, age private keys, or rendered files from
`/run/secrets`.

## Kubernetes ownership

Deployment is push-based: application resources live under `k8s/<app>/` and
reach the cluster only through `just deploy <app>` from a Mac (or
`just deploy-all`). Drift is not reverted. In-cluster secrets are
SOPS-encrypted to the operator keys and decrypted on the Mac by `just deploy`.
See [k8s/README.md](./k8s/README.md).

Traefik (k3s bundled, configured by `profiles/traefik.nix` on every server,
pinned to `oracle-in-arm1`) is the only ingress controller. It owns DNS-01 ACME
and the global HTTP to HTTPS redirect. Application `Middleware` objects are
namespace-scoped. Storage is node-local `local-path`, so stateful workloads pin
to a node: monitoring to `oracle-in-arm1`.

## Installation boundary

`nixos-anywhere` with Disko can erase the target disk. Use it only for an
explicit installation or reinstallation, after checking the applicable
runbook. The 1 GB Oracle micro procedure must run from a roomier x86_64 host and
is documented in [ORACLE-IN-MICRO-NIXOS.md](./docs/ORACLE-IN-MICRO-NIXOS.md).
