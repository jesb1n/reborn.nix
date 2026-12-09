# anywhere/k8s/

Application manifests for the homelab k3s cluster (three servers —
`oracle-in-arm1`, `oracle-eu-arm1`, `rpi` — plus agents).

Deployment is **push-based**: nothing in the cluster watches Git. Each
directory is a kustomization that an operator Mac applies with the recipes in
[`../justfile`](../justfile). A change is live only after `just deploy <app>`,
and drift is not reverted.

Cluster infrastructure that isn't in this tree (Traefik's HelmChartConfig, the
Cloudflare ACME secret) is placed into k3s's manifests directory by NixOS on
every server via [`../profiles/traefik.nix`](../profiles/traefik.nix) — keep
that in mind when troubleshooting ingress issues.

## Layout

```
k8s/
├── monitoring/            kube-prometheus-stack via k3s HelmChart (pinned to oracle-in-arm1)
├── cloudflared/           Cloudflare Tunnel connector (Deployment, 3 replicas)
├── care/                  CARE test instance for plugs (built images, pinned to oracle-eu-arm1; not in deploy-all)
├── garage/                Service + EndpointSlice and monitoring for Garage on the micros (Garage itself is NixOS: profiles/garage.nix)
├── vaultwarden/           Vaultwarden on oracle-in-arm1, backups to R2 (not in deploy-all)
└── immich/                Parked — not deployed; still Flux HelmRelease + retired-host hostPath PVs, must be converted
```

`just deploy-all` applies the live apps in dependency order: `monitoring`
first (its CRDs back the `PodMonitor`s in the others), then `cloudflared`.

Conventions:

- Stateful workloads use node-local `local-path` PVCs, so each **pins
  `nodeSelector: kubernetes.io/hostname: <node>`**. There is no shared or
  replicated storage; deleting a PVC deletes its data.
- Helm charts go through k3s's built-in helm-controller (`helm.cattle.io/v1`
  `HelmChart`, values inline in `valuesContent`) — see
  [`monitoring/helmchart.yaml`](monitoring/helmchart.yaml). The controller
  installs chart CRDs only on first install.
- Secrets are SOPS-encrypted `*secret.yaml` files encrypted to `pro_darwin` +
  `mark`. They are **not** listed in `kustomization.yaml`; `just deploy`
  decrypts them on the Mac and pipes them into `kubectl apply -f -` before
  applying the kustomization. Each needs its own `creation_rules` entry in
  `../.sops.yaml`.
- Traefik handles HTTP → HTTPS redirect globally (chart-level config in
  [`../profiles/traefik.nix`](../profiles/traefik.nix)) — do **not** add
  redirect middlewares per app.
- Traefik `Middleware` resources are namespaced. Public app `IngressRoute`s
  each define their own same-namespace `security-headers` Middleware and
  reference it as `- name: security-headers`.
- ACME uses the Let's Encrypt production CA through Traefik's `cloudflare` cert
  resolver (DNS-01 via Cloudflare). There is no cert-manager in this cluster.

## Validate and deploy

Run from `anywhere/` (direnv sets `KUBECONFIG=~/.kube/homelab.yaml` and
`SOPS_AGE_KEY_FILE`):

```bash
just render cloudflared  # offline render
just diff cloudflared    # read-only diff against the live cluster (secrets excluded)
just deploy cloudflared  # state-changing: secrets, then kubectl apply -k
```
