# profiles/k3s-server.nix — k3s control-plane (server) role
#
# HA control plane on embedded etcd: three servers (oracle-in-arm1,
# oracle-eu-arm1, rpi). The host that bootstraps the cluster sets
# `services.k3s.clusterInit = true`; every other server joins it through
# `serverAddr`. Host-specific settings (nodeName, nodeIP) are set in the
# host's configuration.nix.
#
# Depends on: profiles/tailscale.nix (flannel and etcd peers use tailscale0)
{ config, lib, ... }:

let
  clusterSecretsFile = ../secrets/k3s/secrets.yaml;
  hasClusterSecretsFile = builtins.pathExists clusterSecretsFile;
  # oracle-in-arm1 (Tailscale IP), the clusterInit server. Keep in sync with
  # profiles/k3s-agent.nix.
  initServerAddr = "https://100.117.227.112:6443";
in
{
  imports = [
    ./k3s-cni.nix
    ./traefik.nix
  ];

  services.k3s = lib.mkIf hasClusterSecretsFile {
    enable = true;
    role = "server";
    serverAddr = lib.mkIf (!config.services.k3s.clusterInit) initServerAddr;
    tokenFile = config.sops.secrets."k3s-token".path;
    # Traefik ships with k3s as the default ingress controller; leave it
    # enabled so Immich/Vaultwarden IngressRoutes work out of the box.
    extraFlags = [
      "--flannel-iface=tailscale0"
      # etcd peers span Mumbai, Frankfurt and home over Tailscale (round trips
      # up to ~250 ms) and rpi is on Wi-Fi and an SD card. The defaults
      # (100 ms heartbeat, 1 s election) would cause constant leader
      # elections; keep election >= 10x heartbeat.
      "--etcd-arg=heartbeat-interval=500"
      "--etcd-arg=election-timeout=5000"
      # Servers also run workloads. Keep room for the k3s server process
      # (apiserver, etcd, controllers) so pods cannot starve etcd; this
      # matters most on rpi (3.7 GiB).
      "--kubelet-arg=system-reserved=cpu=500m,memory=1Gi"
    ];
  };

  # Ensure k3s starts after Tailscale is up
  systemd.services.k3s = lib.mkIf hasClusterSecretsFile {
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
  };
}
