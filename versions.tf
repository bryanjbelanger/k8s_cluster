terraform {
  required_version = ">= 1.8"

  required_providers {
    # Published to the OpenTofu registry, which tracks the provider's releases;
    # the Terraform registry lags behind. Driving this project with `tofu`
    # rather than `terraform` is what resolves this to the current version.
    virtualbox = {
      source  = "bryanjbelanger/virtualbox"
      version = "~> 2.3" # cross-platform host-only networking (adapter_type, dhcp_network_name)
    }

    talos = {
      source  = "siderolabs/talos"
      version = "~> 0.11"
    }

    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }

    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }

    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

provider "virtualbox" {
  # VBoxManage is resolved from PATH. Set vboxmanage_path if yours lives
  # somewhere unusual.
}

provider "talos" {}
