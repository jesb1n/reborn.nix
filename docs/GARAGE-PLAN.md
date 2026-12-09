# Garage on the micros: storage plan

Status: **Garage live** (2026-12-09): six nodes, three zones, monitored; consumers not wired yet. Answers the roadmap item
"Storage design for stateful apps (no node has a large disk now)".

## Goal

Turn the six 1 GB micros into one S3 object store that survives losing a node
or a whole region, and use it for what the cluster lacks today: off-node
backups, k3s etcd snapshots, and the data of parked apps (Vaultwarden).

It is **not** a filesystem and **not** for databases or latency-sensitive I/O.

## Measured inputs (2026-12-09)

| Host | Zone | Disk free | RAM available |
|---|---|---|---|
| `oracle-eu-micro1`, `oracle-eu-micro2` | Frankfurt | 42 GB each | ~470 MB |
| `oracle-in-micro1`, `oracle-in-micro2` | Mumbai | 43 / 40 GB | ~490–560 MB |
| `oracle-uk-micro1`, `oracle-uk-micro2` | London | 41 GB each | ~565 MB |

Round trip over the tailnet: London↔Frankfurt 17–26 ms, Frankfurt↔Mumbai
160–185 ms, London↔Mumbai 200–235 ms. nixpkgs-unstable ships `garage_2` 2.5.0
(the removed deployment ran v2.3.0).

## Design

| Choice | Value | Why |
|---|---|---|
| Where Garage runs | NixOS `services.garage` on each micro, not a k8s workload | Storage must outlive cluster trouble (etcd has wobbled, and the etcd snapshots are meant to land here); no pod slot used (micros allow 10); secrets via sops like the rest of the host; Garage's Helm chart is only published inside its git repo, which the k3s helm-controller cannot use |
| Zones | `eu`, `in`, `uk` (one per region, two nodes each) | Garage places one copy per zone |
| Replication | `replication_factor = 3`, `consistency_mode = "consistent"` | Every object has a copy in each region; a write needs 2 of 3 zones |
| Capacity | 30 GB assigned per node (leaves ~10 GB for the Nix store, images, journals) | 60 GB per zone → **~60 GB usable** |
| Metadata | LMDB in `/var/lib/garage/meta`, `metadata_auto_snapshot_interval = "6h"` | Garage default; snapshots allow recovery from a corrupted DB |
| Network | RPC 3901, S3 3900, admin/metrics 3903, on the tailnet only (`tailscale0` is a trusted interface; the public NIC stays closed in NixOS and in the OCI security lists) | No public S3 endpoint; nothing new exposed |
| Memory | systemd `MemoryHigh=160M`, `MemoryMax=256M` for Garage; raise the micros' kubelet `system-reserved` from 350Mi to 500Mi | Keeps k8s's view of free memory honest; pods on micros get ~350 MiB instead of ~500 |
| Secrets | New `secrets/garage/secrets.yaml` (`rpc_secret`, `admin_token`, `metrics_token`), recipients `pro_darwin`, `mark` and the six micros; passed as `GARAGE_*` environment variables | Same pattern as `secrets/k3s` |
| Clients in k8s | Namespace `garage`: a Service without a selector plus an EndpointSlice with the micros' Tailscale IPs on 3900 | Pods reach the tailnet through their node (flannel masquerades), so no extra proxy |

Latency consequence: with quorum 2 of 3, a write from Frankfurt or London
completes when Frankfurt and London have it (about 20 ms); Mumbai catches up in
the background. Clients in Mumbai (`oracle-in-arm1`, where monitoring runs) pay
roughly 160–230 ms per request. Fine for backups, poor for chatty workloads.
If that matters later, list only the `eu`/`uk` nodes in the EndpointSlice for
EU clients.

## Failure behaviour

