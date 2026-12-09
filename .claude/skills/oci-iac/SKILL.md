---
name: oci-iac
description: Plan and apply OpenTofu changes to the Oracle Cloud infrastructure in IaC/ (VCNs, subnets, security lists, IPv6, ARM and micro instances) for the beijns (Mumbai), beijnseu (Frankfurt) and beijnsuk (London) environments. Use whenever the user wants to change, add, resize, re-provision, import or inspect anything in OCI; open or close a port or firewall rule; run tofu or terraform plan/apply/init/state; edit tfvars; deal with state, locks or the R2 backend; or debug an OCI auth or session error - even if they say "terraform" or just "open port 443 on the Oracle boxes".
---

# OCI infrastructure (OpenTofu)

Run from the repo root and go through the Makefile. It decrypts
`<env>.tfvars` and `secrets/<env>.env` in memory with `sops exec-file`, selects
the per-env state key, and picks the right OCI profile; a bare `tofu plan`
has none of that, and a plaintext tfvars file must never exist.

| ENV | Region | State key |
|---|---|---|
| `beijns` (default) | Mumbai, the `oracle-in-*` hosts | `beijns.tfstate` |
| `beijnseu` | Frankfurt, the `oracle-eu-*` hosts | `beijnseu.tfstate` |
| `beijnsuk` | London (separate tenancy, VCN `10.20.0.0/16`) | `beijnsuk.tfstate` |

The same `.tf` files serve all three, so most changes need a plan and an apply per
environment. Always pass `ENV=` explicitly; the default silently targets
Mumbai.

Boundary: OCI resources belong here; what runs on the instances (services,
k3s, firewall inside the host) is NixOS config under `anywhere/`.

## Loop

```bash
make -C IaC fmt && tofu -chdir=IaC validate          # static; no credentials needed
make -C IaC ENV=beijnseu check-auth                   # see "Auth" below
make -C IaC ENV=beijnseu init                         # required when switching ENV: one .terraform dir, one state key per env
make -C IaC ENV=beijnseu plan
```

`init` uses `-reconfigure` and repoints the backend, so re-run it every time
`ENV` changes. Planning one env while initialized for the other compares
against the wrong state and proposes to recreate everything.

Read the plan before proposing an apply and summarize it for the user:
counts of add/change/destroy, and by name anything that is destroyed or
replaced (`-/+`, "must be replaced", "forces replacement").

- An instance replacement destroys its boot volume and the NixOS install on
  it; that host then needs a full `nixos-anywhere` reinstall. Treat any
  `oci_core_instance` replace as a stop sign and find the attribute that
  forces it.
- Security list and route changes apply in place but take effect
  immediately; a wrong rule can cut SSH and Tailscale to the region.
- An empty plan after an edit usually means the wrong `ENV`, or a change
  hidden by `ignore_changes` (`availability_domain`,
  `metadata["user_data"]`).

Apply only after the user confirms that specific plan:

```bash
make -C IaC ENV=beijnseu deploy                       # tofu apply; prompts for "yes"
make -C IaC ENV=beijnseu TARGET=oci_core_vcn.vcn deploy
```

The apply prompt is interactive, so the user usually runs it themselves
(`! make -C IaC ENV=beijnseu deploy`). Afterwards run `plan` again; it should
be empty. Then verify from the outside: the fleet-health snapshot for the
affected hosts, and for network changes an actual connection test
(`ssh duck@<host> true`, not just `tailscale ping`).

## Auth

OCI uses `SecurityToken` sessions that last about an hour. `check-auth`
re-authenticates through a browser login on `localhost:8181`, which means:

- it needs the user at the browser; tell them it is coming,
- only one `oci session authenticate` can run at a time, so do the two envs
  one after the other, never in parallel,
- a `401 NotAuthenticated` in the middle of a long plan is just expiry: run
  `check-auth` and retry.

## State (Cloudflare R2)

State is in the R2 bucket `tofu-backend` with lockfile locking; the key pair
comes from `IaC/secrets/<env>.env`. No Tailscale is needed to reach it.

- `tls: handshake failure` against R2 is transient. Retry, or prefix the make
  command with `GODEBUG=tlsmlkem=0,tls13kyber=0`.
- A stale lock after an interrupted run: confirm no other run is active, then
  `tofu force-unlock <id>` inside the same `sops exec-file` wrapper the
  Makefile uses. Ask first.
- `*.tfstate*` and `*.tfplan` hold secrets in plaintext. Local leftovers in
  `IaC/` are git-ignored; do not read, print, or commit them. Inspect state
  with `tofu state list` / `tofu state show <addr>` through the wrapper, and
  be aware `state show` can print sensitive attributes.
- For `tofu state`, `import` or `taint`, reuse the Makefile's wrapper rather
  than exporting credentials into the shell:
  ```bash
  cd IaC && export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt" && \
  env $(sops -d secrets/beijnseu.env) sops exec-file beijnseu.tfvars \
    'tofu state list'
  ```
  `state` subcommands take no variable flags; `import` needs
  `-var-file={} -var="config_file_profile=<env>"` as in the Makefile.

## Variables and secrets

`make -C IaC ENV=<env> edit` opens the tfvars and then the env file in an
editor through sops; the user should run it. Never let a formatter touch
those files: `make fmt` only formats `*.tf` for that reason, and a recursive
`tofu fmt` would corrupt the encrypted tfvars. Adding a variable means
`variables.tf`, both tfvars files, and `terraform.tfvars.example`.

## Known traps

- **IPv6 on a VCN is two passes.** `TARGET=oci_core_vcn.vcn deploy` first,
  then a normal `deploy`. The provider leaves `ipv6cidr_blocks` unknown at
  plan time, and a single pass aborts with "inconsistent final plan".
- **Never set `create_vnic_details.assign_ipv6ip`.** It is ForceNew and
  replaces the instance. IPv6 addresses are attached with `oci_core_ipv6` on
  the existing VNIC (`ipv6.tf`).
- **Keep UDP on the Tailscale port out of the IPv6 egress rules**
  (`tailscale_ipv6_underlay = false`). The Jio <-> OCI IPv6 path drops
  full-size WireGuard packets: SSH over the tailnet hangs while
  `tailscale ping` still succeeds. Do not simplify it into one `::/0` rule.
- **Micro cloud-init is one-shot.** Changing `user_data` does nothing to a
  running instance; re-provisioning means `taint` + apply, which is a
  replacement.
- **CI.** `apply.yml` and `destroy.yml` are manual workflows. `destroy.yml`
  tears down an environment; never trigger it without an explicit request.
