# Talos cluster configuration and bootstrap.
#
# Nodes boot an already-installed Talos with no machine config, so they sit in
# maintenance mode on a throwaway DHCP address until the configuration below is
# applied. That configuration is also what gives each node its permanent static
# address — DHCP reservations are not usable here (see locals.tf).

resource "talos_machine_secrets" "this" {
  talos_version = local.talos_contract
}

data "talos_client_configuration" "this" {
  cluster_name         = var.cluster_name
  client_configuration = talos_machine_secrets.this.client_configuration
  nodes                = [for n in local.nodes : n.ip]
  endpoints            = local.control_plane_ips
}

locals {
  # Both adapters run DHCP initially, and NIC2's NAT address is identical on
  # every node (10.0.3.15). Left alone, the kubelet and etcd could advertise
  # that address and the cluster would collapse into nodes that all claim to be
  # each other. Pinning both to the host-only subnet keeps them distinguishable.
  common_patch = yamlencode({
    machine = {
      install = {
        disk = "/dev/sda"
      }
      kubelet = {
        nodeIP = {
          validSubnets = [var.network_cidr]
        }
      }
    }
  })

  control_plane_patch = yamlencode({
    cluster = {
      # etcd peers must find each other on the host-only subnet for the same
      # reason the kubelet must.
      etcd = {
        advertisedSubnets = [var.network_cidr]
      }
      apiServer = {
        certSANs = distinct(concat(local.control_plane_ips, [local.cluster_vip]))
      }
      # With no workers there is nowhere else for pods to run, so the control
      # plane has to accept them.
      allowSchedulingOnControlPlanes = var.worker_count == 0

      network = {
        cni = {
          name = "flannel"
          flannel = {
            # Flannel picks its VXLAN endpoint from the default-route interface,
            # which here is NIC2 — and NIC2 is NAT, so it is 10.0.3.15 on every
            # node. Left alone, all three nodes annotate themselves with the
            # same public-ip and every VXLAN tunnel points at an address each
            # node resolves to itself: cross-node pod traffic silently blackholes
            # while same-node traffic keeps working.
            #
            # This is the kubelet/etcd problem above in a third place, so it gets
            # the same answer — pin flannel to the host-only subnet. The
            # interface is selected by reachability rather than by name because
            # names depend on PCI enumeration; the host's own address is used
            # simply as a stable address that is always on that subnet and never
            # a node.
            extraArgs = ["--iface-can-reach=${local.host_ip}"]

            # Flannel does not implement NetworkPolicy on its own, so without
            # this a NetworkPolicy is accepted by the API server and then
            # silently never enforced. CIS 5.3.1 asks for a CNI that supports
            # them; this deploys kube-network-policies alongside flannel.
            kubeNetworkPoliciesEnabled = true
          }
        }
      }
    }
  })

  # Per-node network identity. The interface is selected by MAC rather than by
  # name because names depend on PCI enumeration, and by MAC rather than by DHCP
  # reservation because VirtualBox ignores reservations on the macOS vmnet
  # backend. The MAC is the one identifier that is both stable and observable.
  #
  # A multi-node control plane additionally shares a VIP on the same interface;
  # Talos elects its holder through etcd. A single control-plane node has
  # nothing to fail over to, so it is addressed directly and gets no VIP.
  node_network_patch = {
    for name, node in local.nodes : name => yamlencode({
      machine = {
        network = {
          interfaces = [
            merge(
              {
                deviceSelector = {
                  hardwareAddr = lower(join(":", regexall("..", virtualbox_vm.node[name].network_adapter[0].mac_address)))
                }
                addresses = ["${node.ip}/${local.network_prefix}"]
                dhcp      = false
              },
              local.use_vip && node.role == "controlplane" ? {
                vip = { ip = local.control_plane_vip }
              } : {}
            )
          ]
        }
      }
    })
  }

  # Talos 1.13 carries the hostname in its own HostnameConfig document, which
  # defaults to `auto: stable`. Setting machine.network.hostname in v1alpha1
  # instead is rejected outright ("static hostname is already set in v1alpha1
  # config"), so the auto mode has to be turned off in that document and the
  # name given there — which is also what makes Kubernetes node names match the
  # VM names.
  node_hostname_patch = {
    for name, node in local.nodes : name => yamlencode({
      apiVersion = "v1alpha1"
      kind       = "HostnameConfig"
      auto       = "off"
      hostname   = name
    })
  }
}

