# profiles/k3s-agent-tiny.nix — k3s agent role for the 1 GB Oracle micro nodes.
#
# Layers tiny-specific constraints on top of the generic agent profile:
#   * --kubelet-arg=max-pods=10 (kubelet defaults to 110, way too many for 1 GB RAM)
#   * zramSwap at 50 % so OOMs don't take the node down before workloads
#
# The "tiny=true:NoSchedule" taint is applied out-of-band with kubectl after
# the node first registers — see MAINTENANCE.md "Tiny worker notes".
{ ... }:
{
  imports = [ ./k3s-agent.nix ];

  services.k3s.extraFlags = [
    "--kubelet-arg=max-pods=10"
    # k3s-agent, containerd, tailscaled and systemd use ~400 MiB of the
    # 954 MiB (measured 2026-12-08), plus Garage (profiles/garage.nix, capped
    # at 256M, ~160M typical). Reserve it so the scheduler only offers what is
    # really free (~350 MiB allocatable) and the node is not pushed into the
    # kernel OOM killer.
    "--kubelet-arg=system-reserved=memory=500Mi"
    "--kubelet-arg=eviction-hard=memory.available<100Mi"
  ];

  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };
}
