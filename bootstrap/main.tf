locals {
  tags = {
    env        = "lab"
    purpose    = "aks-lab-state"
    managed_by = "opentofu"
    lifecycle  = "keep"
  }

  # Globally unique, stable name. Derived with a one-way hash, so it reveals nothing about the subscription.
  account_name = "akslabstate${substr(sha1(data.azurerm_client_config.current.subscription_id), 0, 10)}"
  vault_name   = "kv-akslab-${substr(sha1(data.azurerm_client_config.current.subscription_id), 0, 10)}"
}

resource "azurerm_resource_group" "state" {
  name     = "rg-aks-lab-state"
  location = var.location
  tags     = local.tags
}

# Nobody can delete the state resource group (or anything in it) without removing this lock first.
resource "azurerm_management_lock" "state" {
  name       = "keep-aks-lab-state"
  scope      = azurerm_resource_group.state.id
  lock_level = "CanNotDelete"
  notes      = "Holds the OpenTofu state of aks-lab. Remove this lock on purpose before deleting."
}

resource "azurerm_storage_account" "state" {
  # Checkov findings accepted on purpose for a few KB of encrypted lab state (see README, "Remote state"):
  # checkov:skip=CKV_AZURE_59: public endpoint on purpose; access needs Entra ID and a role, keys are disabled
  # checkov:skip=CKV2_AZURE_33: a private endpoint needs a VNet and self-hosted runners, billed monthly
  # checkov:skip=CKV2_AZURE_1: platform-managed keys encrypt at rest; the state is also encrypted client-side
  # checkov:skip=CKV_AZURE_206: one region is enough for lab state; versioning and soft delete cover mistakes
  # checkov:skip=CKV_AZURE_33: no queues are used, so there is no queue logging to enable
  # checkov:skip=CKV2_AZURE_41: no SAS tokens can exist, because shared keys are disabled
  # checkov:skip=CKV_AZURE_43: the name is computed (akslabstate + 10 hex = 21 lowercase characters); Checkov cannot evaluate it
  name                     = local.account_name
  resource_group_name      = azurerm_resource_group.state.name
  location                 = azurerm_resource_group.state.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = "LRS"
  tags                     = local.tags

  # Identity only: no account keys, no anonymous access, no local (SFTP) users.
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  allow_nested_items_to_be_public = false
  local_user_enabled              = false

  # Transport and encryption.
  https_traffic_only_enabled        = true
  min_tls_version                   = "TLS1_2"
  infrastructure_encryption_enabled = true
  cross_tenant_replication_enabled  = false

  # Reachable from your laptop and from CI runners; who may read is decided by Entra ID roles.
  public_network_access = "Enabled"

  # OpenTofu refuses to destroy this account; the delete lock does the same in Azure.
  lifecycle {
    prevent_destroy = true
  }

  # A damaged or deleted state file can be recovered.
  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 30
    }

    container_delete_retention_policy {
      days = 30
    }
  }
}

resource "azurerm_storage_container" "tfstate" {
  # checkov:skip=CKV2_AZURE_21: blob read logging needs Log Analytics (billed per GB); access is identity-only
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"

  lifecycle {
    prevent_destroy = true
  }
}

# Only you may read and write the state. The CI identity gets read access in a later step.
resource "azurerm_role_assignment" "me_state" {
  scope                = azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}

