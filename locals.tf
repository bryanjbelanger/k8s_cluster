locals {
  # ---------------------------------------------------------------------------
  # Paths
  # ---------------------------------------------------------------------------
  image_dir  = pathexpand(var.image_dir)
  output_dir = pathexpand(var.output_dir)

  # The Talos providers want a version *contract* (major.minor, e.g. "v1.13"),
  # not the full patch version used for the image download.
  talos_contract = join(".", slice(split(".", var.talos_version), 0, 2))

  ova_name = "talos-${var.talos_version}-amd64.ova"
  ova_path = "${local.image_dir}/${local.ova_name}"
  ova_url  = "https://github.com/bryanjbelanger/talos-virtualbox-vm/releases/download/${var.talos_version}/${local.ova_name}"
  vdi_path = "${local.image_dir}/talos-${var.talos_version}-amd64.vdi"

  # ---------------------------------------------------------------------------
  # Networking
  #
  # `virtualbox_network` creates the host-only network, but VirtualBox does not
  # attach a DHCP server to one automatically — that is added separately in
  # network.tf, bound to the network's *internal* name. That name is
  # backend-specific ("hostonly-<name>" on macOS, "HostInterfaceNetworking-
  # vboxnetN" on Linux/Windows), so it comes from the provider's computed
  # `dhcp_network_name` attribute rather than being derived here.
  # ---------------------------------------------------------------------------
  netmask        = cidrnetmask(var.network_cidr)
  network_prefix = split("/", var.network_cidr)[1]

  # VirtualBox hands the host the host-only network's lower bound, so the
  # network starts at the host address and the DHCP pool begins after it.
  host_ip        = cidrhost(var.network_cidr, var.host_ip_offset)
  dhcp_server_ip = cidrhost(var.network_cidr, 2)
  dhcp_lower_ip  = cidrhost(var.network_cidr, var.dhcp_pool_start)
  dhcp_upper_ip  = cidrhost(var.network_cidr, var.dhcp_pool_end)

  control_plane_vip = cidrhost(var.network_cidr, var.control_plane_vip_offset)

  # ---------------------------------------------------------------------------
  # Nodes
  #
  # Node addresses are static and assigned by Talos itself, not by DHCP.
  # VirtualBox's DHCP server accepts per-VM `--fixed-address` reservations but
  # does not honour them on macOS's vmnet backend — nodes get pool addresses in
  # boot order regardless — so reservations cannot be relied on for stable
  # addressing.
  #
  # Instead each node boots into maintenance mode on a throwaway pool address,
  # is located by MAC (scripts/discover-node-ip.py), and its machine config
  # pins the final address to that MAC. See talos.tf.
  # ---------------------------------------------------------------------------
  control_plane_nodes = {
    for i in range(var.control_plane_count) :
    "${var.cluster_name}-cp-${i + 1}" => {
      role   = "controlplane"
      ip     = cidrhost(var.network_cidr, var.control_plane_ip_offset + i)
      cpus   = var.control_plane_cpus
      memory = var.control_plane_memory
    }
  }

  worker_nodes = {
    for i in range(var.worker_count) :
    "${var.cluster_name}-worker-${i + 1}" => {
      role   = "worker"
      ip     = cidrhost(var.network_cidr, var.worker_ip_offset + i)
      cpus   = var.worker_cpus
      memory = var.worker_memory
    }
  }

  nodes = merge(local.control_plane_nodes, local.worker_nodes)

  control_plane_ips = [for n in local.control_plane_nodes : n.ip]
  worker_ips        = [for n in local.worker_nodes : n.ip]

  # The first control-plane node is the one etcd is bootstrapped on and the one
  # talosctl/kubectl are pointed at.
  first_control_plane_ip = local.control_plane_ips[0]

  # A multi-node control plane fronts itself with a shared VIP so the endpoint
  # survives losing any single node. A single node has nothing to fail over to,
  # so it is addressed directly.
  use_vip          = var.control_plane_count > 1
  cluster_vip      = local.use_vip ? local.control_plane_vip : local.first_control_plane_ip
  cluster_endpoint = "https://${local.cluster_vip}:6443"
}
