---
applyTo: "anywhere/**"
description: "Use when editing NixOS configurations, flake inputs, host configs, disko layouts, or SOPS secrets under the anywhere/ directory"
---

# NixOS Configuration Guidelines

## Deployment Workflow

1. Edit host config under `anywhere/hosts/<hostname>/configuration.nix`
2. Validate: `nix flake check`
3. Deploy: `nix develop -c deploy .#<hostname>`

**Never use `nixos-anywhere`** for routine changes — it wipes and reinstalls the host.

## Host File Layout

Each host has: `configuration.nix` (main config), `disko-config.nix` (disk layout), `sops.nix` (secret declarations). The ARM host also has `hardware-configuration.nix`.

## Secrets

- Encrypted with SOPS + age under `anywhere/secrets/`
- Decrypted at activation into `/run/secrets/<name>`
- Host age keys live at `/var/lib/sops-nix/key.txt`
- Shared secrets: `secrets/tailscale/secrets.yaml`, `secrets/k3s/secrets.yaml`; servers only: `secrets/k3s-servers/secrets.yaml`

## Build Constraints

- All four Oracle micro nodes use deploy-rs `remoteBuild = false`; Mac-initiated deployments build their `x86_64-linux` closures through the `nuc7i3` distributed builder. While `nuc7i3` is offline, deploy them with `deploy --remote-build` (they build on themselves).
- Two distributed builders are registered on each operator Mac (`pro-darwin`, `air-darwin`), one per Linux architecture: `nuc7i3` (x86_64-linux) and `oracle-eu-arm1` (aarch64-linux). The Macs connect with `/etc/nix/fleet-builder-key`, authorized only for `nix-daemon --stdio` (`profiles/nix-builder.nix`).
- `oracle-in-arm1` and `rpi` (aarch64): `remoteBuild = false` — built on `oracle-eu-arm1` rather than on the weak target hardware.
- `oracle-eu-arm1` and `nuc7i3`: `remoteBuild = true`. For builder hosts this is deliberate — building on the target *is* building on the builder, and flipping them to `false` would force a pointless closure round-trip. `tests/fleet-invariants.nix` enforces it.
- Both builders receive the Mac's local flake inputs through Nix; no repository checkout or synchronization is required on either.

## k3s Cluster

- Three embedded-etcd servers: `oracle-in-arm1` (`clusterInit`), `oracle-eu-arm1`, `rpi`; deploy them one at a time so etcd keeps quorum
- Agents and joining servers register through `oracle-in-arm1`'s Tailscale IP (`100.117.227.112`)
- Flannel traffic over `tailscale0` interface
- The four micros are tainted `tiny=true:NoSchedule` (out of band, `just taint-tiny`) with `max-pods=10`
- Services conditionally enabled via `builtins.pathExists` on secrets files
