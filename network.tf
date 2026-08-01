# Cluster network.
#
# Each node gets two adapters:
#   NIC1  host-only — stable node address; carries the Talos API (50000), the
#                     Kubernetes API (6443), etcd, and pod traffic
#   NIC2  NAT       — default route and DNS, so nodes can pull images
#
# The host-only segment has no route off-host, which is exactly why NIC2 exists.

resource "virtualbox_network" "talos" {
  name         = var.network_name
  network_cidr = var.network_cidr
  dhcp         = true

  # VirtualBox gives the host the network's lower bound, so the range starts at
  # the host address and the DHCP pool proper begins one above it.
  dhcp_lower_ip = local.host_ip
  dhcp_upper_ip = local.dhcp_upper_ip

  lifecycle {
    precondition {
      condition = alltrue([
        for n in local.nodes :
        parseint(split(".", n.ip)[3], 10) < var.dhcp_pool_start ||
        parseint(split(".", n.ip)[3], 10) > var.dhcp_pool_end
      ])
      error_message = <<-EOT
        Node addresses must sit outside the DHCP pool. Nodes hold a pool address only
        while in maintenance mode and then move to their static address, so an overlap
        risks DHCP handing a node's final address to a different node.
        Pool is ${local.dhcp_lower_ip}-${local.dhcp_upper_ip}; nodes are ${join(", ", [for n in local.nodes : n.ip])}.
      EOT
    }

    precondition {
      condition = alltrue([
        for n in local.nodes :
        parseint(split(".", n.ip)[3], 10) != var.host_ip_offset
      ])
      error_message = "A node address collides with the host's own address on this network (${local.host_ip})."
    }

    precondition {
      condition = !local.use_vip || (
        var.control_plane_vip_offset < var.dhcp_pool_start ||
        var.control_plane_vip_offset > var.dhcp_pool_end
      )
      error_message = <<-EOT
        The control-plane VIP (${local.control_plane_vip}) sits inside the DHCP pool
        (${local.dhcp_lower_ip}-${local.dhcp_upper_ip}). Talos assigns the VIP itself, so DHCP must never
        hand that address to anything else. Move control_plane_vip_offset outside the pool.
      EOT
    }

    precondition {
      condition     = var.dhcp_pool_start == var.host_ip_offset + 1 && var.dhcp_pool_start <= var.dhcp_pool_end
      error_message = "dhcp_pool_start must be exactly one above host_ip_offset (VirtualBox takes the lower bound for the host) and no greater than dhcp_pool_end."
    }
  }
}

# VirtualBox does not attach a usable DHCP server to a host-only network
# automatically — on macOS creating the network leaves `VBoxManage list
# dhcpservers` empty, and on Linux the provider scrubs the stale stock server
# VirtualBox pairs with vboxnet interfaces. One has to be added explicitly,
# bound to the network's *internal* name, which the provider exposes as
# `dhcp_network_name` ("hostonly-<name>" on macOS,
# "HostInterfaceNetworking-vboxnetN" on Linux/Windows).
#
# This server exists only to get nodes onto the network in maintenance mode.
# Their permanent addresses come from their machine config, because VirtualBox
# writes per-VM `--fixed-address` reservations but does not honour them on the
# macOS vmnet backend — nodes receive pool addresses in boot order regardless.
resource "null_resource" "dhcp_server" {
  triggers = {
    network   = virtualbox_network.talos.dhcp_network_name
    server_ip = local.dhcp_server_ip
    netmask   = local.netmask
    lower_ip  = local.dhcp_lower_ip
    upper_ip  = local.dhcp_upper_ip
  }

  depends_on = [virtualbox_network.talos]

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = <<-EOT
      set -euo pipefail

      # `dhcpserver add` fails when one already exists for this network and
      # `modify` fails when it does not, so try add and fall back to modify.
      if ! VBoxManage dhcpserver add \
            --network='${self.triggers.network}' \
            --server-ip='${local.dhcp_server_ip}' \
            --netmask='${local.netmask}' \
            --lower-ip='${local.dhcp_lower_ip}' \
            --upper-ip='${local.dhcp_upper_ip}' \
            --enable 2>/dev/null; then
        VBoxManage dhcpserver modify \
          --network='${self.triggers.network}' \
          --server-ip='${local.dhcp_server_ip}' \
          --netmask='${local.netmask}' \
          --lower-ip='${local.dhcp_lower_ip}' \
          --upper-ip='${local.dhcp_upper_ip}' \
          --enable
      fi

      # The host-only segment has no gateway and no resolver — those come from
      # NIC2's NAT. Suppress DHCP options 3 (router) and 6 (DNS) so this server
      # cannot install a competing default route or an unusable nameserver.
      VBoxManage dhcpserver modify \
        --network='${self.triggers.network}' \
        --global \
        --suppress-opt=3 \
        --suppress-opt=6

      echo "==> DHCP server ready on ${self.triggers.network}"
    EOT
  }

  provisioner "local-exec" {
    when        = destroy
    on_failure  = continue
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = "VBoxManage dhcpserver remove --network='${self.triggers.network}'"
  }
}
