# pro-darwin — Agent Instructions

Rules for `pro-darwin` (Jesbin's Apple Silicon MacBook Pro). Read before editing `darwin-configuration.nix` or `home.nix`. These override the repo-level `AGENTS.md`.

## Host facts

| Field | Value |
|---|---|
| Hostname / system | `pro-darwin`, `aarch64-darwin`, macOS Sonoma+ |
| User / home | `jesbin` / `/Users/jesbin` (`home.homeDirectory` **must** use `lib.mkForce`, or home-manager's `null` default fights it) |
| Timezone | `Asia/Calcutta` — macOS validates against the old name; `Asia/Kolkata` fails |
| Nix | Determinate Nix via `determinate.darwinModules.default` |
| State | `system.stateVersion = 7`, `system.primaryUser = "jesbin"` (required by modern nix-darwin options) |
| Repo | `/Users/jesbin/Projects/reborn.nix/` (remote `github.com/jesb1n/reborn.nix`). `~/Documents/oracle-cloud-free-tier/` and iCloud copies are deprecated — never commit from them |
| Deploy | from `anywhere/`: `nix flake check`, optional `sudo darwin-rebuild build --flake .#pro-darwin`, then `sudo darwin-rebuild switch --flake .#pro-darwin`. New Nix files must be `git add`-ed first |

## Stack

nix-darwin + home-manager (as a nix-darwin module) + Homebrew managed by nix-darwin/nix-homebrew (taps pinned as flake inputs) + nix-index-database (`,` and command-not-found). `targets.darwin.copyApps` copies Nix `.app` bundles to `~/Applications/Home Manager Apps` so Spotlight indexes them — never re-add mac-app-util or enable `linkApps` (they conflict). sops-nix (`darwinModules.sops`) is wired but inactive until `secrets/pro-darwin/secrets.yaml` exists and the age key is at `~/.config/sops/age/keys.txt`. `documentation.*` is disabled to speed up rebuilds.

## Determinate Nix

- The module forces `nix.enable = false`. Never set `nix.*` (`nix.settings`, `nix.gc`, `nix.optimise` all assert `nix.enable`).
- Custom settings go in `determinateNix.customSettings` → `/etc/nix/nix.custom.conf` (never hand-edit). Don't duplicate what Determinate's `/etc/nix/nix.conf` already sets (e.g. its substituter). `trusted-users = [ "root" "jesbin" ]` lives there.
- GC: `determinateNix.determinateNixd.garbageCollector.strategy = "automatic"` (writes `/etc/determinate/config.json`).
- Remote builders stay in `environment.etc."nix/machines"` (mirrored by `tests/fleet-invariants.nix`); `determinateNix.buildMachines` is unused here.

## Homebrew — danger zone

- `onActivation.cleanup = "none"` **must stay**. `"zap"` uninstalls every brew package not in the Brewfile and once wiped the whole shell environment. Never change without explicit confirmation.
- `onActivation.autoUpdate = false`; `greedyCasks = true`. Rebuilds never upgrade; run the `brewup` alias (`HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade --greedy`) occasionally.
- `mutableTaps = false`: taps are read-only store paths from flake inputs `homebrew-core` / `homebrew-cask`. **Never run `brew update`, `sudo brew`, or `brew tap`.** Refresh taps with `nix flake update homebrew-core homebrew-cask`. A new tap needs all three: a `flake = false` input, a `nix-homebrew.taps` entry, and a `homebrew.taps` entry (none are declared today; NetBird was removed 2026-10-29).
- First nix-homebrew migration of an existing `/opt/homebrew` fails with "Library/Taps is in the way" — done once on 2026-10-13; the old copy sits at `Library/Taps.before-nix-homebrew`.

## Activation scripts — only three slots run

nix-darwin ≥ 26.05 executes only `system.activationScripts.{preActivation,extraActivation,postActivation}.text`. Any other name (`installGkePlugin`, `setBrowser`, …) is silently ignored; `preUserActivation`/`postUserActivation` are gone and assert. Put all custom shell in `postActivation.text` — pro-darwin's single block holds the fleet builder key copy and the `install_gcloud_component` calls. Activation runs as root, so a bare `defaults write` there hits root's domain; use `system.defaults.CustomUserPreferences` for non-sandboxed apps. Verify a change runs with `grep -c '<marker>' /run/current-system/activate`.

## Home-manager

- `programs.git.settings` (not the renamed `extraConfig`). Identity is set there; `~/.config/git/config` is a read-only store symlink, so `git config --global` fails.
- `programs.zsh.initContent` (not the deprecated `initExtra`). Aliases: `gs`, `gd`, `gl`, `k`, `kx`, `brewup`, `masup`. Functions: `gx` (fzf, permanently switch gcloud project), `tgx` (session-only via `CLOUDSDK_CORE_PROJECT`). Keep new ones in the same section.
- Unfree allowlist (`nixpkgs.config.allowUnfreePredicate`): `slack`, `1password-cli`, `claude-code`. Extend the list; never set `allowUnfree = true`. (`vscode` left the list when it moved to a cask.)
- pre-commit: `init.templateDir = ~/.git-template`; `home.activation.preCommitTemplate` installs the hook as a **real file** calling `/etc/profiles/per-user/jesbin/bin/pre-commit`. Don't convert it to `home.file` or a store path — git copies template files into each repo and symlinks would dangle after GC. Repos without `.pre-commit-config.yaml` are skipped; existing repos need `git init` or `pre-commit install` once.
- iTerm2 dynamic profile (Dracula, JetBrainsMonoNerdFont) in `programs.iterm2.dynamicProfiles`; the font comes from `fonts.packages = [ pkgs.nerd-fonts.jetbrains-mono ]`.
- SSH uses the 1Password agent (`programs.ssh.settings."*".IdentityAgent`; enable in 1Password → Developer). `~/.ssh/config` is Home Manager-managed. The nix-daemon's builder offload uses `/etc/nix/fleet-builder-key` as root and is unaffected.

## Package placement — prefer Nix; Homebrew only when it has to be

**Must stay Homebrew** (cannot work as Nix packages):

| Cask | Reason |
|---|---|
| `1password`, `warp`, `spotify` | Self-updating apps; the nixpkgs builds lag and cannot update (1Password refuses data newer than itself; Spotify's dmg comes from web.archive.org at ~70 KB/s) |
| `cloudflare-warp`, `tailscale-app` | Need macOS Network Extension entitlements. Tailscale installs its own CLI at `/usr/local/bin/tailscale` — never add nixpkgs `tailscale` (daemon/CLI version drift) |
| `anydesk`, `handy`, `loom` | Need preserved signing and Accessibility / Screen Recording / Microphone / Input Monitoring permissions granted by hand |
| `discord`, `microsoft-teams` | Nix builds were rejected by Gatekeeper |
| `visual-studio-code` | nixpkgs `vscode` has recurring build failures (ripgrep path inside the upstream zip) |
| `vlc`, `libreoffice`, `transmission`, `vagrant` | Not built for `aarch64-darwin` in nixpkgs (transmission builds only the daemon). Vagrant serves `~/Projects/rancher-fleet/vm`; its `vagrant-qemu` plugin is per-user mutable state in `~/.vagrant.d` |
| `qemu` (formula) | Kept so `vagrant-qemu` finds firmware at `$(brew --prefix)/share/qemu`. Never also add nixpkgs `qemu` (two `qemu-system-aarch64` on PATH; air-darwin uses the Nix one and has no vagrant) |
| `arc`, `maccy`, `docker-desktop`, `whatsapp`, `chatgpt`, `claude`, `github-copilot-app`, `hermes-desktop`, `lens`, `aside`, `zen`, `vorssaint` | Not in nixpkgs (or removed, or need system extensions). `docker-desktop` was renamed from `docker`; `claude` is the desktop app, distinct from the `claude-code` CLI |

**Mac App Store** (`masApps`): `WireGuard` 1451685025 (replaced `wireguard-tools` — don't re-add it), `Bitwarden` 1352778147 (nixpkgs build uses an EOL electron). `masup` upgrades them.

**Nix** (`home.packages`): CLI `fd`, `ripgrep`, `yq-go`, `tree`, `gh`, `pre-commit`, `kubectl`, `kubectx`, `kubernetes-helm`, `cloudflared`, `cf`, `k9s`, `google-cloud-sdk`, `opentofu`, `awscli2`, `oci-cli`, `sops`, `ffmpeg`, `k6`, `mas`; GUI `firefox`, `iterm2`, `slack`; agents `opencode`, `claude-code`. Never reinstall any of these with Homebrew or `npm install -g` — `/opt/homebrew/bin` and `~/.local/bin` come first on PATH and would shadow the Nix binary. Never add `nodejs` (Hermes's bundled `~/.local/bin/node` shadows it).

**Blocked gcloud components** (`gke-gcloud-auth-plugin`, `cloud-run-proxy`): `gcloud components install` is refused by both the Nix and the Homebrew SDK. The `install_gcloud_component <name> <url>` helper in `postActivation.text` downloads Google's tarball to `/usr/local/bin/<name>` (idempotent). To update a URL, read `https://dl.google.com/dl/cloudsdk/channels/rapid/components-2.json` → `<component>-darwin-arm` → `data.source`. Add further components as more calls in the same block.

## Not managed by Nix (and why)

- **Default browser:** set by hand in System Settings. `defaultbrowser` activation and PlistBuddy edits of `com.apple.launchservices.secure.plist` both broke things — don't reintroduce.
- **Maccy prefs:** sandboxed (`~/Library/Containers/org.p0deje.Maccy/`); `CustomUserPreferences` aborts activation and root `defaults write` hits the wrong domain. Set once from a terminal: `defaults write org.p0deje.Maccy clipboardCheckInterval -float 0.1`.
- **Claude Code MCP servers** (`~/.claude.json`): `github` → `/etc/profiles/per-user/jesbin/bin/github-mcp` (home.nix wrapper; reads a fine-grained PAT via `op read op://Private/GitHub MCP/token`, override `GITHUB_MCP_OP_REF`; needs 1Password CLI integration enabled); `kubernetes` → Homebrew `kubernetes-mcp-server` with `~/.config/kubernetes-mcp-server/config.toml` pinning `kubeconfig = ~/.kube/homelab.yaml`, `read_only = true` — it must never fall back to `~/.kube/config` (GKE work contexts).

## Networking

`networking.hostName`/`computerName`/`localHostName` = `pro-darwin`; application firewall on with stealth mode. Touch ID sudo (`security.pam.services.sudo_local.touchIdAuth` + `reattach` for tmux) works only with the lid open and needs a logout after first enabling.

## Files

`darwin-configuration.nix` (system: Homebrew, defaults, activation, system packages), `home.nix` (user: shell, git, tools, iTerm2, Nix packages), this file.
