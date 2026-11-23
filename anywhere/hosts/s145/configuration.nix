# hosts/s145/configuration.nix — standalone server (x86_64, WiFi)
#
# Host-specific settings only. Shared config comes from profiles.
{ config, lib, ... }:

let
  hostSecretsFile = ../../secrets/s145/secrets.yaml;
  hasHostSecretsFile = builtins.pathExists hostSecretsFile;
  hasTailscaleSecretsFile = builtins.pathExists ../../secrets/tailscale/secrets.yaml;
in
{
  imports = [
    ../../profiles/base.nix
    ../../profiles/server.nix
    ../../profiles/tailscale.nix
    ../../profiles/k3s-server.nix
    ../../profiles/smartd.nix
    ./disko-config.nix
    ./samba.nix
    ./sops.nix
    ./traefik.nix
    ./wifi-watchdog.nix
  ];

  networking.hostName = "s145";

  # k3s — host-specific identity. s145 is the sole control-plane; the
  # Oracle free-tier hosts join as disposable agents.
  services.k3s.nodeName = "s145";
  services.k3s.nodeIP = "100.69.231.117";

  # Boot — systemd-boot (override GRUB from server.nix)
  boot.loader.grub.enable = lib.mkForce false;
  boot.loader.systemd-boot.enable = lib.mkForce true;
  boot.loader.efi.canTouchEfiVariables = lib.mkForce true;
  # NVMe (GIGABYTE GP-GSM2NE3256GNTD, root disk) dropped off the bus several
  # times in Nov 2026 (abrupt reboots with no kernel errors in the journal,
  # because the disk holding the journal was gone). Disabling NVMe APST and
  # PCIe power management stopped it; tested by editing the systemd-boot
  # entry at boot on 2026-11-17 and running clean since. Takes effect on reboot.
  boot.kernelParams = lib.mkForce [
    "systemd.gpt_auto=0"
    "nvme_core.default_ps_max_latency_us=0"
    "pcie_aspm=off"
    "pcie_port_pm=off"
  ];

  boot.initrd.availableKernelModules = [ "nvme" "xhci_pci" "ahci" "usb_storage" "sd_mod" ];
  boot.kernelModules = [ "kvm-amd" ];

  # Keep the data SSD mount writable by the primary user.
  systemd.tmpfiles.rules = [ "d /home/duck/sda 0750 duck users - -" ];

  # Keep server workloads running when the laptop lid is closed.
  services.logind.settings.Login = {
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
  };
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
    AllowHybridSleep = "no";
    AllowSuspendThenHibernate = "no";
  };

  # Realtek USB WiFi adapter firmware
  hardware.enableRedistributableFirmware = true;

  # WiFi via NetworkManager + SOPS
  networking.networkmanager.ensureProfiles = lib.mkMerge [
    {
      profiles.s145-wired = {
        connection = {
          id = "s145-wired";
          type = "ethernet";
          autoconnect = true;
          autoconnect-priority = 100;
        };
        ipv4.method = "auto";
        ipv6.method = "auto";
      };
    }
    (lib.mkIf hasHostSecretsFile {
      environmentFiles = [
        config.sops.templates."s145-network.env".path
      ];

      profiles.s145-wifi = {
        connection = {
          id = "s145-wifi";
          type = "wifi";
          interface-name = "wlp2s0";
          autoconnect = true;
        };
        wifi = {
          mode = "infrastructure";
          ssid = "$WIFI_SSID";
        };
        wifi-security = {
          key-mgmt = "wpa-psk";
          psk = "$WIFI_PSK";
        };
        ipv4.method = "auto";
        ipv6.method = "auto";
      };
    })
  ];

  # Tailscale — host identity + exit node
  services.tailscale.useRoutingFeatures = "server"; # handles ip_forward sysctls
  # --port is pinned so the Asianet router's static UDP forward (41641 ->
  # 192.168.1.42) always lands on the live socket. The upstream ONT is a
  # symmetric NAT, so without a fixed port + forward, peers fall back to DERP.
  services.tailscale.port = 41641;
  services.tailscale.extraUpFlags = lib.mkIf hasTailscaleSecretsFile [
    "--hostname=s145"
    "--accept-dns=false"
  ];
  services.tailscale.extraSetFlags = [
    "--advertise-exit-node"
  ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  system.stateVersion = "26.05";
}
