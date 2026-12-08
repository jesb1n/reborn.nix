# profiles/nix-builder.nix — accept distributed Nix builds from the operator Macs
#
# Imported by the hosts registered as remote builders in the Macs'
# /etc/nix/machines (oracle-eu-arm1 for aarch64-linux, nuc7i3 for
# x86_64-linux). Keep that list and `builderHosts` in
# tests/fleet-invariants.nix in sync.
#
# Each Mac's nix-daemon offloads as root with its own dedicated key
# (/etc/nix/fleet-builder-key, copied from ~/.ssh/nix-builder_ed25519 by the
# Mac's postActivation). The key may only run `nix-daemon --stdio`, which is
# all ssh-ng:// needs: no shell, no forwarding. Operator logins use the
# separate keys in profiles/base.nix.
{ ... }:

let
  builderKeys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIRW5czKrrKY3NTYJ8wD4hkTObbqwSub/pDgk9pO03v5 nix-builder@pro-darwin"
    # air-darwin: generate ~/.ssh/nix-builder_ed25519 there and add its .pub here.
  ];
in
{
  users.users.duck.openssh.authorizedKeys.keys =
    map (key: ''restrict,command="/run/current-system/sw/bin/nix-daemon --stdio" ${key}'') builderKeys;
}
