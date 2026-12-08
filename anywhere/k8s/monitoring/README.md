# monitoring — kube-prometheus-stack

Host + Kubernetes metrics via the official
[kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack)
chart (`88.1.5`), installed by k3s's built-in helm-controller from
[`helmchart.yaml`](helmchart.yaml) (`helm.cattle.io/v1` `HelmChart`, values inline in `valuesContent`).

| Piece | Where |
|-------|--------|
| Manifests | this directory |
| Apply | `just deploy monitoring` (from `anywhere/`) |
| Grafana | https://g1.beijns.eu.org (`admin` / SOPS secret `grafana-admin`) |
| Pin | Prometheus, Grafana, Alertmanager, Operator, kube-state-metrics → `oracle-in-arm1` |
| DaemonSet | node-exporter on every node (incl. `tiny` micros; chart default tolerations) |

## Grafana dashboards

| Source | Folder | How |
|--------|--------|-----|
| kube-prometheus mixins (k8s / nodes / PV) | default | Chart-bundled ConfigMaps (sidecar) |
| Traefik Official Kubernetes ([17347](https://grafana.com/grafana/dashboards/17347) r9) | **Apps** | `grafana.dashboards` `gnetId` in `helmchart.yaml` |
| Cloudflare Tunnel ([24874](https://grafana.com/grafana/dashboards/24874) r4) | **Apps** | same |
| Immich Overview ([22555](https://grafana.com/grafana/dashboards/22555) r1) | **Apps** | same |

Grafana needs egress to `grafana.com` once per pod start to fetch the Apps dashboards. Pin revisions in `helmchart.yaml` when bumping.

## Deploy

The helm-controller installs chart CRDs only on first install. On a chart
major bump, apply the new CRDs by hand before `just deploy monitoring`.

```bash
just diff monitoring
just deploy monitoring                      # state-changing
kubectl -n monitoring get helmchart,jobs    # helm-install-* Job runs the upgrade
kubectl -n monitoring get pods -o wide
kubectl -n monitoring get pvc
# Prom/Grafana/AM only on oracle-in-arm1; node-exporter on all Ready nodes
```

DNS: create Cloudflare A/CNAME for `g1.beijns.eu.org` pointing at the same Traefik/tunnel path as other `*.beijns.eu.org` apps.

## Follow-up (not in this change)

### SMART on bare-metal (NixOS, not this chart)

Disk SMART is host-level `services.smartd` via [`profiles/smartd.nix`](../../profiles/smartd.nix). Enable it only on hosts whose disks expose SMART.

| Host | Status |
|------|--------|
| `nuc7i3` | Enabled (profile) |
| `rpi` | Skip (SD card exposes no SMART devices) |
| `oracle-*` | Skip |
| `pro-darwin` | Skip (nix-darwin) |

Prefer a shared profile (`profiles/smartd.nix`) imported only by hosts with SMART-capable disks.

### App metrics endpoints (native only)

After Prometheus is healthy, enable out-of-box `/metrics` where supported and scrape with `ServiceMonitor` / `PodMonitor` (selectors already allow all namespaces):

| App | Action |
|-----|--------|
| Immich | Parked app; its values set `immich.metrics.enabled: true` (ServiceMonitor on `:8081`/`:8082`) |
| Vaultwarden | Parked app; skip on `1.36.0` (no native metrics in this tag) |
| cloudflared | **Done** — PodMonitor on `:2000/metrics` |
| Traefik | **Done** — `metrics.prometheus` service + ServiceMonitor in `traefik.nix` (on every k3s server) |
