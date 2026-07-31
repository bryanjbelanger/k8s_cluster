# Golden Talos disk image.
#
# Built once and shared by every node — each VM's disk is a clone of this VDI.
# It lives outside the Terraform working directory (see var.image_dir), so
# `terraform destroy` leaves it in place and later applies skip the ~205 MB
# download entirely.

resource "null_resource" "talos_image" {
  triggers = {
    talos_version = var.talos_version
    vdi_path      = local.vdi_path
    disk_size_mb  = tostring(var.disk_size_mb)
    ova_sha256    = var.ova_sha256
    script        = filesha256("${path.module}/scripts/prepare-image.sh")
  }

  provisioner "local-exec" {
    command     = "${path.module}/scripts/prepare-image.sh"
    interpreter = ["/usr/bin/env", "bash"]

    environment = {
      IMAGE_DIR    = local.image_dir
      OVA_URL      = local.ova_url
      OVA_PATH     = local.ova_path
      VDI_PATH     = local.vdi_path
      DISK_SIZE_MB = tostring(var.disk_size_mb)
      OVA_SHA256   = var.ova_sha256
    }
  }
}
