# profiles/k3s-agent.nix — generic k3s worker (agent) role.
#
# Agents register through oracle-in-arm1, the clusterInit server (see
# profiles/k3s-server.nix); after joining, k3s's client-side load balancer
# learns all three servers, so the agent survives that one being down.
# Host-specific identity (nodeName, nodeIP) is set in the host's
# configuration.nix.
#
# Tiny (1 GB) nodes should import profiles/k3s-agent-tiny.nix instead,
# which layers max-pods=10 and zramSwap on top of this profile.
#
# Depends on: profiles/tailscale.nix (flannel uses tailscale0)
{ config, lib, ... }:

let
  clusterSecretsFile = ../secrets/k3s/secrets.yaml;
  hasClusterSecretsFile = builtins.pathExists clusterSecretsFile;
in
{
  imports = [ ./k3s-cni.nix ];

  services.k3s = lib.mkIf hasClusterSecretsFile {
    enable = true;
    role = "agent";
    serverAddr = "https://100.117.227.112:6443"; # oracle-in-arm1 (Tailscale IP); keep in sync with profiles/k3s-server.nix
    tokenFile = config.sops.secrets."k3s-token".path;
    extraFlags = [
      "--flannel-iface=tailscale0"
    ];
  };

  # Ensure k3s starts after Tailscale is up
  systemd.services.k3s = lib.mkIf hasClusterSecretsFile {
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
  };
}
