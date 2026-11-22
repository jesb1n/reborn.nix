---
name: fleet-deploy
description: Roll out NixOS changes to this repo's fleet safely - validate, deploy with deploy-rs in canary order, verify, roll back - or drive the GitHub Actions release/reconcile path. Use whenever the user wants to deploy, roll out, push, activate, switch, update or upgrade a host or the fleet; bump flake inputs or nixpkgs; change anything under anywhere/profiles, anywhere/hosts, lib/fleet.nix or flake.nix and get it onto machines; roll back a host; or run nixos-ci / nixos-reconcile. Also use for "is this change safe to deploy" and for rebuilding the pro-darwin or air-darwin Macs.
---

# Fleet deploy

Work from `anywhere/`. Every activation changes a live machine, so each deploy
command, each `git commit`/`push`, and each workflow run in `deploy` mode needs
the user's explicit go-ahead for that step. Approval for the canary is not
approval for the next wave: report the result and ask again.

## 1. Scope the change

```bash
git status --short && git diff --stat
```

Work out which hosts the diff touches. A file under `hosts/<name>/` affects one
host; `profiles/`, `lib/`, `flake.nix` or `flake.lock` can affect all nine. To
see which closures really changed, compare drvPaths against `HEAD`:

```bash
for h in $(nix eval --json .#fleet | jq -r 'to_entries|sort_by(.value.order)[].key'); do
  new=$(nix eval --raw .#nixosConfigurations.$h.config.system.build.toplevel.drvPath)
  old=$(nix eval --raw "git+file://$(git rev-parse --show-toplevel)?dir=anywhere&rev=$(git rev-parse HEAD)#nixosConfigurations.$h.config.system.build.toplevel.drvPath")
  [ "$new" = "$old" ] || echo "changed: $h"
done
```

`git add` any new `.nix` file first: flakes cannot see untracked files, and the
resulting "file not found" error looks unrelated.

## 2. Validate before touching a host

Cheapest first; stop at the first failure.

```bash
nix build .#checks.x86_64-linux.fleet-invariants          # seconds, pure eval
nix build -L .#nixosConfigurations.<canary>.config.system.build.toplevel
nix flake check                                            # full gate; needs both builders
```

Pass `--accept-flake-config`, or the flake's substituters are ignored and
everything builds from source. If builds fail to offload, check the builders
(`nix store info --store ssh-ng://duck@s145`, same for `oracle-eu-arm1`, both
should say `Trusted: 1`). "Host key verification failed" there is a missing
`programs.ssh.knownHosts` entry in the Mac's config, because the nix-daemon
runs as root; do not fix it by SSHing manually.

Then take a baseline so regressions are attributable:
`.claude/skills/fleet-health/scripts/fleet-health.sh`.

## 3. Deploy in waves

Order comes from `lib/fleet.nix` (`nix eval --json .#fleet`), smallest blast
radius first:

1. `oracle-eu-micro2` - x86 canary
2. `oracle-eu-arm1` - arm canary (also the aarch64 builder and binary cache)
3. workers: `oracle-eu-micro1`, `oracle-in-micro1`, `oracle-in-micro2`, `oracle-in-arm1`, `rpi`, `nuc7i3`
4. `s145` - last, alone: control plane, x86 builder, and the only copy of the data

```bash
nix develop -c deploy .#oracle-eu-micro2
nix develop -c deploy --targets .#oracle-eu-micro1 .#oracle-in-micro1 .#oracle-in-micro2
```

Skip waves that the change cannot affect, but a single-host change to `s145`
still deserves a build first. For a change touching only one worker, deploy
just that worker.

deploy-rs succeeded only if it printed the activation *and* the confirmation.
An activation timeout, a failed magic-rollback check or an unreachable target
is a failed deploy even though the build finished; the host will have rolled
itself back. `rpi` legitimately takes minutes (Wi-Fi reassociation; its 900 s /
180 s timeouts are intentional).

After each wave:

```bash
.claude/skills/fleet-health/scripts/fleet-health.sh <hosts just deployed>
```

Check that the SYSTEM column shows the new generation, state is `running`, the
node is `Ready`, and that micros still carry the `tiny` taint (a re-registered
node loses it; restoring it is in the fleet-health skill). Let the canaries sit
a few minutes before continuing with shared-profile or input changes: k3s and
Tailscale problems show up after the restart, not during activation.

Stop the rollout on the first failure. Do not move on to another host while
one is broken.

## 4. Roll back

```bash
ssh duck@<host> 'sudo nixos-rebuild list-generations | tail'
ssh duck@<host> 'sudo nixos-rebuild switch --rollback'
```

Then re-check health. A host that will not boot needs its console (OCI console
connection, or physical access for `s145`/`nuc7i3`/`rpi`). Avoid
`nix-collect-garbage -d` soon after a risky deploy: it deletes the generations
you would roll back to.

## Flake input updates

```bash
nix flake update nixpkgs-unstable     # one input; `nix flake update` for all
git diff flake.lock
```

An input bump changes every closure, so run the full wave sequence and do not
batch the workers until both canaries are healthy. A kernel change needs a
reboot to take effect (the health script's REBOOT column shows `needed`);
rebooting is a separate action to confirm, and `s145` rebooting takes the
cluster API and all stateful apps down with it.

## Macs

`pro-darwin` and `air-darwin` are not deploy-rs nodes. Read
`hosts/<mac>/AGENTS.md` first; it overrides the general rules.

```bash
nix eval --raw .#darwinConfigurations.pro-darwin.system.drvPath   # eval
sudo darwin-rebuild build  --flake .#pro-darwin                    # dry run
sudo darwin-rebuild switch --flake .#pro-darwin                    # confirm first
```

`darwin-rebuild` only applies to the Mac it runs on, and needs sudo, so the
user typically runs the switch themselves (`! sudo darwin-rebuild switch ...`).

## CI path (unattended)

Both workflows are manual. They act on what is pushed to `main`, not on the
working tree.

```bash
gh workflow run nixos-ci.yml                                         # static + VM gates, per-arch release closures
gh workflow run nixos-reconcile.yml -f mode=check-only -f target=canary
gh run watch
```

`nixos-reconcile.yml` resolves the `main` SHA, builds both architectures,
verifies the artifacts, preflights over SSH and, in `deploy` mode, activates
canary -> workers -> control-plane with rollback. Targets: `all`, `x86`, `arm`,
`canary`, `workers`, `control-plane`, or one host. Always run `check-only`
first and read the result before proposing `-f mode=deploy`.

After editing the scripts behind it:

```bash
bash -n scripts/fleet-release scripts/fleet-reconcile
FLEET_RECONCILE_RETRY_BASE_SECONDS=0 FLEET_RECONCILE_RETRY_JITTER_SECONDS=0 bash tests/fleet-reconcile.sh
```

## Not for routine updates

`nixos-anywhere` reformats the target disk. It belongs to installs and
recovery only; see the fleet-add-host skill. If deploy-rs itself is the thing
being debugged, the `nixos-rebuild --target-host ... --elevate=sudo` fallback
is in `anywhere/MAINTENANCE.md`.