| Event | Effect |
|---|---|
| One micro down | That zone's copy of some partitions is unreachable; the other two zones still form a quorum, so reads and writes continue. Resync on return |
| One region down (both micros) | Still 2 of 3 zones: reads and writes continue |
| Two regions down | No quorum: S3 unavailable, data intact on disk |
| A micro reinstalled or replaced | New Garage node ID: `garage layout remove` the old one, `assign` the new one to the same zone, `apply`; Garage copies the data back from the other zones |
| An object deleted or overwritten by mistake | Replicated everywhere at once. Garage has no object versioning, so history must come from the clients (restic and Litestream keep it) and from the off-site copy below |
| Two micros of the same zone reinstalled at once | Data is still in the other two zones; reassign both, then resync. Reinstall one at a time anyway |

Not a backup on its own: everything lives in one Garage cluster run by one set
of credentials, and there is deliberately no off-site copy (decided
2026-12-09). History comes from the clients (restic, Litestream, k3s snapshot
retention); losing two regions at once, or the Garage credentials, loses the
backups too.

## Consumers, in order

1. **k3s etcd snapshots** (bucket `k3s-etcd`): k3s's own `--etcd-s3*` options
   on the three servers, HTTP over the tailnet, credentials in
   `secrets/k3s-servers`. This is the most valuable gain: today the only
   snapshots sit on the servers themselves.
2. **restic backups of local-path volumes** (bucket `restic`): CronJobs for
   Grafana's PVC. The CARE instance gets no backups (disposable).
3. **Vaultwarden** (bucket `vaultwarden`): un-park it with SQLite on a pinned
   local-path PVC plus Litestream streaming the database to Garage, and
   attachments backed up by restic. Restore from `/Users/duck/s145-salvage/` on
   air-darwin.
4. Later, as needed: CARE file uploads instead of VersityGW, Loki or
   Prometheus long-term storage. **Immich stays parked**: it needs a
   filesystem for its library, so Garage can only hold its backups.

## Rollout

All steps are confirmed with the user first (NixOS deploy, k8s apply, sops
re-key).

1. **Repo:** `profiles/garage.nix` (module config, firewall nothing new, systemd
   limits, kubelet reservation for micros), imported by the six micro hosts;
   per-host `zone` setting; `secrets/garage/secrets.yaml` with its own creation
   rule; invariants unchanged.
2. **Deploy** to one micro per zone first (`eu-micro2` canary, then `in-micro1`,
   `uk-micro1`), then the other three. Micros build their own closures
   (`--remote-build`); only Garage itself is new, the deploy-rs helper is cached
   on each host.
3. **Layout** (manual; Garage keeps it in its own metadata):
   `garage node connect` the six nodes, `garage layout assign -z <zone> -c 30G <id>`
   for each, review, `garage layout apply --version 1`, wait for sync. The
   removed `k8s/garage/MIGRATION.md` (git history before `39d5ba8`) has the
   step-by-step for later layout changes; bring it back as the runbook.
4. **k8s side:** `anywhere/k8s/garage/` with the namespace, the selector-less
   Service + EndpointSlice, and a ScrapeConfig/ServiceMonitor for the
   `/metrics` endpoint (token from a sops secret). Add it to `deploy-all`.
5. **Verify:** `garage status` shows six healthy nodes in three zones; an S3
   round trip from the Mac and from a pod; stop Garage on one micro, then on
   both micros of one zone, and confirm writes still succeed; restart and
   confirm resync.
6. **Consumers** one at a time in the order above, each with a restore test,
   not only a backup.
7. **Record:** journal, decision, roadmap; `AGENTS.md` (Garage on the micros,
   the kubelet reservation change).

Alerts (kube-prometheus-stack): a Garage node down for 10 min, layout not
fully synced for an hour, disk usage above 80 % of the assigned capacity,
etcd snapshot older than 24 h, restic and Litestream jobs failing.

## Decisions (2026-12-09)

1. NixOS service on the micros, not a k8s StatefulSet.
2. 30 GB per node (~60 GB usable).
3. Tailnet-only access; no public S3 endpoint.
4. Consumers in the order above; no backups for the CARE instance.
5. No off-site copy to Cloudflare R2.

## Cost

No new OCI cost: micros are always-free, traffic between regions stays far
below the free 10 TB/month egress.
