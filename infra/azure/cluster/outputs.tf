output "cluster_name" {
  value = azurerm_kubernetes_cluster.lab.name
}

output "expires_at" {
  value = var.expires_at
}

output "kubeconfig_command" {
  value = "az aks get-credentials --resource-group ${azurerm_resource_group.lab.name} --name ${azurerm_kubernetes_cluster.lab.name} --overwrite-existing && kubelogin convert-kubeconfig -l azurecli"
}
