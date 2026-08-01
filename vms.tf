# Cluster nodes.
#
# Every node's disk is a clone of the golden Talos VDI, so all three boot an
# already-installed Talos with no machine config — landing in maintenance mode
# on a DHCP pool address, where talos.tf finds them and gives them their real
# identity and static address.

resource "virtualbox_vm" "node" {
  for_each = local.nodes

  name    = each.key
  os_type = "Linux_64"
  cpus    = each.value.cpus
  memory  = each.value.memory
  vram    = 16

  # Cloned per VM with a fresh UUID, so all nodes share one source image
  # without ever writing to it.
  disk_image = local.vdi_path

  # Adapter order is load-bearing. NIC1 becomes enp0s3 and carries the node's
  # static address; NIC2 becomes enp0s8 and supplies the only default route,
  # which the host-only segment cannot.
  #
  # The attachment type and network identifier differ per host OS (hostonlynet
  # + network name on macOS, hostonly + vboxnetN interface on Linux/Windows),
  # so both come from the network resource's computed attributes.
  network_adapter {
    type         = virtualbox_network.talos.adapter_type
    network_name = virtualbox_network.talos.adapter_network
    nic_type     = "virtio"
  }

  network_adapter {
    type = "nat"
  }

  # Started separately, once the network and its DHCP server are known good.
  start_on_create = false

  depends_on = [null_resource.talos_image]
}

resource "null_resource" "start_node" {
  for_each = local.nodes

  triggers = {
    vm      = each.key
    vm_uuid = virtualbox_vm.node[each.key].uuid
  }

  depends_on = [null_resource.dhcp_server]

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      if VBoxManage list runningvms | grep -q '"${each.key}"'; then
        echo "==> ${each.key} already running"
      else
        echo "==> starting ${each.key}"
        VBoxManage startvm '${each.key}' --type headless
      fi
    EOT
  }

  provisioner "local-exec" {
    when        = destroy
    on_failure  = continue
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = "VBoxManage controlvm '${self.triggers.vm}' poweroff || true"
  }
}

# Find each node on the network by MAC.
#
# The address cannot be predicted: VirtualBox accepts per-VM DHCP reservations
# but ignores them on the macOS vmnet backend, handing out pool addresses in
# boot order instead. The MAC, however, is stable and readable from the VM, so
# that is what the node is identified by.
data "external" "node_address" {
  for_each = local.nodes

  program = ["python3", "${path.module}/scripts/discover-node-ip.py"]

  query = {
    node_name  = each.key
    mac        = virtualbox_vm.node[each.key].network_adapter[0].mac_address
    static_ip  = each.value.ip
    pool_start = local.dhcp_lower_ip
    pool_end   = local.dhcp_upper_ip
    timeout    = tostring(var.node_boot_timeout_seconds)
  }

  depends_on = [null_resource.start_node]
}

# Once the machine config lands, each node drops its pool address and comes back
# on its static one. Gate everything downstream on that transition actually
# completing, so bootstrap never races a node that is still moving.
resource "null_resource" "wait_for_static_ip" {
  for_each = local.nodes

  triggers = {
    vm = each.key
    ip = each.value.ip
  }

  depends_on = [
    talos_machine_configuration_apply.controlplane,
    talos_machine_configuration_apply.worker,
  ]

  provisioner "local-exec" {
    command     = "${path.module}/scripts/wait-for-talos.sh"
    interpreter = ["/usr/bin/env", "bash"]

    environment = {
      NODE_NAME       = each.key
      NODE_IP         = each.value.ip
      TIMEOUT_SECONDS = tostring(var.node_boot_timeout_seconds)
    }
  }
}
