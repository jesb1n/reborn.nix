# care

A single test instance of [CARE](https://github.com/ohcnetwork/care) for
trying out plugs, at `https://care.beijns.eu.org`. Modelled on
[rithviknishad/systems.nix `k8s/care`](https://github.com/rithviknishad/systems.nix/tree/main/k8s/care),
without TeleICU, ABDM or backups: there is no redundancy and no backup, so
treat the data as disposable.

| Component | What |
|---|---|
| `care-fe` | care_fe SPA (nginx), `REACT_CARE_API_URL` set at runtime |
| `care-backend` | Django API (gunicorn `:9000`) |
| `care-celery-worker`, `care-celery-beat` | Celery; beat runs migrations and syncs on start |
| `postgres`, `redis` | Postgres 17 on a `local-path` PVC; Redis without persistence |
| `versitygw` | S3 gateway for uploads (buckets `care-uploads`, `care-facility`) |
| `care-plugs-fe` | nginx serving the frontend plugs at `/mfe-plugs/<slug>/` |

Everything is pinned to `oracle-eu-arm1`: the PVCs are node-local, and the
`care-backend:local` / `care-fe:local` images exist only in that node's
containerd.

## Routing

One origin, path-routed by Traefik (`ingressroute.yaml`): `/api` → backend,
`/mfe-plugs` → frontend plugs, `/care-uploads` and `/care-facility` → VersityGW (presigned URLs), everything
else → the SPA. Public through the Cloudflare Tunnel: in the dashboard, the
tunnel's public hostname `care.beijns.eu.org` points at
`https://traefik.kube-system.svc.cluster.local:443` with Origin Server Name
`care.beijns.eu.org` (plain http would hit Traefik's global https redirect).
Uploads are capped at ~100 MB by Cloudflare.

## Deploy

From `anywhere/`, on a Mac with Docker running:

```bash
just care-images               # build backend, frontend, plugs (develop), import into oracle-eu-arm1
just deploy care               # secret, then the manifests
kubectl -n care get pods -w    # beat migrates first; the API 500s until then
```

Build other refs or forks:
`just care-images <be_ref> <fe_ref> <be_repo> <fe_repo>`, or one side with
`just care-backend-image my-branch me/care` / `just care-fe-image ...`
(then `kubectl -n care rollout restart deployment`).

First login needs a superuser:

```bash
kubectl -n care exec -it deploy/care-backend -- python manage.py createsuperuser
```

## Plugs

Two files list the plugs; adding one is an entry in each (or just one, for a
backend-only or frontend-only plug), then a rebuild.

**Backend** — `plugs.json`, upstream's `ADDITIONAL_PLUGS` format. Pin a commit,
and put the plug's settings in `configs`:

```json
{"name": "my_plug", "package_name": "git+https://github.com/me/my_plug.git",
 "version": "@<sha>", "configs": {"MY_SETTING": "value"}}
```

It is used twice: `just care-backend-image` passes it as a build arg (pip
installs the plugs) and kustomize turns it into the `care-plugs` ConfigMap, so
the runtime `ADDITIONAL_PLUGS` matches (Django adds the apps to
`INSTALLED_APPS` and mounts their URLs). Changing it rolls the backend pods.

**Frontend** — `fe-plugs.json`:

```json
{"slug": "my_plug_fe", "repo": "me/my_plug_fe", "ref": "<full sha>",
 "dir": ".", "components": ["Login"]}
```

- `just care-plugs-fe-image` builds every entry with
  `npm run build -- --base=/mfe-plugs/<slug>/` (`plugs-fe/build.Dockerfile`;
  `ref` must be a full SHA or a branch/tag, `dir` is the frontend's folder in
  the repo) into one nginx image, `care-plugs-fe`, served at
  `/mfe-plugs/<slug>/` on the CARE origin. Same origin, so no CORS or CSP
  changes.
- `components` are care_fe components the plug overrides. Their union becomes
  `REACT_MFE_REGISTERED_COMPONENTS`, which is **build time only**, so a new
  component means rebuilding care_fe (`just care-fe-image`).
- `just care-register-fe-plugs` creates or updates each plug's config in CARE
  (Admin → Apps; `meta.url` =
  `https://care.beijns.eu.org/mfe-plugs/<slug>/assets/remoteEntry.js`) and
  clears CARE's cached plug list. Configs added by hand are left alone; to
  disable a plug, delete its config in Admin → Apps.

Full cycle after editing either file:

```bash
just care-images             # backend, care_fe and plugs-fe, in parallel
just deploy care             # manifests (and the care-plugs ConfigMap)
just care-register-fe-plugs  # frontend plug configs
```

Installed now: `care_passkeys` + `care_passkeys_fe` (passkey sign-in;
`PASSKEY_RP_ID=care.beijns.eu.org` — passkeys are bound to that host, so
changing it invalidates every registered passkey).

## Demo data

Upstream's `load_fixtures` refuses to run without `DEBUG` and needs `faker`,
which the production image lacks. On this throwaway instance:

```bash
kubectl -n care exec deploy/care-backend -- pip install -q Faker
kubectl -n care exec deploy/care-backend -- env DJANGO_DEBUG=true python manage.py load_fixtures
```

It creates demo users with the public password `Ohcn@123` and a superuser
`admin`/`admin`; lock or change the latter straight away
(`python manage.py changepassword admin`), since the site is public.

## Secret

`care-secret.yaml` (sops, `pro_darwin` + `mark`): Postgres credentials,
`DATABASE_URL`, `DJANGO_SECRET_KEY`, VersityGW root credentials. Edit with
`sops k8s/care/care-secret.yaml`; `just deploy care` restarts the Deployments
when it changes.

## Remove

```bash
kubectl delete ns care   # deletes the PVCs, so the database and uploads
```
