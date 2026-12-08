# Vaultwarden

> **Parked — not deployed.** Waiting for a storage design: the cluster has
> only node-local `local-path` storage and the old pin target `s145` is retired
> (2026-12-08). The data was salvaged off-cluster. Choose a node and backup
> story, update the `nodeSelector`, add a `kustomization.yaml` (there is none yet), then
> `just deploy vaultwarden`. The rest of this file is the pre-retirement
> description.

## What This Creates

- `Namespace`: `vaultwarden`
- `PersistentVolumeClaim`: `vaultwarden-data`, mounted at `/data`
- `Deployment`: one Vaultwarden pod (`vaultwarden/server:1.37.1`), pinned to `s145`
- `Service`: internal HTTP service for Traefik
- `Middleware`: `security-headers`, same-namespace
- `IngressRoute`: public HTTPS route at `v1.beijns.eu.org`, referencing that same-namespace Middleware

This uses Vaultwarden's default SQLite database, so keep `replicas: 1`.

## Validate and deploy (once un-parked)

```bash
kubectl apply --dry-run=client -f anywhere/k8s/vaultwarden/
just deploy vaultwarden          # from anywhere/; needs a kustomization.yaml
kubectl -n vaultwarden rollout status deploy/vaultwarden
```

Open:

```text
https://v1.beijns.eu.org
```

If you still need to create the first account, temporarily open signups:

```bash
kubectl -n vaultwarden set env deploy/vaultwarden SIGNUPS_ALLOWED=true
```

After creating the account, close signups again:

```bash
kubectl -n vaultwarden set env deploy/vaultwarden SIGNUPS_ALLOWED=false
```

## Optional Admin Token

The Deployment looks for an optional secret named `vaultwarden-secrets` with key
`admin-token`. If you want the `/admin` panel, create that before or after apply:

Generate the hash, then enter it through a silent prompt so it does not appear
in shell history or the process arguments:

```bash
docker run --rm -it vaultwarden/server:1.37.1 /vaultwarden hash
read -rsp 'Vaultwarden admin hash: ' ADMIN_TOKEN; echo
printf '%s' "$ADMIN_TOKEN" | kubectl -n vaultwarden create secret generic vaultwarden-secrets \
  --from-file=admin-token=/dev/stdin
unset ADMIN_TOKEN
kubectl -n vaultwarden rollout restart deploy/vaultwarden
```

The Secret is intentionally not in this directory. Back up the
admin hash in a password manager; never commit it or place it in command-line
arguments.

## Backups

Everything important lives in the `vaultwarden-data` PVC. Back it up off the
pinned node regularly; losing that PVC means losing the Vaultwarden database and attachments.
