---
name: k8s-app
description: Add, change, upgrade, expose or remove an application on this repo's k3s cluster through Flux GitOps (anywhere/k8s/<app> plus anywhere/clusters/s145/<app>.yaml). Use whenever the user wants to deploy or self-host a new app or service on the cluster, bump an image tag or Helm chart version, change values, add an ingress/hostname, a PVC, a NodePort or a Kubernetes secret, move a workload to another node, reconcile or resume Flux, or asks why their manifest change is not live - even if they just say "add X to the cluster" or "update immich".
---

# Kubernetes apps (Flux on s145)

Git is the source of truth. Flux applies `anywhere/k8s/<app>/` because
`anywhere/clusters/s145/<app>.yaml` registers it; `kubectl apply` on those
resources gets reverted, and a directory without a registration deploys
nothing. So the loop is: edit -> render locally -> commit + push to `main` ->
Flux reconciles -> verify. Commit, push and reconcile each need the user's
go-ahead.

Before starting, check whether Flux is actually following `main`:

```bash
export KUBECONFIG=~/.kube/s145.yaml
kubectl -n flux-system get gitrepository,kustomization
```

If `SUSPENDED` is true, a push will not deploy anything. Say so up front and
ask whether to resume (`nix develop -c flux resume kustomization <name>` from
`anywhere/`); do not resume on your own, a suspension is usually deliberate.

## Changing an existing app

1. Read `anywhere/k8s/<app>/README.md` if present; several apps have quirks
   (login jobs, backup notes, static PVs).
2. Edit the manifests. Follow the neighbours: pinned image tags, explicit
   resource requests, the same label scheme.
3. Render and compare against what is live:
   ```bash
   kubectl kustomize anywhere/k8s/<app> > /dev/null       # must render
   kubectl diff -k anywhere/k8s/<app>                      # read-only; skip for apps with SOPS secrets, which cannot apply undecrypted
   ```
   For HelmRelease changes, check the chart's values for the target version
   rather than guessing keys; a wrong key is silently ignored.
4. After commit + push (confirmed), either wait for the interval or reconcile:
   ```bash
   cd anywhere && nix develop -c flux reconcile kustomization <app> -n flux-system --with-source
   ```
   If `_infra` changed, reconcile `infra` first; everything depends on it.
5. Verify: kustomization `Ready` at the new SHA, pods running, and the app
   answers. `.claude/skills/fleet-health/scripts/fleet-health.sh --cluster-only`
   covers the first two.

Upgrades of stateful apps (Immich, Vaultwarden, Garage, Postgres images) can
run irreversible migrations and k3s state has no automated backup. Read the
upstream release notes for breaking changes and confirm a backup exists before
the push.

## Adding an app

Create `anywhere/k8s/<app>/` modelled on the closest existing app: `omniroute`
for plain manifests with a secret and PVC, `vaultwarden` for a public
IngressRoute, `immich` or `monitoring` for a HelmRelease (prefer the official
chart when one exists).

Typical files: `namespace.yaml`, `deployment.yaml`, `service.yaml`, `pvc.yaml`,
`secret.yaml`, `ingressroute.yaml` + `security-headers.yaml`, and a
`kustomization.yaml` listing every one of them. A file missing from
`resources:` is silently not deployed.

Decisions to make explicitly:

- **Node.** Anything with a local-path PVC is tied to the node it first
  scheduled on, so pin it with
  `nodeSelector: {kubernetes.io/hostname: <node>}`. Default to `s145` for data
  that matters; existing exceptions are `monitoring` -> `oracle-in-arm1`,
  `litellm` -> `oracle-eu-arm1`, `omniroute` -> `nuc7i3`. Check the image
  supports the node's architecture (`s145`/`nuc7i3`/micros are x86_64, the
  arm nodes and `rpi` are aarch64). The 1 GB micros are tainted `tiny`; only
  workloads built for them should tolerate it.
- **Exposure.** Public through Traefik: an `IngressRoute` on `websecure` with
  `tls.certResolver: cloudflare` and a `security-headers` Middleware defined
  in the app's own namespace (copy `vaultwarden/security-headers.yaml`;
  cross-namespace middleware references do not work here). Do not add an HTTP
  redirect; Traefik does it globally. Tailnet-only: a NodePort Service.
  Through the Cloudflare Tunnel (like `immich-public-proxy`): the route lives
  in the Cloudflare dashboard, not in this repo.
- **Secrets.** Never a plaintext Secret in Git. Use the sops-secrets skill:
  it needs a new `creation_rules` entry per secret file, and the file name
  must end in `secret.yaml` so the pre-commit guard covers it.

Then register it in `anywhere/clusters/s145/<app>.yaml`:

```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: <app>
  namespace: flux-system
spec:
  interval: 3m
  retryInterval: 1m
  timeout: 5m
  dependsOn:
    - name: infra
  sourceRef:
    kind: GitRepository
    name: flux-system
  path: ./anywhere/k8s/<app>
  prune: true
  wait: true
  decryption:            # only when the directory contains a SOPS-encrypted secret
    provider: sops
    secretRef:
      name: sops-age
```

Without the `decryption` block Flux applies the encrypted file as-is and the
kustomization fails.

Validate, then update the docs that enumerate apps so they stay true:

```bash
kubectl kustomize anywhere/k8s/<app>
kubectl apply --dry-run=client -f anywhere/clusters/s145/<app>.yaml
```

- `anywhere/k8s/README.md` (layout and dependency graph)
- `anywhere/clusters/s145/README.md` (registration table)
- `AGENTS.md` only if the app adds a new pinning exception or dependency

A new public hostname also needs a DNS record in Cloudflare pointing at the
ingress. Use the `cf` CLI for that, and confirm before creating it.

## Removing an app

`prune: true` means deleting the registration file deletes every resource the
kustomization owns, including PVCs; with local-path that deletes the data.
State this plainly and get confirmation, take a backup if the data matters,
then remove `clusters/s145/<app>.yaml`, the `k8s/<app>/` directory, its
`.sops.yaml` rule, and the doc entries.

## When the change does not show up

Check in this order: was it pushed to `main`; is the GitRepository or
kustomization suspended; does the kustomization's applied SHA match; what does
its Ready message say; is a dependency not ready. The fleet-health skill has
the commands.
