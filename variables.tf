variable "cluster_name" {
  description = "Name of the Kubernetes cluster. Also used as the prefix for VM names."
  type        = string
  default     = "talos"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,30}[a-z0-9]$", var.cluster_name))
    error_message = "cluster_name must be lowercase alphanumeric with hyphens, 2-32 characters."
  }
}

variable "talos_version" {
  description = <<-EOT
    Talos release to run, matching a tag in bryanjbelanger/talos-virtualbox-vm.
    Determines which OVA is downloaded and converted into the golden VDI.
  EOT
  type        = string
  default     = "v1.13.7"

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.talos_version))
    error_message = "talos_version must be a semver tag such as \"v1.13.7\"."
  }
}

variable "image_dir" {
  description = <<-EOT
    Directory holding the downloaded OVA and the golden VDI cloned from it.
    Deliberately outside the Terraform state directory so `terraform destroy`
    leaves it intact and re-applies skip the ~205 MB download.
  EOT
  type        = string
  default     = "~/.talos-images"
}

variable "ova_sha256" {
  description = <<-EOT
    Optional SHA256 of the downloaded OVA. The release publishes no .mf manifest
    or checksum sidecar, so this is the only way to pin the image's integrity.
    Leave empty to skip the check — the archive is still validated structurally.
  EOT
  type        = string
  default     = ""

  validation {
    condition     = var.ova_sha256 == "" || can(regex("^[a-fA-F0-9]{64}$", var.ova_sha256))
    error_message = "ova_sha256 must be empty or a 64-character hex SHA256 digest."
  }
}

variable "output_dir" {
  description = "Directory where talosconfig and kubeconfig are written."
  type        = string
  default     = "./_out"
}

# ---------------------------------------------------------------------------
# Networking
# ---------------------------------------------------------------------------

variable "network_name" {
  description = "Name of the VirtualBox host-only network carrying cluster traffic."
  type        = string
  default     = "talos-net"
}

variable "network_cidr" {
  description = <<-EOT
    Host-only subnet. Addresses are derived from this by offset:
    .2 DHCP server, .11+ control plane, .21+ workers, .100 host, .101-.199 DHCP pool.

    Node addresses are static and assigned by Talos itself. The DHCP pool is
    deliberately a separate range that nodes only occupy transiently, before
    their machine config lands.
  EOT
  type        = string
  default     = "192.168.56.0/24"

  validation {
    condition     = can(cidrhost(var.network_cidr, 0))
    error_message = "network_cidr must be valid CIDR notation, e.g. \"192.168.56.0/24\"."
  }
}

variable "host_ip_offset" {
  description = <<-EOT
    Host offset the host itself takes on the host-only network. VirtualBox
    assigns the host the network's lower bound, so this doubles as the floor of
    the host-only range and must sit just below the DHCP pool.
  EOT
  type        = number
  default     = 100
}

variable "dhcp_pool_start" {
  description = <<-EOT
    Host offset of the first DHCP pool address. Nodes only hold a pool address
    while in maintenance mode, before their static address is configured, so
    this range must not overlap the node offsets.
  EOT
  type        = number
  default     = 101
}

variable "dhcp_pool_end" {
  description = "Host offset of the last DHCP pool address."
  type        = number
  default     = 199
}

# ---------------------------------------------------------------------------
# Node counts and sizing
#
# Defaults follow Talos' *recommended* requirements:
#   control plane  4 cores / 4 GiB / 100 GiB
#   worker         2 cores / 2 GiB / 100 GiB
# https://docs.siderolabs.com/talos/v1.13/getting-started/system-requirements
#
# To drop to the *minimum* tier instead: control plane 2/2048, worker 1/1024,
# and disk_size_mb 10240.
# ---------------------------------------------------------------------------

variable "control_plane_count" {
  description = "Number of control-plane nodes. Use an odd number; 3 gives a real etcd quorum."
  type        = number
  default     = 1

  validation {
    condition     = var.control_plane_count >= 1 && var.control_plane_count % 2 == 1
    error_message = "control_plane_count must be a positive odd number so etcd can form a quorum."
  }
}

variable "worker_count" {
  description = "Number of worker nodes."
  type        = number
  default     = 2

  validation {
    condition     = var.worker_count >= 0
    error_message = "worker_count cannot be negative."
  }
}

variable "control_plane_ip_offset" {
  description = "Host offset of the first control-plane node (.11 by default)."
  type        = number
  default     = 11
}

variable "control_plane_vip_offset" {
  description = <<-EOT
    Host offset of the shared control-plane VIP (.5 by default), used as the
    cluster endpoint only when control_plane_count > 1. Talos elects the VIP
    holder through etcd, so a single-node control plane does not need one and
    addresses the node directly instead. Must sit outside the DHCP pool.
  EOT
  type        = number
  default     = 5
}

variable "worker_ip_offset" {
  description = "Host offset of the first worker node (.21 by default)."
  type        = number
  default     = 21
}

variable "control_plane_cpus" {
  description = "vCPUs per control-plane node."
  type        = number
  default     = 4
}

variable "control_plane_memory" {
  description = "RAM in MB per control-plane node."
  type        = number
  default     = 4096
}

variable "worker_cpus" {
  description = "vCPUs per worker node."
  type        = number
  default     = 2
}

variable "worker_memory" {
  description = "RAM in MB per worker node."
  type        = number
  default     = 2048
}

variable "node_boot_timeout_seconds" {
  description = "How long to wait for a node's Talos API to answer on its pinned address before failing."
  type        = number
  default     = 300
}

variable "disk_size_mb" {
  description = <<-EOT
    System disk size in MB, applied to the golden VDI and inherited by every
    node clone. Talos grows its EPHEMERAL partition to fill the disk on first
    boot. VDIs are sparse, so the nominal size costs little real disk.
  EOT
  type        = number
  default     = 102400
}
