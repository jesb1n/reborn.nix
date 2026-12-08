# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

@AGENTS.md

`AGENTS.md` (imported above) is the complete rulebook: hard rules, host table, commands, fleet/k8s/IaC facts. The host files `anywhere/hosts/pro-darwin/AGENTS.md` and `anywhere/hosts/air-darwin/AGENTS.md` override it for those hosts.

## Claude Code specifics

- A `PostToolUse` hook (`.claude/hooks/nix-check.sh`) runs after every Edit/Write of a `.nix` file: it parses the file, and for `hosts/{pro,air}-darwin/*.nix` or `flake.nix` also evaluates the affected Mac(s). A failure is fed back to you; the usual cause is a new file that is not `git add`-ed yet.
- Project skills in `.claude/skills/` hold the step-by-step procedures; load the matching one instead of improvising: `fleet-deploy` (validate, canary waves, rollback, Macs), `fleet-health` (read-only snapshot via `.claude/skills/fleet-health/scripts/fleet-health.sh`, triage), `fleet-add-host` (add/reinstall/remove a host, `nixos-anywhere`), `k8s-app` (cluster app changes with `just`), `sops-secrets` (edit/inspect/re-key without printing plaintext), `oci-iac` (OpenTofu plan/apply, auth, R2 state).
- `.claude/settings.json` pre-allows a few read-only `brew`, `defaults read`, `scutil`, `darwin-version`, `nix-store -q` and `git merge-base` commands.
- Evaluating the flake from a Mac prints "ignoring untrusted flake configuration setting" unless `--accept-flake-config` is passed (hosts set it in `profiles/base.nix`; CI uses `NIX_CONFIG`).
