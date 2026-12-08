# Fleet maintenance

This runbook covers routine validation, deployment, rollback, and cluster
checks for the systems defined in `anywhere/flake.nix`. Run commands from
`anywhere/` unless stated otherwise.

## Safety model

- Review `git status --short` and the relevant diff before every operation.
- Use deploy-rs for routine NixOS updates; do not use `nixos-anywhere`.
- Deploy canaries first, then workers; deploy the three k3s servers one at a
  time so etcd keeps quorum.
- Keep at least one known-good generation until the cluster is stable.
- Never write decrypted SOPS data to the repository.

## Daily health checks

```bash
../.claude/skills/fleet-health/scripts/fleet-health.sh   # read-only snapshot: nodes, pods, hosts
kubectl get nodes -o wide                              # KUBECONFIG=~/.kube/homelab.yaml via direnv
kubectl get pods -A
ssh duck@oracle-in-arm1 'systemctl is-system-running; systemctl --failed'
```

If `~/.kube/homelab.yaml` is missing or stale, `just kubeconfig` rewrites it
from `oracle-in-arm1`.

Check a worker when investigating a node-specific problem:

```bash
ssh duck@oracle-in-micro1 \
  'hostname; systemctl is-system-running; systemctl --failed; sudo tailscale ip -4'
```

Hosts are intentionally minimal. Use `nix shell nixpkgs#<package>` for a
temporary diagnostic tool instead of adding it permanently.

## Validate Nix changes

Evaluate or build the affected host before broad validation:

```bash
nix eval --raw .#nixosConfigurations.oracle-eu-micro1.config.networking.hostName
nix build -L .#nixosConfigurations.oracle-eu-micro1.config.system.build.toplevel
nix flake check
```

New Nix files must be staged because flakes ignore untracked files.

Confirm deploy-rs placement when changing build topology:

```bash
nix eval .#deploy.nodes.oracle-eu-micro1.remoteBuild  # false
nix eval .#deploy.nodes.oracle-in-micro2.remoteBuild  # false
nix eval .#deploy.nodes.oracle-in-arm1.remoteBuild    # false
nix eval .#deploy.nodes.rpi.remoteBuild               # false
nix eval .#deploy.nodes.oracle-eu-arm1.remoteBuild    # true (is the aarch64 builder)
nix eval .#deploy.nodes.nuc7i3.remoteBuild            # true (is the x86_64 builder)
```

From `pro-darwin`, verify the relevant distributed builder before deploying:

```bash
nix store info --store 'ssh-ng://duck@nuc7i3'          # x86_64 builder
nix store info --store 'ssh-ng://duck@oracle-eu-arm1'  # aarch64 builder
nix config show | grep '^builders ='
cat /etc/nix/machines
```

Both should report `Trusted: 1`. If offload fails with "Host key verification
failed", the system-wide `/etc/ssh/ssh_known_hosts` is missing an entry — the
nix-daemon runs as root and does not read your `~/.ssh/known_hosts`. Fix it in
`programs.ssh.knownHosts` in `hosts/pro-darwin/darwin-configuration.nix`, not by
sshing manually to accept the key. The daemon authenticates with
`/etc/nix/fleet-builder-key` (copied from `~/.ssh/nix-builder_ed25519`), which
builder hosts accept only for `nix-daemon --stdio` (`profiles/nix-builder.nix`).

