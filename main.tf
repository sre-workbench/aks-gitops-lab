locals {
  tags = {
    env        = "lab"
    purpose    = "aks-lab"
    managed_by = "opentofu"
    lifecycle  = "destroy-after-session"
  }
}

resource "azurerm_resource_group" "lab" {
  name     = "rg-${var.name}"
  location = var.location
  tags     = local.tags
}

resource "azurerm_kubernetes_cluster" "lab" {
  # Checkov findings accepted on purpose for a short-lived, single-node lab (see README, "Security scan"):
  # checkov:skip=CKV_AZURE_115: private cluster needs a VPN or bastion; API is limited to one /32 and Entra ID instead
  # checkov:skip=CKV_AZURE_170: paid SLA tier is not needed for a lab that runs only during a session
  # checkov:skip=CKV_AZURE_4: Log Analytics is billed per GB; the cluster is destroyed after each session
  # checkov:skip=CKV_AZURE_117: platform-managed keys already encrypt disks; a customer key needs Key Vault and a disk encryption set
  # checkov:skip=CKV_AZURE_226: Standard_D2s_v7 has no local disk, so an ephemeral OS disk is not possible on this size
  # checkov:skip=CKV_AZURE_232: one node pool only; tainting it for system pods would leave no node for workloads
  # checkov:skip=CKV_AZURE_116: Pod Security Admission (restricted) is used instead of the Azure Policy add-on on one small node
  # checkov:skip=CKV_AZURE_172: the Key Vault Secrets Store CSI driver is not used
  name                = var.name
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  node_resource_group = "rg-${var.name}-nodes"
  dns_prefix          = var.name
  kubernetes_version  = var.kubernetes_version
  sku_tier            = "Free"
  tags                = local.tags

  # Stay on the latest patch of the chosen minor version, and keep the node image current.
  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  default_node_pool {
    # tflint-ignore: azurerm_kubernetes_cluster_default_node_pool_invalid_vm_size # ruleset v0.33.0 predates Standard_D2s_v7; Azure accepted this size on 2026-12-18
    vm_size                     = var.node_vm_size
    name                        = "system"
    node_count                  = 1
    os_sku                      = "AzureLinux"
    os_disk_size_gb             = 30
    max_pods                    = 110
    host_encryption_enabled     = true
    temporary_name_for_rotation = "tmpsystem"
    tags                        = local.tags

    upgrade_settings {
      max_surge = "10%"
    }
  }

  node_provisioning_profile {
    mode               = "Manual"
    default_node_pools = "Auto"
  }

  identity {
    type = "SystemAssigned"
  }

  # Sign-in with Entra ID, permissions as Azure roles, no shared admin certificate.
  local_account_disabled = true

  azure_active_directory_role_based_access_control {
    tenant_id          = data.azurerm_client_config.current.tenant_id
    azure_rbac_enabled = true
  }

  # Only your own public address may reach the Kubernetes API.
  api_server_access_profile {
    authorized_ip_ranges = [var.api_allowed_cidr]
  }

  # Apps get Azure access through federated identity, no stored secrets.
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  # No remote command execution through the Azure API.
  run_command_enabled = false

  # Remove unused, possibly vulnerable images from the node.
  image_cleaner_enabled        = true
  image_cleaner_interval_hours = 48

  # Azure CNI overlay with the Cilium data plane and network policies.
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"
  }
}

# Lets you administer the cluster with your own Entra identity.
resource "azurerm_role_assignment" "me_cluster_admin" {
  scope                = azurerm_kubernetes_cluster.lab.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}
