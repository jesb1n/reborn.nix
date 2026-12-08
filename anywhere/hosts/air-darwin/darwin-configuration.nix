{ pkgs, inputs, ... }:

{
  determinateNix = {
    customSettings.trusted-users = [ "root" "duck" ];
    determinateNixd.garbageCollector.strategy = "automatic";
    distributedBuilds = true;
    buildMachines = [
      {
        hostName = "nuc7i3";
        sshUser = "duck";
        protocol = "ssh-ng";
        sshKey = "/etc/nix/fleet-builder-key";
        systems = [ "x86_64-linux" ];
        maxJobs = 4;
        speedFactor = 2;
      }
      {
        hostName = "oracle-eu-arm1";
        sshUser = "duck";
        protocol = "ssh-ng";
        sshKey = "/etc/nix/fleet-builder-key";
        systems = [ "aarch64-linux" ];
        maxJobs = 2;
        supportedFeatures = [ "big-parallel" "benchmark" ];
      }
    ];
  };

  programs.ssh.knownHosts = {
    nuc7i3 = {
      hostNames = [ "nuc7i3" "100.119.33.56" ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIClVAFhDx8/JTVtA1kVhPAOOdC96f3w7CAvd9ZsAYW4r";
    };
    oracle-eu-arm1 = {
      hostNames = [ "oracle-eu-arm1" "100.84.230.4" ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH5SbCYGZ0lxUm7tCJa8eJNtCcTPNZxJRNPFpxaoS37D";
    };
  };

  # Dedicated builder key, authorized only for `nix-daemon --stdio` on the
  # builder hosts (profiles/nix-builder.nix). Generate it once with
  # `ssh-keygen -t ed25519 -N "" -f ~/.ssh/nix-builder_ed25519` and add the
  # .pub to that profile.
  system.activationScripts.postActivation.text = ''
    if [ -f /Users/duck/.ssh/nix-builder_ed25519 ]; then
      install -m 600 -o root -g wheel /Users/duck/.ssh/nix-builder_ed25519 /etc/nix/fleet-builder-key
    fi
  '';

  networking = {
    hostName = "air-darwin";
    computerName = "air-darwin";
    localHostName = "air-darwin";
    applicationFirewall = {
      enable = true;
      enableStealthMode = true;
    };
  };

  time.timeZone = "Asia/Calcutta";

  security.pam.services.sudo_local.touchIdAuth = true;

  system.defaults = {
    dock = {
      autohide = true;
      magnification = true;
      largesize = 57;
      tilesize = 44;
    };
    finder.FXPreferredViewStyle = "clmv";
    trackpad.Clicking = true;
    NSGlobalDomain.AppleInterfaceStyle = "Dark";
  };

  fonts.packages = [ pkgs.nerd-fonts.meslo-lg ];

  nix-homebrew = {
    enable = true;
    user = "duck";
    mutableTaps = false;
    taps = {
      "homebrew/homebrew-core" = inputs.homebrew-core;
      "homebrew/homebrew-cask" = inputs.homebrew-cask;
    };
  };

  homebrew = {
    enable = true;
    casks = [
      "aside"
      "bitwarden"
      "claude"
      "claude-code"
      "maccy"
      "orbstack"
      "spotify"
      "tailscale-app"
      "transmission"
      "visual-studio-code"
      "warp"
      "whatsapp"
      "zen"
    ];
  };

  documentation.enable = false;
  system.primaryUser = "duck";
  system.stateVersion = 7;
}