# ---- State encryption key (Azure Key Vault) ----
# OpenTofu's azure_vault key provider uses this key, through Entra ID, to protect the key that encrypts the state.
# No passphrase is needed for the main configuration; CI will get "use the key" rights only.
resource "azurerm_key_vault" "state" {
  # Checkov findings accepted on purpose (see README, "State encryption key"):
  # checkov:skip=CKV_AZURE_109: network rules stay open so CI runners can reach it; access needs Entra ID and a role
  # checkov:skip=CKV_AZURE_189: public endpoint on purpose, for the same reason
  # checkov:skip=CKV2_AZURE_32: a private endpoint needs a VNet and self-hosted runners, billed monthly
  name                          = local.vault_name
  location                      = azurerm_resource_group.state.location
  resource_group_name           = azurerm_resource_group.state.name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  purge_protection_enabled      = true
  soft_delete_retention_days    = 7
  public_network_access_enabled = true
  tags                          = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

# You manage the key. The CI identity will only get "use the key" (Key Vault Crypto User) in the next update.
resource "azurerm_role_assignment" "me_vault" {
  scope                = azurerm_key_vault.state.id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_key" "state" {
  # checkov:skip=CKV_AZURE_40: no expiry: an expired key could no longer decrypt older state versions; rotation is on the roadmap
  # checkov:skip=CKV_AZURE_112: HSM-backed keys need the Premium tier, billed per key per month
  name         = "tofu-state"
  key_vault_id = azurerm_key_vault.state.id
  key_type     = "RSA"
  key_size     = 3072
  key_opts     = ["encrypt", "decrypt", "wrapKey", "unwrapKey"]
  tags         = local.tags

  depends_on = [azurerm_role_assignment.me_vault]

  lifecycle {
    prevent_destroy = true
  }
}

# ---- CI identity for GitHub Actions (OIDC, no secret) ----
# GitHub Actions gets a short-lived token for this identity, but only for runs of
# one repository on the main branch. There is no password or key to store or leak.
resource "azurerm_user_assigned_identity" "ci" {
  name                = "id-aks-lab-ci"
  location            = azurerm_resource_group.state.location
  resource_group_name = azurerm_resource_group.state.name
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "ci_main" {
  name                      = "github-aks-lab-main"
  user_assigned_identity_id = azurerm_user_assigned_identity.ci.id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = "https://token.actions.githubusercontent.com"
  # GitHub puts the immutable owner and repo IDs in the subject (owner@id/repo@id). A repo deleted and
  # re-created under the same name gets a new ID, so it cannot take over this trust.
  subject = var.github_subject
}

# Read-only rights, enough for "tofu plan" and nothing more.
resource "azurerm_role_assignment" "ci_reader" {
  scope                = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"
  role_definition_name = "Reader"
  principal_id         = azurerm_user_assigned_identity.ci.principal_id
}

resource "azurerm_role_assignment" "ci_state_read" {
  scope                = azurerm_storage_account.state.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.ci.principal_id
}

# Use the key to decrypt the state; cannot change, delete or export it.
resource "azurerm_role_assignment" "ci_key_use" {
  scope                = azurerm_key_vault.state.id
  role_definition_name = "Key Vault Crypto User"
  principal_id         = azurerm_user_assigned_identity.ci.principal_id
}

# You store the AKS cluster's GitHub App credentials as Key Vault secrets. They are set with the
# Azure CLI, never through OpenTofu, so the private key never lands in any state file.
resource "azurerm_role_assignment" "me_vault_secrets" {
  scope                = azurerm_key_vault.state.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# Key Vault audit logs (who used which key or secret, and when), as Defender for Cloud recommends.
# Free in practice: the first 5 GB a month of Analytics Logs per billing account cost nothing,
# 30 days of retention is included, and the daily cap below stops ingestion long before any charge.
resource "azurerm_log_analytics_workspace" "audit" {
  name                = "log-aks-lab-audit"
  location            = azurerm_resource_group.state.location
  resource_group_name = azurerm_resource_group.state.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 0.1
  tags                = local.tags
}

resource "azurerm_monitor_diagnostic_setting" "vault_audit" {
  name                       = "audit-to-log-analytics"
  target_resource_id         = azurerm_key_vault.state.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.audit.id

  enabled_log {
    category_group = "audit"
  }
}

# Defender for Cloud: documented risk acceptance (Waiver) for the four network recommendations that
# would need paid private endpoints or would lock out the OIDC CI job. Each waiver names its reason,
# points to docs/security-posture.md and expires after 12 months, so it comes back for review.
# Waived resources are excluded from the secure score; nothing is marked as fixed.
data "azurerm_policy_set_definition" "mcsb" {
  name = "1f3afdf9-d0c9-4c3d-847f-89da613e70a8" # Microsoft cloud security benchmark (assigned as SecurityCenterBuiltIn)
}

locals {
  # Reference ids of the four checks inside the initiative, as Azure lists them (checked 2026-12-19).
  mcsb_ref_ids = [for r in data.azurerm_policy_set_definition.mcsb.policy_definition_reference : r.reference_id]

  waivers = {
    storage-private-link = {
      resource_id = azurerm_storage_account.state.id
      reference   = "storageAccountShouldUseAPrivateLinkConnectionMonitoringEffect"
      reason      = "Private endpoints cost money every month and need a VNet; the account holds a few KB of client-side encrypted state, Entra ID only, shared keys disabled."
    }
    storage-vnet-rules = {
      resource_id = azurerm_storage_account.state.id
      reference   = "storageAccountsShouldRestrictNetworkAccessUsingVirtualNetworkRulesMonitoringEffect"
      reason      = "The CI plan job reads state from GitHub-hosted runners with changing IPs; covered by Entra-only access, read-only CI role and short-lived OIDC tokens."
    }
    vault-private-link = {
      resource_id = azurerm_key_vault.state.id
      reference   = "privateEndpointShouldBeConfiguredForKeyVaultMonitoringEffect"
      reason      = "Private endpoints cost money every month and need a VNet; access is Azure RBAC only, with purge protection and audit logs."
    }
    vault-firewall = {
      resource_id = azurerm_key_vault.state.id
      reference   = "firewallShouldBeEnabledOnKeyVaultMonitoringEffect"
      reason      = "The CI plan job unwraps the state key from GitHub-hosted runners with changing IPs; covered by RBAC (Crypto User only), short-lived OIDC tokens and audit logs."
    }
  }
}

resource "azurerm_resource_policy_exemption" "waiver" {
  for_each                        = local.waivers
  name                            = "waiver-${each.key}"
  display_name                    = "Risk accepted: ${each.key} (see docs/security-posture.md)"
  resource_id                     = each.value.resource_id
  policy_assignment_id            = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/providers/Microsoft.Authorization/policyAssignments/SecurityCenterBuiltIn"
  policy_definition_reference_ids = [each.value.reference]
  exemption_category              = "Waiver"
  expires_on                      = "2027-12-19T00:00:00Z"
  description                     = each.value.reason

  lifecycle {
    precondition {
      condition     = contains(local.mcsb_ref_ids, each.value.reference)
      error_message = "This reference id is not part of the Defender initiative; nothing was created."
    }
  }
}
