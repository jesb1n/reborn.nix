# Vaultwarden

Password manager at `https://v1.beijns.eu.org`, **tailnet-only**: the name
resolves to `oracle-in-arm1`'s Tailscale IP, Traefik terminates TLS with a
Let's Encrypt certificate (DNS-01). One pod, SQLite, data on a `local-path`
volume on `oracle-in-arm1` (`nodeSelector`), so keep `replicas: 1`.

| File | What |
|---|---|
| `deployment.yaml` | Vaultwarden plus two backup sidecars |
| `configmap.yaml` | Backup settings shared by the sidecars and the verify job |
| `verify-cronjob.yaml` | Restores the newest backup every 6 h and checks it |
| `vaultwarden-backup-secret.yaml` | sops: `rclone.conf` (R2 remote) and `zip-password`; applied by `just deploy`, not in the kustomization |
| `pvc.yaml`, `service.yaml`, `ingressroute.yaml`, `security-headers.yaml` | Storage and routing |

```bash
just deploy vaultwarden          # from anywhere/
kubectl -n vaultwarden rollout status deploy/vaultwarden
```

Signups are open (`SIGNUPS_ALLOWED: "true"` in `deployment.yaml`) only while
this instance is being tested; set it to `"false"` before the real data is
imported.

## Backups

[`ttionya/vaultwarden-backup`](https://github.com/ttionya/vaultwarden-backup)
takes an online SQLite backup (`sqlite3 .backup`) plus `attachments/`,
`sends/`, the RSA keys and `config.json`, packs them into a 7z archive
encrypted with `zip-password`, and uploads it with rclone to the R2 bucket
`vaultwarden-backup`:

| Folder | Schedule (IST) | Kept |
|---|---|---|
| `3h/` | every 3 hours | 1 day (~8 archives) |
| `daily/` | 03:30 | 14 days |

`vaultwarden-backup-verify` runs every 6 hours: the newest `3h/` archive must be
under 4 hours old (`daily/` under 26 hours), and it must decrypt and contain a
database that passes `PRAGMA integrity_check` and the RSA keys. A failure
raises `KubeJobFailed`.

**The archive password is the only way to open the backups.** It lives in
`vaultwarden-backup-secret.yaml` (encrypted to `pro_darwin` and `mark`); keep a
copy outside Vaultwarden too (1Password).

Run a backup or a check now:

```bash
kubectl -n vaultwarden exec deploy/vaultwarden -c backup-3h -- bash /app/backup.sh
kubectl -n vaultwarden create job --from=cronjob/vaultwarden-backup-verify verify-now
kubectl -n vaultwarden logs job/verify-now
```

## Restore

Scale down, put the archive's contents into the volume, scale up:

```bash
kubectl -n vaultwarden scale deploy/vaultwarden --replicas=0
# On oracle-in-arm1, as root, with the archive downloaded from R2:
#   7z x -p'<zip-password>' backup.<date>.7z
#   db.*.sqlite3 -> db.sqlite3; untar rsakey.*.tar, attachments.*.tar and
#   sends.*.tar; config.*.json -> config.json; all owned 1000:1000 in the
#   volume. Or use the image's own `restore` command (see its README).
kubectl -n vaultwarden scale deploy/vaultwarden --replicas=1
```

## Importing the old data

The s145 data is in `/Users/duck/s145-salvage/` on air-darwin. Once this
instance and its backups are verified: scale to 0, copy `db.sqlite3`,
`rsa_key*`, `attachments/`, `sends/` and `config.json` into the volume, set
`SIGNUPS_ALLOWED` to `"false"`, deploy, then trigger a backup and a verify run.

## Optional admin token

The Deployment looks for an optional secret `vaultwarden-secrets` with key
`admin-token` (an argon2 hash). To enable `/admin`, generate the hash and enter
it through a silent prompt so it stays out of shell history and process
arguments:

```bash
docker run --rm -it vaultwarden/server:1.37.5 /vaultwarden hash
read -rsp 'Vaultwarden admin hash: ' ADMIN_TOKEN; echo
printf '%s' "$ADMIN_TOKEN" | kubectl -n vaultwarden create secret generic vaultwarden-secrets \
  --from-file=admin-token=/dev/stdin
unset ADMIN_TOKEN
kubectl -n vaultwarden rollout restart deploy/vaultwarden
```
