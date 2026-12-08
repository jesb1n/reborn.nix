# profiles/traefik.nix — Traefik ingress with Cloudflare DNS-01 ACME.
#
# Imported by profiles/k3s-server.nix, so every k3s server carries the same
# files. Approach: extend the default Traefik HelmChart that ships with k3s by
# dropping a HelmChartConfig and a backing Secret into k3s's auto-deploy
# manifests dir (/var/lib/rancher/k3s/server/manifests/). No cert-manager.
#
# Files this module manages in that directory:
#   * traefik-config.yaml            — static chart overrides
#   * traefik-cloudflare-secret.yaml — rendered by sops-nix from
#     secrets/k3s-servers/secrets.yaml (servers + operator Macs only)
#
# Cloudflare token must be a *scoped* token with at least:
#   Zone:DNS:Edit + Zone:Zone:Read for the relevant zones.
{ config, lib, pkgs, ... }:

let
  clusterSecretsFile = ../secrets/k3s/secrets.yaml;
  hasClusterSecretsFile = builtins.pathExists clusterSecretsFile;
  serverSecretsFile = ../secrets/k3s-servers/secrets.yaml;
  hasServerSecretsFile = builtins.pathExists serverSecretsFile;

  manifestsDir = "/var/lib/rancher/k3s/server/manifests";

  # Static (non-secret) HelmChartConfig. Lives in the Nix store so changes
  # flow through normal NixOS rebuilds.
  traefikChartConfig = pkgs.writeText "traefik-config.yaml" ''
    apiVersion: helm.cattle.io/v1
    kind: HelmChartConfig
    metadata:
      name: traefik
      namespace: kube-system
    spec:
      valuesContent: |-
        # ACME state lives in /data on a node-local (local-path) PVC, so
        # Traefik runs as one replica pinned to one node.
        deployment:
          replicas: 1
        nodeSelector:
          kubernetes.io/hostname: oracle-in-arm1
        persistence:
          enabled: true
          name: data
          size: 128Mi
          storageClass: local-path
          accessMode: ReadWriteOnce
          path: /data
        env:
          - name: CF_DNS_API_TOKEN
            valueFrom:
              secretKeyRef:
                name: traefik-cloudflare
                key: CF_DNS_API_TOKEN
        additionalArguments:
          # Global HTTP → HTTPS redirect at the `web` entrypoint, so app
          # IngressRoutes don't need to repeat the redirect boilerplate.
          - "--entryPoints.web.http.redirections.entryPoint.to=websecure"
          - "--entryPoints.web.http.redirections.entryPoint.scheme=https"
          - "--entryPoints.web.http.redirections.entryPoint.permanent=true"
          # Disable read timeout — Traefik v2.11.2+ defaults to 60s which
          # kills large uploads (Immich videos) mid-transfer.
          # See: https://github.com/immich-app/immich/discussions/8872
          - "--entryPoints.websecure.transport.respondingTimeouts.readTimeout=0s"
          - "--entryPoints.web.transport.respondingTimeouts.readTimeout=0s"
          - "--certificatesresolvers.cloudflare.acme.email=acme@jesb.in"
          - "--certificatesresolvers.cloudflare.acme.storage=/data/acme.json"
          - "--certificatesresolvers.cloudflare.acme.dnschallenge=true"
          - "--certificatesresolvers.cloudflare.acme.dnschallenge.provider=cloudflare"
          - "--certificatesresolvers.cloudflare.acme.dnschallenge.resolvers=1.1.1.1:53,8.8.8.8:53"
          # Drop request headers whose names alias another header (X_Auth_User
          # for X-Auth-User), so clients cannot spoof headers Traefik sets for
          # backends that normalise names. One per entrypoint; unset = warning.
          - "--entryPoints.web.http.aliasHeadersStrategy=delete"
          - "--entryPoints.websecure.http.aliasHeadersStrategy=delete"
          - "--entryPoints.traefik.http.aliasHeadersStrategy=delete"
          - "--entryPoints.metrics.http.aliasHeadersStrategy=delete"
          # Collision-safe names for routers/services generated from CRDs
          # (recommended for new setups; nothing here references generated names).
          - "--providers.kubernetescrd.safeNaming=true"
        # Metrics endpoint only. The ServiceMonitor needs the Prometheus
        # Operator CRDs; enable it again once monitoring is reinstalled, or
        # the chart install fails.
        metrics:
          prometheus:
            service:
              enabled: true
  '';
in
{
  config = lib.mkIf (hasClusterSecretsFile && hasServerSecretsFile) {
    systemd.tmpfiles.rules = [
      "d ${manifestsDir} 0755 root root -"
      "L+ ${manifestsDir}/traefik-config.yaml - - - - ${traefikChartConfig}"
    ];

    # Scoped Cloudflare API token, consumed by Traefik's ACME DNS-01 challenge.
    sops.secrets."cloudflare-dns-api-token".sopsFile = serverSecretsFile;

    # Rendered straight into k3s's auto-deploy manifests dir so the token
    # never lives on disk as plain text outside root-only files.
    sops.templates."traefik-cloudflare-secret.yaml" = {
      path = "${manifestsDir}/traefik-cloudflare-secret.yaml";
      mode = "0600";
      owner = "root";
      group = "root";
      content = ''
        apiVersion: v1
        kind: Secret
        metadata:
          name: traefik-cloudflare
          namespace: kube-system
        type: Opaque
        stringData:
          CF_DNS_API_TOKEN: ${config.sops.placeholder."cloudflare-dns-api-token"}
      '';
    };
  };
}
