---
name: k8s-app
description: Add, change, upgrade, expose or remove an application on this repo's k3s cluster (anywhere/k8s/<app>, applied from a Mac with the `just` recipes in anywhere/justfile). Use whenever the user wants to deploy or self-host a new app or service on the cluster, bump an image tag or Helm chart version, change values, add an ingress/hostname, a PVC, a NodePort or a Kubernetes secret, move a workload to another node, or asks why their manifest change is not live - even if they just say "add X to the cluster" or "update monitoring".
---

# Kubernetes apps (push-based, `just`)

Nothing in the cluster watches Git. Each `anywhere/k8s/<app>/` directory is a
kustomization that an operator Mac applies with the recipes in
`anywhere/justfile`; a change is live only after `just deploy <app>`, and
drift is not reverted. So the loop is: edit -> render -> diff -> deploy ->
verify -> commit. `just deploy` and `git commit`/`push` each need the user's
go-ahead.

Run everything from `anywhere/`. direnv sets `KUBECONFIG=~/.kube/homelab.yaml`
and `SOPS_AGE_KEY_FILE`; `just` is in `nix develop`. If the kubeconfig is
missing or stale, `just kubeconfig` rewrites it from `oracle-in-arm1`.

```bash
just render <app>      # kubectl kustomize, offline
just diff <app>        # kubectl diff against the live cluster (secrets excluded); read-only
just deploy <app>      # state-changing: sops-decrypt *secret.yaml into kubectl apply, then kubectl apply -k
just deploy-all        # the apps in the justfile's `apps` list, in dependency order
```

Live apps: `monitoring` (first; its CRDs back the `PodMonitor`s) and
`cloudflared`. `vaultwarden` and `immich` are parked: in the repo, not deployed,
and `immich` still uses Flux-era `HelmRelease` objects that nothing in the
cluster understands. Do not deploy a parked app without converting it first.

## Changing an existing app

1. Read `anywhere/k8s/<app>/README.md` if present; several apps have quirks
   (login jobs, patches, CRD handling).
2. Edit the manifests. Follow the neighbours: pinned image tags, explicit
   resource requests, the same label scheme.
3. Render and compare against what is live:
   ```bash
   just render <app> > /dev/null
   just diff <app>
   ```
   For `HelmChart` changes, check the chart's values for the target version
   rather than guessing keys; a wrong key is silently ignored.
4. Deploy (confirmed), then verify: the `helm-install-*` Job for a
   `HelmChart` completes, pods are running, and the app answers.
   `.claude/skills/fleet-health/scripts/fleet-health.sh --cluster-only`
   covers the first two.
5. Commit the change so the repo matches the cluster.

Upgrades of stateful apps can run irreversible migrations, and local-path
volumes have no automated backup. Read the upstream release notes for breaking
changes and confirm a backup exists before deploying.

## Adding an app

Create `anywhere/k8s/<app>/` modelled on the closest existing app: `cloudflared`
for plain manifests with a secret, `monitoring` for a Helm chart,
`vaultwarden` (parked, but its route is a good template) for a public
IngressRoute.

Typical files: `namespace.yaml`, `deployment.yaml`, `service.yaml`, `pvc.yaml`,
`ingressroute.yaml` + `security-headers.yaml`, and a `kustomization.yaml`
listing every one of them except the secret. A file missing from
`resources:` is silently not deployed.

**Helm charts** go through k3s's built-in helm-controller: a
`helm.cattle.io/v1` `HelmChart` with `repo`, `chart`, a pinned `version`,
`targetNamespace`, and values inline in `valuesContent` (it cannot read a
kustomize-generated ConfigMap). See `monitoring/helmchart.yaml`. The
controller installs chart CRDs only on first install; on a major bump apply
the new CRDs by hand first. Prefer the official chart when one exists.

Decisions to make explicitly:

- **Node.** There is no shared or replicated storage. Anything with a
  local-path PVC is tied to the node it first scheduled on, so pin it with
  `nodeSelector: {kubernetes.io/hostname: <node>}`. Existing pins:
  `monitoring` and Traefik -> `oracle-in-arm1`.
  Check the image supports the node's architecture (`nuc7i3` and the micros are
  x86_64; `oracle-in-arm1`, `oracle-eu-arm1` and `rpi` are aarch64). The three
  servers also run workloads, but `rpi` is a Wi-Fi Pi on an SD card: keep
  write-heavy or important data off it. The 1 GB micros are tainted `tiny`;
  only workloads built for them should tolerate it.
- **Exposure.** Public through Traefik: an `IngressRoute` on `websecure` with
  `tls.certResolver: cloudflare` and a `security-headers` Middleware defined
  in the app's own namespace (copy `monitoring/security-headers.yaml`;
  cross-namespace middleware references do not work here). Do not add an HTTP
  redirect; Traefik does it globally. Tailnet-only: a NodePort Service.
  Through the Cloudflare Tunnel: the route lives in the
  Cloudflare dashboard, not in this repo.
- **Secrets.** Never a plaintext Secret in Git. Use the sops-secrets skill:
  the file name must end in `secret.yaml` (the pre-commit guard and
  `just deploy` both key on it), it needs its own `creation_rules` entry, it
  is encrypted to `pro_darwin` + `mark` only, and it is **not** listed in
  `kustomization.yaml` — `just deploy` decrypts it on the Mac and applies it
  first.

If the new app belongs in `just deploy-all`, add it to the `apps` list in
`anywhere/justfile` in dependency order (ask first; the justfile is shared
tooling). Then validate and update the docs that enumerate apps:

```bash
just render <app>
kubectl apply --dry-run=client -k k8s/<app>
```

- `anywhere/k8s/README.md` (layout)
- `AGENTS.md` only if the app adds a new pinning exception

A new public hostname also needs a DNS record in Cloudflare pointing at the
ingress. Use the `cf` CLI for that, and confirm before creating it.

## Removing an app

Nothing prunes automatically; removal is explicit and destructive:

```bash
kubectl delete -k k8s/<app>                 # state-changing; confirm first
kubectl delete secret -n <ns> <name>        # secrets applied by just deploy are not in the kustomization
```

If the namespace is in the kustomization, deleting it takes the PVCs with it,
and with local-path that **deletes the data** on the node. State this plainly
and get confirmation, take a backup if the data matters, then remove the
`k8s/<app>/` directory, its `.sops.yaml` rules, its entry in the justfile's
`apps`, any Cloudflare route or DNS record, and the doc entries.

## When the change does not show up

Check in this order: was `just deploy <app>` actually run (committing does
nothing); does `just diff <app>` still show a difference; is `KUBECONFIG`
pointing at `~/.kube/homelab.yaml`; for a `HelmChart`, did its
`helm-install-<name>` Job succeed (`kubectl -n <ns> logs job/helm-install-<name>`);
is the pod `Pending` on a `nodeSelector`, taint or PVC bound to another node.
The fleet-health skill has the commands.
