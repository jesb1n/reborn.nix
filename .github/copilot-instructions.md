# Repository Copilot Instructions

Read `AGENTS.md` at the repo root first — it is the single rulebook (hard rules, host table, commands, Nix fleet, Kubernetes, secrets, IaC). For anything under `anywhere/hosts/pro-darwin/` or `anywhere/hosts/air-darwin/`, also read that host's `AGENTS.md`; it overrides the general rules. `.github/instructions/nixos.instructions.md` applies to `anywhere/**`.

Non-negotiables repeated here because they matter most:

- Do not commit, push, delete, deploy, apply, destroy, or run `nixos-anywhere` without explicit user confirmation.
- Config beats prose: `anywhere/flake.nix`, `anywhere/lib/fleet.nix`, `IaC/backend.tf`, `IaC/provider.tf` are authoritative.
- Never expose decrypted SOPS values, age private keys, OCI credentials, Terraform state or plans, or key files. Encrypted SOPS files and `age1…` public recipients may be tracked.
- `git add` new Nix files before evaluating; flakes ignore untracked files.
- Validate before proposing: `nix flake check` (from `anywhere/`), `make -C IaC fmt && tofu -chdir=IaC validate`, `kubectl kustomize anywhere/k8s/<app>`.
- Read `docs/ROADMAP.md` before non-trivial work; record outcomes in `docs/JOURNAL.md` and choices in `docs/DECISIONS.md` in the same change.
