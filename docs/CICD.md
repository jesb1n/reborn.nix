# CI/CD

OpenTofu remains deliberately manual. There is no NixOS CI: fleet changes are
rolled out with deploy-rs from an operator Mac, and Kubernetes apps are applied
from a Mac with `just deploy <app>` (nothing in the cluster watches Git). The
GitHub Actions release/reconcile pipeline was removed on 2026-12-08.

## Workflows

| Workflow | Trigger | Behavior |
| --- | --- | --- |
| .github/workflows/apply.yml | workflow_dispatch | OpenTofu init, validate, plan, and apply |
| .github/workflows/destroy.yml | workflow_dispatch | OpenTofu init and destroy |
| .github/workflows/nix-cache-keys.yml | pull request and main push (cache inventory paths), daily 04:17 UTC, manual | Validate cache trust and alert for manual key review |

OpenTofu apply/destroy are state-changing and require deliberate invocation.
The cache-monitor job is read-only with respect to the fleet.

## OpenTofu

State lives in Cloudflare R2 (bucket `tofu-backend`, `IaC/backend.tf`) with
native `use_lockfile` locking. The workflows write the backend credentials from
repository secrets:

| Secret | Purpose |
| --- | --- |
| AWS_ACCESS_KEY_ID | R2 S3 access key |
| AWS_SECRET_ACCESS_KEY | R2 S3 secret key |

The checked-in workflows do not provide OCI SecurityToken auth or SOPS
decryption of the environment tfvars, so the local multi-environment Makefile
remains the authoritative operator path:

~~~text
make -C IaC ENV=beijns check-auth
make -C IaC ENV=beijns init
make -C IaC ENV=beijns plan
make -C IaC ENV=beijns deploy
~~~

Do not change the backend or add long-lived cloud keys just to make Actions
initialization succeed.

## Cache Key Monitoring

anywhere/lib/binary-caches.nix is the single reviewed cache trust inventory.
The workflow validates HTTPS URLs, unique names/URLs/keys, approved scopes, and
the baseline cache. Scheduled and manual runs also fetch each allowlisted
`nix-cache-info` endpoint with TLS verification, bounded size/time, and no
redirects, and require the standard `/nix/store` store directory.

The Nix binary-cache protocol does not portably publish cache signing keys in
`nix-cache-info`, so automatic key discovery and rotation PR creation are
disabled. The scheduled workflow emits a manual-review alert and records only
the committed public-key fingerprints and endpoint reachability. It never
changes trust policy, writes secrets, merges, or deploys.

For rotation, verify the replacement key through an independent official
channel such as the upstream project's signed announcement, repository, or
Cachix cache settings. Update only `anywhere/lib/binary-caches.nix` (and the
literal copy in `flake.nix` `nixConfig`), run `nix flake check`, and merge
through normal human review. If no corroboration exists, keep the old key
pinned; remove or temporarily stop using the affected cache through
a separate reviewed change and allow source builds rather than accepting an
unauthenticated replacement key.

## Scope And Safety

The workflows do not touch the NixOS fleet, the Macs, the k3s cluster,
nixos-anywhere, lock updates, commits, pushes, credential bootstrap, GitHub
settings, or Tailscale policy. Those actions require separate explicit
approval.
