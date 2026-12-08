# profiles/base.nix — applied to every OCI host
#
# Provides the absolute baseline: nix daemon settings, garbage collection,
# minimal system footprint, and the shared user account.
{ config, lib, options, ... }:
let
  binaryCaches = import ../lib/binary-caches.nix;
in
{
  # Nix settings
  nix.settings = {
    trusted-users = [
      "root"
      "duck"
    ];
    # Nix 2.34+ ignores flake nixConfig substituters unless this is set
    # (otherwise builds fall back to compiling from source).
    accept-flake-config = true;
    extra-experimental-features = [
      "nix-command"
      "flakes"
    ];
    inherit (binaryCaches.nixSettings) substituters trusted-public-keys;
  };

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 7d";
    randomizedDelaySec = "45min";
  };

  nix.optimise = {
    automatic = true;
    dates = [ "weekly" ];
    randomizedDelaySec = "45min";
  };

  # Journals grew to 3–4 GB per host; cap them so rotation stays cheap on slow
  # disks (micros, rpi's SD card). nixpkgs-unstable replaced `extraConfig`
  # with `settings` (using the old option is an eval error there); rpi's
  # stable nixpkgs only has `extraConfig`.
  services.journald =
    if options.services.journald ? settings
    then { settings.Journal.SystemMaxUse = "1G"; }
    else { extraConfig = "SystemMaxUse=1G\n"; };

  # zram is compressed RAM, not disk: swapping to it is cheap and readahead is
  # wasted work. Kernel guidance for zram-only swap (Documentation/admin-guide/
  # sysctl/vm.rst) is swappiness > 100 and page-cluster 0.
  boot.kernel.sysctl = lib.mkIf config.zramSwap.enable {
    "vm.swappiness" = 180;
    "vm.page-cluster" = 0;
  };

  # Minimal system — no docs, no default packages
  documentation.enable = false;
  programs.command-not-found.enable = false;
  environment.defaultPackages = [ ];
  environment.systemPackages = [ ];

  # Shared user account
  users.mutableUsers = false;

  users.users.root = {
    hashedPassword = "!";
    openssh.authorizedKeys.keys = [ ];
  };

  users.users.duck = {
    isNormalUser = true;

    extraGroups = [
      "wheel"
      "networkmanager"
    ];

    hashedPassword = "!";

    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMDHy9Gc18Osi7HFBiUMm+Da9JQ95cU1a7dsmyJCY5s1 jesbin@Duck.local"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEDGmT5meeiDIK9c/W8imy++S7hb9TLBcHcPsWcml4D2 duck@Ducks-MacBook-Air.local"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHXD9NvwXKTrqrH2kZmuDkU4CeUEpf3e7JmWGze7E1HP jesbin@Jesbins-MacBook-Pro.local"
    ];
  };

  security.sudo.wheelNeedsPassword = false;
}
