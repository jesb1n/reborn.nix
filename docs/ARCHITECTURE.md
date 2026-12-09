# Architecture

This repository manages a hybrid personal infrastructure platform. OCI supplies compute in two regions (and two of the three k3s control-plane servers), on-premises machines supply a Raspberry Pi server and an x86 builder, and Tailscale joins every node into one private network. `s145`, the former single control plane and storage host, was retired on 2026-12-08.

## Layers

```text
┌─────────────────────────────────────────────────────────────┐
│ Operator: pro-darwin / air-darwin                           │
│ OpenTofu · Nix · deploy-rs · SOPS · kubectl · just          │
└───────────────┬─────────────────────────────────────────────┘
                │ OCI API, SSH, Tailscale, Kubernetes API
┌───────────────▼─────────────────────────────────────────────┐
│ Provisioning: IaC/                                          │
│ OCI VCNs, subnets, gateways, security lists, public IPs, VMs│
└───────────────┬─────────────────────────────────────────────┘
                │ Ubuntu bootstrap followed by NixOS install
┌───────────────▼─────────────────────────────────────────────┐
│ Machine configuration: anywhere/                            │
│ NixOS profiles · host modules · SOPS · deploy-rs            │
└───────────────┬─────────────────────────────────────────────┘
                │ k3s over tailscale0
┌───────────────▼─────────────────────────────────────────────┐
│ Cluster: 3 embedded-etcd servers + agents                   │
│ Traefik · Cloudflare Tunnel · applications (just deploy)    │
└─────────────────────────────────────────────────────────────┘
```

## Host Inventory

| Host | Platform | Architecture | Cluster role | Operational role |
| --- | --- | --- | --- | --- |
| `oracle-in-arm1` | OCI A1.Flex | aarch64 | server (`clusterInit`) | Registration endpoint for agents and joining servers, Traefik, monitoring |
| `oracle-eu-arm1` | OCI A1.Flex | aarch64 | server | Distributed aarch64 builder, `nix-serve` ARM binary cache |
| `rpi` | Raspberry Pi 4 (Wi-Fi, SD card) | aarch64 | server | On-prem control-plane member |
| `oracle-eu-micro1` | OCI E2.1.Micro | x86_64 | tiny agent | Low-memory Europe worker |
| `oracle-eu-micro2` | OCI E2.1.Micro | x86_64 | tiny agent | Low-memory Europe worker, x86 deploy canary |
| `oracle-in-micro1` | OCI E2.1.Micro | x86_64 | tiny agent | Low-memory India worker |
| `oracle-in-micro2` | OCI E2.1.Micro | x86_64 | tiny agent | Low-memory India worker |
| `nuc7i3` | Intel NUC | x86_64 | agent | Distributed x86_64 builder; currently offline and not joined |
| `pro-darwin` | Apple Silicon Mac | aarch64-darwin | none | Operator workstation managed by nix-darwin/home-manager |
| `air-darwin` | Apple Silicon Mac | aarch64-darwin | none | Second operator workstation; holds the `mark` age key |

`travelmate` is a standalone Plasma laptop configuration outside the fleet.

`anywhere/lib/fleet.nix` is authoritative for systems, roles, deploy order, and build placement. Two distributed builders are registered on both Macs, one per Linux architecture: `nuc7i3` (x86_64-linux) and `oracle-eu-arm1` (aarch64-linux). The Macs' nix-daemons connect as root with `/etc/nix/fleet-builder-key`, a dedicated key that builder hosts authorize only for `nix-daemon --stdio` (`profiles/nix-builder.nix`). The four micro targets, `oracle-in-arm1`, and `rpi` use `remoteBuild = false` and have their closures built on the matching builder; the two builder hosts build on themselves. While `nuc7i3` is offline, micros are deployed with `deploy --remote-build` and build on themselves.

## OCI Provisioning

`IaC/` supports three encrypted environments, one per OCI tenancy, with non-overlapping VCN CIDRs:

| Environment | Region intent | VCN CIDR | State key |
| --- | --- | --- | --- |
| `beijns` | India (Mumbai) | `10.10.0.0/16` | `beijns.tfstate` |
| `beijnseu` | Europe (Frankfurt) | `10.0.0.0/16` | `beijnseu.tfstate` |
| `beijnsuk` | UK (London) | `10.20.0.0/16` | `beijnsuk.tfstate` |

Each environment supplies its own project, region, compartment, CIDRs, SSH allowlist, and instance inputs through a SOPS-encrypted tfvars file. OpenTofu creates the OCI VCN, public subnet, internet gateway, route and security resources, ARM instance, micro instances, and outputs.

The OCI provider reads an OCI CLI SecurityToken profile selected by `config_file_profile`. The Makefile checks or refreshes that session before init, plan, or apply.

## State and Secrets

### OpenTofu state

`IaC/backend.tf` uses the S3 backend against Cloudflare R2 (bucket `tofu-backend`) with native `use_lockfile` locking. The Makefile selects one key per environment during `init` and injects the R2 credentials from the encrypted `IaC/secrets/<environment>.env` file. No Tailscale connection is needed for state operations.

### SOPS