data "talos_machine_configuration" "controlplane" {
  cluster_name     = var.cluster_name
  cluster_endpoint = local.cluster_endpoint
  machine_type     = "controlplane"
  machine_secrets  = talos_machine_secrets.this.machine_secrets
  talos_version    = local.talos_contract
  config_patches = [
    local.common_patch,
    local.control_plane_patch,
    local.hardening_patch,
    local.hardening_control_plane_patch,
  ]
}

data "talos_machine_configuration" "worker" {
  cluster_name     = var.cluster_name
  cluster_endpoint = local.cluster_endpoint
  machine_type     = "worker"
  machine_secrets  = talos_machine_secrets.this.machine_secrets
  talos_version    = local.talos_contract
  config_patches   = [local.common_patch, local.hardening_patch]
}

resource "talos_machine_configuration_apply" "controlplane" {
  for_each = local.control_plane_nodes

  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.controlplane.machine_configuration
  config_patches = [
    local.node_network_patch[each.key],
    local.node_hostname_patch[each.key],
  ]

  # On the first apply this is the maintenance-mode address the node was
  # discovered on; afterwards the discovery script finds the node already at its
  # static address and returns that instead, so this follows the node.
  node     = data.external.node_address[each.key].result.ip
  endpoint = data.external.node_address[each.key].result.ip

  lifecycle {
    # `node`/`endpoint` are deliberately *not* ignored here. Pinning them to the
    # value captured on create freezes them at a maintenance-mode pool address
    # that stops existing the moment the node takes its static one, so every
    # later config change fails with "host is down" and the cluster can only be
    # reconfigured by rebuilding it. Letting them track discovery costs a
    # one-time in-place update after the first apply, and in exchange machine
    # config becomes editable on a running cluster.
    replace_triggered_by = [virtualbox_vm.node[each.key]]
  }
}

resource "talos_machine_configuration_apply" "worker" {
  for_each = local.worker_nodes

  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.worker.machine_configuration
  config_patches = [
    local.node_network_patch[each.key],
    local.node_hostname_patch[each.key],
  ]

  node     = data.external.node_address[each.key].result.ip
  endpoint = data.external.node_address[each.key].result.ip

  lifecycle {
    # See the control-plane resource above for why node/endpoint are not ignored.
    replace_triggered_by = [virtualbox_vm.node[each.key]]
  }
}

# Bring up etcd. Runs against the first control-plane node only — bootstrapping
# more than once would create competing clusters.
resource "talos_machine_bootstrap" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = local.first_control_plane_ip
  endpoint             = local.first_control_plane_ip

  depends_on = [null_resource.wait_for_static_ip]
}

resource "talos_cluster_kubeconfig" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = local.first_control_plane_ip
  endpoint             = local.first_control_plane_ip

  depends_on = [talos_machine_bootstrap.this]
}

# Blocks until every node reports healthy, so a successful apply means a usable
# cluster rather than merely a created one.
data "talos_cluster_health" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  control_plane_nodes  = local.control_plane_ips
  worker_nodes         = local.worker_ips
  endpoints            = local.control_plane_ips

  timeouts = {
    read = "10m"
  }

  depends_on = [talos_cluster_kubeconfig.this]
}

# ---------------------------------------------------------------------------
# Credentials on disk
# ---------------------------------------------------------------------------

resource "local_sensitive_file" "talosconfig" {
  content         = data.talos_client_configuration.this.talos_config
  filename        = "${local.output_dir}/talosconfig"
  file_permission = "0600"
}

resource "local_sensitive_file" "kubeconfig" {
  content         = talos_cluster_kubeconfig.this.kubeconfig_raw
  filename        = "${local.output_dir}/kubeconfig"
  file_permission = "0600"
}