The four micros use `remoteBuild = false` and build on `nuc7i3`; `oracle-in-arm1`
and `rpi` use `remoteBuild = false` and build on `oracle-eu-arm1`. The two
builder hosts build on themselves. While `nuc7i3` is offline, deploy micros with
`nix develop -c deploy --remote-build .#<micro>` so each builds itself (the
first build compiles deploy-rs's activation helper; slow on 1 GB, then cached).

## Deploy NixOS

One host:

```bash
nix develop -c deploy .#oracle-eu-micro2
```

All four micro workers:

```bash
nix develop -c deploy --targets \
  .#oracle-eu-micro1 .#oracle-eu-micro2 \
  .#oracle-in-micro1 .#oracle-in-micro2
```

A safe order for input or shared-profile updates (`nix eval --json .#fleet`
gives the same order):

1. x86 canary: `oracle-eu-micro2`
2. arm canary: `oracle-eu-arm1` (a k3s server)
3. Remaining micros: `oracle-eu-micro1`, `oracle-in-micro1`, `oracle-in-micro2`
4. Remaining servers, **one at a time**: `oracle-in-arm1`, then `rpi`
5. `nuc7i3` (when online)

Never take two of the three servers (`oracle-in-arm1`, `oracle-eu-arm1`, `rpi`)
down at once: etcd loses quorum. Wait for each to be `Ready` before the next.

After each batch, verify the target generation and cluster health:

```bash
ssh duck@oracle-eu-micro2 \
  'readlink -f /run/current-system; systemctl is-system-running; systemctl --failed'
kubectl get nodes -o wide
kubectl get pods -A
```

Deploy-rs success ends with activation and deployment confirmation. Treat an
activation timeout, failed magic rollback check, or unreachable target as a
failed deployment even if the build completed.

## Roll back

```bash
ssh duck@oracle-eu-micro2 'sudo nixos-rebuild list-generations | tail'
ssh duck@oracle-eu-micro2 'sudo nixos-rebuild switch --rollback'
```

Re-run the host and cluster checks after rollback. If a host cannot boot, use
its physical or cloud console; avoid changing another host until the first is
recovered.

## nixos-rebuild fallback

Use this only when debugging deploy-rs or when explicit build and target hosts
are useful:

```bash
nix run nixpkgs#nixos-rebuild -- \
  switch \
  --flake .#oracle-eu-arm1 \
  --target-host duck@oracle-eu-arm1 \
  --build-host duck@oracle-eu-arm1 \
  --elevate=sudo \
  --no-reexec \
  --use-substitutes
```

The supported privilege flag is `--elevate=sudo`, not `--use-remote-sudo`.

## pro-darwin and air-darwin

Neither Mac is a deploy-rs node. Build before switching:

```bash
sudo darwin-rebuild build --flake .#pro-darwin   # or .#air-darwin
sudo darwin-rebuild switch --flake .#pro-darwin  # or .#air-darwin
```

Preserve the host invariants documented in `hosts/pro-darwin/AGENTS.md` and
`hosts/air-darwin/AGENTS.md`.

## ARM binary cache (oracle-eu-arm1)

`oracle-eu-arm1` serves a self-hosted Nix binary cache (`nix-serve`, see
`profiles/binary-cache.nix`) to the other aarch64 nodes over Tailscale at
`http://100.84.230.4:5000`. It is enabled only when
`secrets/oracle-eu-arm1/secrets.yaml` exists, because the NAR signing key
(`nix-cache-signing-key`) comes from it. The matching public key is committed
in `lib/binary-caches.nix` under the `arm` scope; `rpi` and `oracle-in-arm1`
consume it.

Check the cache from the operator machine or any tailnet host:

```bash
ssh duck@oracle-eu-arm1 \
  'systemctl status nix-serve --no-pager; journalctl -u nix-serve -n 50 --no-pager'
curl -fsS http://100.84.230.4:5000/nix-cache-info
```

Hermes Agent no longer runs on any NixOS host (removed in commit `6b6690a`);
the `hermes/*` entries still present in `secrets/oracle-eu-arm1/secrets.yaml`
are legacy and have no declarations in `hosts/oracle-eu-arm1/sops.nix`.

## SOPS operations

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"
sops secrets/k3s/secrets.yaml
sops -d secrets/k3s/secrets.yaml >/dev/null
sops updatekeys secrets/k3s/secrets.yaml
```

Re-key every affected shared or host file after changing `.sops.yaml`. Only
public `age1...` recipients and encrypted SOPS files belong in Git. Never copy
a host private key into another host's directory.

## Kubernetes apps

Nothing in the cluster watches Git: apps under `k8s/` are applied from a Mac
with the `justfile` recipes, and drift is not reverted.

```bash
just render cloudflared  # offline render
just diff cloudflared    # read-only diff against the live cluster (secrets excluded)
just deploy cloudflared  # state-changing: sops-decrypt *secret.yaml into kubectl apply, then kubectl apply -k
just deploy-all          # monitoring, then cloudflared
```

`just deploy` changes the live cluster; commit the change too so the repo
matches. Check workloads after any cluster change:

```bash
kubectl get pods -A
kubectl get events -A --sort-by=.lastTimestamp
```

## Tiny workers

The four 1 GB micro nodes use zram and `max-pods=10`. Their
`tiny=true:NoSchedule` taint is intentionally maintained out of band. Verify or
restore it after registration or cluster reconstruction:

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints
just taint-tiny          # re-applies tiny=true:NoSchedule to all four micros
```

Only workloads designed for these nodes should tolerate that taint.

## Updating inputs

```bash
nix flake metadata
nix flake update
# or one input:
nix flake update nixpkgs
```

Build and deploy one worker before continuing through the safe order. Input
updates can change every host closure, so do not activate the whole fleet in a
single unverified step.

## Storage and garbage collection

Automatic weekly garbage collection retains recent generations. Inspect disk
usage before manual cleanup:

```bash
ssh duck@oracle-eu-micro1 'df -h / /nix; sudo nix path-info -Sh /run/current-system'
ssh duck@oracle-eu-micro1 \
  'sudo nix-collect-garbage --delete-older-than 7d; sudo nix store optimise'
```

Avoid `nix-collect-garbage -d` immediately after a risky deployment because it
can remove rollback generations.

## OpenTofu boundary

Use OpenTofu for OCI compute, network, and security-list changes; use Nix for
host services and Kubernetes node configuration. From the repository root:

```bash
make -C IaC fmt
tofu -chdir=IaC validate
make -C IaC ENV=beijns check-auth
make -C IaC ENV=beijns init
make -C IaC ENV=beijns plan
```

An apply is state-changing and is intentionally not part of this routine check.

## Reinstallation

`nixos-anywhere` with Disko can reformat the target disk. Use it only for an
explicit installation or recovery operation with a reviewed host-specific
runbook and backups. For 1 GB Oracle micro nodes, follow
[ORACLE-IN-MICRO-NIXOS.md](./docs/ORACLE-IN-MICRO-NIXOS.md); do not infer a
reinstall command from routine deployment examples.
