# profiles/garage.nix — Garage S3 object store on the 1 GB micros.
#
# One Garage node per micro; zones (eu, in, uk) and capacities live in
# Garage's own layout metadata, set once with `garage layout` (see
# docs/GARAGE-PLAN.md). Everything listens on all interfaces, but only
# tailscale0 is a trusted firewall interface, so RPC (3901), S3 (3900) and
# admin/metrics (3903) are reachable over the tailnet only.
#
# Secrets (rpc secret, admin and metrics tokens) come from
# secrets/garage/secrets.yaml as GARAGE_* environment variables. A missing
# file leaves Garage off rather than failing eval, like the other profiles.
#
# Depends on: services.k3s.nodeIP (the host's Tailscale IP, used as the
# advertised RPC address) and profiles/k3s-agent-tiny.nix's memory reservation.
{ config, lib, pkgs, ... }:

let
  garageSecretsFile = ../secrets/garage/secrets.yaml;
  hasGarageSecretsFile = builtins.pathExists garageSecretsFile;
in
{
  sops = lib.mkIf hasGarageSecretsFile {
    secrets = {
      "garage-rpc-secret".sopsFile = garageSecretsFile;
      "garage-admin-token".sopsFile = garageSecretsFile;
      "garage-metrics-token".sopsFile = garageSecretsFile;
    };
    templates."garage.env".content = ''
      GARAGE_RPC_SECRET=${config.sops.placeholder."garage-rpc-secret"}
      GARAGE_ADMIN_TOKEN=${config.sops.placeholder."garage-admin-token"}
      GARAGE_METRICS_TOKEN=${config.sops.placeholder."garage-metrics-token"}
    '';
  };

  services.garage = lib.mkIf hasGarageSecretsFile {
    enable = true;
    package = pkgs.garage_2;
    environmentFile = config.sops.templates."garage.env".path;
    settings = {
      replication_factor = 3;
      consistency_mode = "consistent";
      db_engine = "lmdb";
      metadata_auto_snapshot_interval = "6h";
      # zstd level 1: cheap enough for a 1/8 OCPU burstable core.
      compression_level = 1;

      rpc_bind_addr = "[::]:3901";
      rpc_public_addr = "${config.services.k3s.nodeIP}:3901";

      s3_api = {
        s3_region = "garage";
        api_bind_addr = "[::]:3900";
      };
      admin.api_bind_addr = "[::]:3903";
    };
  };

  systemd.services.garage = lib.mkIf hasGarageSecretsFile {
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
    # Fits next to k3s-agent, containerd and tailscaled in 1 GB; the kubelet
    # reservation in k3s-agent-tiny.nix accounts for it.
    serviceConfig = {
      MemoryHigh = "160M";
      MemoryMax = "256M";
    };
  };
}