- IaC tfvars and backend environment files are encrypted and decrypted in memory.
- NixOS secrets are declared per host and materialized under `/run/secrets` during activation.
- Shared k3s and Tailscale secrets include recipients for all consuming hosts; `secrets/k3s-servers/` (Traefik's Cloudflare token) only the three servers.
- In-cluster Kubernetes secrets (`anywhere/k8s/<app>/*secret.yaml`) are encrypted to the operator keys (`pro_darwin`, `mark`) only and decrypted on the Mac by `just deploy`; nothing in the cluster holds an age key.
- Public `age1...` recipients may be committed; age private keys must not be committed or copied into general archives.

## NixOS Composition

Shared behavior lives in `anywhere/profiles/`:

| Profile | Responsibility |
| --- | --- |
| `base.nix` | User, SSH keys, Nix settings, packages, and garbage collection |
| `server.nix` | Boot defaults, SSH hardening, firewall, and server baseline |
| `tailscale.nix` | Tailnet membership and firewall integration |
| `k3s-server.nix` | Embedded-etcd server flags; `clusterInit` on `oracle-in-arm1`, others join via its Tailscale IP |
| `k3s-agent.nix` | Agent connection to `https://100.117.227.112:6443` over Tailscale |
| `k3s-agent-tiny.nix` | 1 GB tuning, zram, and `max-pods=10` |
| `k3s-cni.nix` | Re-links k3s CNI binaries to the active generation on start |
| `traefik.nix` | Traefik HelmChartConfig and Cloudflare ACME secret, on every server |
| `binary-cache.nix` | `nix-serve` ARM cache on `oracle-eu-arm1` |
| `nix-builder.nix` | Restricted builder access for the Macs on builder hosts |
| `smartd.nix` | SMART monitoring for capable on-prem disks |

Host modules contain identity, node addresses, disks, secret declarations, and genuine hardware overrides. `rpi` uses `nixos-raspberrypi`; `pro-darwin` and `air-darwin` are separate `darwinConfigurations` outputs and are not deploy-rs nodes.

## Cluster Design

Three k3s servers — `oracle-in-arm1` (`clusterInit`), `oracle-eu-arm1`, and `rpi` — form an embedded-etcd control plane and also run workloads. Agents and joining servers register through `oracle-in-arm1`'s Tailscale IP, and Flannel uses `tailscale0`. Because the members span Mumbai, Frankfurt and home, etcd runs with raised timeouts (`heartbeat-interval=500`, `election-timeout=5000`). The cluster tolerates the loss of one server; servers are deployed and rebooted one at a time.

Tiny nodes have 1 GB RAM, 50% zram, and a `tiny=true:NoSchedule` taint applied after registration (`just taint-tiny`). Only workloads with an explicit toleration should run there.

### Application delivery

Deployment is push-based; nothing in the cluster watches Git. Each app is a kustomization under `anywhere/k8s/<app>/`, applied from a Mac with `anywhere/justfile` (`just render|diff|deploy <app>`, `just deploy-all`). Helm charts use k3s's built-in helm-controller (`helm.cattle.io/v1` `HelmChart`).

| App | State |
| --- | --- |
| `monitoring` | kube-prometheus-stack `HelmChart`, pinned to `oracle-in-arm1` |
| `cloudflared` | Cloudflare Tunnel connector, Deployment with 3 replicas |
| `garage` | Service + EndpointSlice and monitoring for Garage, which runs as a NixOS service on the micros |
| `vaultwarden` | One pod on `oracle-in-arm1` (SQLite, local-path), tailnet-only at `v1.beijns.eu.org`; backups to Cloudflare R2 every 3 h and daily, verified every 6 h |
| `immich` | Parked: must be converted from its old Flux/s145 manifests before use |

### Ingress

Traefik (k3s bundled) is the only ingress controller. Its NixOS-managed HelmChartConfig (`profiles/traefik.nix`, on every server):

- pins Traefik to `oracle-in-arm1`, where `acme.json` lives on a local-path PVC;
- obtains certificates through Cloudflare DNS-01;
- redirects HTTP to HTTPS globally;
- exposes Prometheus metrics.

Application `Middleware` resources are namespace-scoped. Each public `IngressRoute` references a middleware in its own namespace. Cloudflare Tunnel is a separate ingress path whose routes are configured in the Cloudflare dashboard.

## Storage and Failure Domains

- Stateful application PVCs use k3s node-local `local-path` storage and pin to a node; there is no shared or replicated storage.
- Monitoring and Traefik's ACME state are pinned to `oracle-in-arm1`.
- Losing one server degrades the control plane but keeps quorum; losing two stops the API. Losing a node loses the local-path data pinned to it.
- Back up application data off-host.

## Sources of Truth

When documentation and code disagree, use:

1. `anywhere/flake.nix` and `anywhere/lib/fleet.nix` for hosts, systems, deploy nodes, and build placement.
2. `IaC/backend.tf`, `IaC/provider.tf`, and `IaC/Makefile` for state, authentication, and environment flow.
3. `anywhere/profiles/` and `anywhere/hosts/` for machine behavior.
4. `anywhere/k8s/` and `anywhere/justfile` for application resources, scheduling, and how they are applied.
