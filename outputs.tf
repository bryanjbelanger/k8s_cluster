output "cluster_name" {
  description = "Name of the Kubernetes cluster."
  value       = var.cluster_name
}

output "cluster_endpoint" {
  description = "Kubernetes API endpoint."
  value       = local.cluster_endpoint
}

output "control_plane_nodes" {
  description = "Control-plane node names mapped to their host-only addresses."
  value       = { for name, n in local.control_plane_nodes : name => n.ip }
}

output "worker_nodes" {
  description = "Worker node names mapped to their host-only addresses."
  value       = { for name, n in local.worker_nodes : name => n.ip }
}

output "talosconfig_path" {
  description = "Path to the generated talosconfig."
  value       = local_sensitive_file.talosconfig.filename
}

output "kubeconfig_path" {
  description = "Path to the generated kubeconfig."
  value       = local_sensitive_file.kubeconfig.filename
}

output "talosconfig" {
  description = "Generated Talos client configuration."
  value       = data.talos_client_configuration.this.talos_config
  sensitive   = true
}

output "kubeconfig" {
  description = "Generated Kubernetes client configuration."
  value       = talos_cluster_kubeconfig.this.kubeconfig_raw
  sensitive   = true
}

output "next_steps" {
  description = "Commands for talking to the cluster."
  value       = <<-EOT
    export TALOSCONFIG=${abspath(local.output_dir)}/talosconfig
    export KUBECONFIG=${abspath(local.output_dir)}/kubeconfig

    talosctl -n ${local.first_control_plane_ip} health
    kubectl get nodes -o wide
  EOT
}
