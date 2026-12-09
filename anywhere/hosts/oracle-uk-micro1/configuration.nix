# hosts/oracle-uk-micro1/configuration.nix — k3s worker (x86_64 E2.1.Micro, London)
#
# Host-specific settings only. Shared config comes from profiles.
{ lib, modulesPath, ... }:

let
  tailscaleSecretsFile = ../../secrets/tailscale/secrets.yaml;
  hasTailscaleSecretsFile = builtins.pathExists tailscaleSecretsFile;
  # Tailscale IP, known only after the first join. Until it is set, k3s stays
  # off so the node never registers with the wrong address.
  tailscaleIP = "100.116.44.65";
in
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    ../../profiles/base.nix
    ../../profiles/server.nix
    ../../profiles/tailscale.nix
    ../../profiles/k3s-agent-tiny.nix
    ../../profiles/garage.nix
    ./disko-config.nix
    ./sops.nix
  ];

  networking.hostName = "oracle-uk-micro1";

  # Tailscale — host identity
  services.tailscale.extraUpFlags = lib.mkIf hasTailscaleSecretsFile [
    "--hostname=oracle-uk-micro1"
    "--accept-dns=false"
  ];

  # k3s — host-specific identity
  services.k3s.nodeName = "oracle-uk-micro1";
  services.k3s.enable = lib.mkIf (tailscaleIP == null) (lib.mkForce false);
  services.k3s.nodeIP = lib.mkIf (tailscaleIP != null) tailscaleIP;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  system.stateVersion = "26.05";
}
