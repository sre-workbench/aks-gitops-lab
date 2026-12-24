output "resource_group" {
  description = "Resource group of the cluster."
  value       = azurerm_resource_group.lab.name
}

output "node_resource_group" {
  description = "Resource group AKS creates for the node and its network parts."
  value       = azurerm_kubernetes_cluster.lab.node_resource_group
}

output "cluster_name" {
  description = "Name of the AKS cluster."
  value       = azurerm_kubernetes_cluster.lab.name
}

output "oidc_issuer_url" {
  description = "OIDC issuer for workload identity federation."
  value       = azurerm_kubernetes_cluster.lab.oidc_issuer_url
}
