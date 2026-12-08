---
name: sops-secrets
description: Work with SOPS + age secrets in this repo without leaking them - host secrets under anywhere/secrets, Kubernetes Secret manifests under anywhere/k8s, and the IaC tfvars and env files. Use whenever the user wants to add, change, rotate, read or check a secret, token, password, API key or credential; create a Kubernetes secret for an app; add or remove an age recipient or host key; fix "no matching creation rule", "failed to decrypt", "MAC mismatch" or a failing sops pre-commit hook; or edit anything matched by a .sops.yaml - even if they only say "set the env var for X" and X is sensitive.
---

# SOPS secrets

Two rules shape everything below:

- **Plaintext never reaches the transcript or the repo.** Tool output is
  logged and sent to the model provider, so `sops -d <file>` to stdout leaks
  the secret even if nothing is committed. Decrypt only into a pipe, a
  process environment, or `/dev/null`. Ask the user to type secret values
  themselves rather than pasting them into the chat.
- **Encrypted files are byte-exact.** The MAC covers the content, so no
  formatter, `sed`, or hand edit may touch one. Change them only through
  `sops`.

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"
```

Committing a re-encrypted file and re-keying (`updatekeys`) both need the
user's confirmation.

## Which file, which recipients

| Kind | Path | Recipients | Rule file |
|---|---|---|---|
| Host secret | `anywhere/secrets/<host>/secrets.yaml` | `pro_darwin`, `mark`, that host | `anywhere/.sops.yaml` |
| Shared fleet secret | `anywhere/secrets/{k3s,tailscale}/secrets.yaml` | `pro_darwin`, `mark`, every host | `anywhere/.sops.yaml` |
| Server-only secret | `anywhere/secrets/k3s-servers/secrets.yaml` (Traefik's Cloudflare token) | `pro_darwin`, `mark`, the k3s servers | `anywhere/.sops.yaml` |
| Kubernetes Secret | `anywhere/k8s/<app>/*secret.yaml` | `pro_darwin`, `mark` | `anywhere/.sops.yaml`, one rule per file |
| IaC | `IaC/<env>.tfvars`, `IaC/secrets/<env>.env` | `mark`, `pro_darwin` | `IaC/.sops.yaml` |

sops matches `path_regex` against the path relative to the `.sops.yaml` it
finds by walking up from the file, so run sops from `anywhere/` or `IaC/` with
relative paths and the rule lookup behaves as written.

## Inspect without revealing

```bash
sops -d secrets/k3s/secrets.yaml > /dev/null && echo decrypts          # can this machine read it?
sops -d --output-type json secrets/<host>/secrets.yaml | jq 'keys'      # key names only
sops -d --output-type json k8s/<app>/secret.yaml | jq '.stringData | keys'
sops filestatus secrets/<host>/secrets.yaml                             # {"encrypted":true}
grep -c 'recipient:' secrets/k3s/secrets.yaml                           # how many recipients
```

## Edit a value

Interactive editing is the safe path, and the user should run it, since the
editor shows plaintext and needs a terminal:

```
! cd anywhere && sops secrets/<host>/secrets.yaml
! make -C IaC ENV=beijns edit
```

For a non-interactive change, feed the value from a file or a command, never
as a literal on the command line (that lands in the transcript, shell history
and process listings). The value must be JSON-encoded, hence `jq -Rs`:

```bash
jq -Rs 'rtrimstr("\n")' < /path/to/value-file \
  | sops set --value-stdin secrets/<host>/secrets.yaml '["some-key"]'
```

## Add a Kubernetes Secret for an app

1. Add a rule to `anywhere/.sops.yaml`, copying an existing k8s entry. Each
   secret file needs its own rule with
   `encrypted_regex: "^(data|stringData)$"`, so that metadata stays readable
   and kustomize/kubectl tooling can still parse the manifest. Without a matching rule sops falls
   through and refuses, or worse, encrypts the whole document.
2. Name the file so it ends in `secret.yaml`; the pre-commit guard and its
   formatter exclusions key on that.
3. Create it encrypted from the start. Either the user runs
   `! cd anywhere && sops k8s/<app>/secret.yaml` and fills in a manifest with
   `stringData`, or generate it without plaintext touching disk:
   ```bash
   cd anywhere
   kubectl create secret generic <name> -n <ns> --dry-run=client -o yaml \
       --from-file=KEY=/path/to/value-file \
     | sops -e --filename-override k8s/<app>/secret.yaml --input-type yaml --output-type yaml /dev/stdin \
     > k8s/<app>/secret.yaml
   ```
   For values that are just random (JWT secrets, encryption keys), generate
   them in the pipeline: `--from-literal=KEY="$(openssl rand -hex 32)"` inside
   a command substitution never prints.
4. Check the result: `head -12 k8s/<app>/secret.yaml` should show readable
   `metadata` and `ENC[...]` values, and
   `grep -c recipient k8s/<app>/secret.yaml` should be 2.
5. Do **not** list it in the app's `kustomization.yaml`. Nothing in the
   cluster can decrypt it; `just deploy <app>` (from `anywhere/`) decrypts
   every `k8s/<app>/*secret.yaml` on the Mac straight into
   `kubectl apply -f -` before applying the kustomization. Applying it is a
   cluster change and needs confirmation.

## Add a host secret

Add the key with `sops` as above, then declare it in
`anywhere/hosts/<host>/sops.nix` under `sops.secrets` and reference
`config.sops.secrets."<name>".path` from the consuming module.

Profiles gate services on `builtins.pathExists` for the secrets file. Creating
the first `secrets/<host>/secrets.yaml` therefore turns services on at the
next deploy, and a missing file turns them off without an eval error. `git add`
a new secrets file, or the flake will not see it and the gate stays off.

## Recipients and re-keying

After any change to a `.sops.yaml` (new host, new key, removed recipient),
existing files keep their old recipients until re-keyed:

```bash
cd anywhere
git grep -l '^sops:' -- secrets k8s | while read -r f; do sops updatekeys -y "$f"; done
git diff --stat
```

Scope it to the files whose rule changed when you can. A host's public
recipient comes from its key at `/var/lib/sops-nix/key.txt`
(`ssh duck@<host> 'sudo cat /var/lib/sops-nix/key.txt' | age-keygen -y`
prints only the `age1...` public half; `age-keygen` is in `nix develop`).
New hosts must be added to the shared `k3s` and `tailscale` rules too, or they
cannot join.

Removing a recipient does not un-leak anything: whoever held that key could
read every previous version in Git history. Rotation means changing the secret
values themselves at their source (Tailscale auth key, k3s token, API tokens)
and then re-encrypting. `master` is already retired; do not re-add it. The
tracked `anywhere/secrets/*/key.txt` files are legacy and not a pattern to
copy.

## Troubleshooting

| Error | Cause |
|---|---|
| `no matching creation rules found` | Path does not match a `path_regex`; wrong working directory, or the rule is missing |
| `failed to get the data key` / `no identity matched` | `SOPS_AGE_KEY_FILE` unset, or this machine's key is not a recipient of that file |
| `MAC mismatch` | The file was edited outside sops (formatter, merge, manual edit). Restore it from Git; do not use `--ignore-mac` to paper over it |
| `kubectl apply -k` fails on a `sops:` field / `ENC[...]` values in a live Secret | The secret file was listed in `kustomization.yaml`; remove it there and let `just deploy` apply it decrypted |
| Host activation: secret not found | Not declared in `sops.nix`, host key not a recipient, or `updatekeys` was not run |
| pre-commit `sops-encrypted` fails | A file matching the secret patterns has no `sops:` metadata, meaning it is plaintext. Do not commit; encrypt it |

Before any commit that touches secrets: `pre-commit run --all-files` (gitleaks,
the SOPS-encryption guard and the AGE-key guard).
