variable "subscription_id" {
  description = "Azure subscription for the azurerm provider. Set at run time by scripts/session.sh."
  type        = string
  sensitive   = true
}

variable "state_vault_uri" {
  description = "Address of the Key Vault with the state key (bootstrap output key_vault_uri). Set it as TF_VAR_state_vault_uri."
  type        = string
}

# Sign-in settings for the Key Vault key provider. Empty on the laptop (it uses the Azure CLI sign-in);
# CI fills them for GitHub OIDC, because the key provider does not read the ARM_* environment variables.
variable "kv_use_oidc" {
  description = "Key Vault key provider: sign in with OIDC (CI only)."
  type        = bool
  default     = false
}

variable "kv_use_cli" {
  description = "Key Vault key provider: sign in with the Azure CLI (laptop)."
  type        = bool
  default     = true
}

variable "kv_tenant_id" {
  description = "Key Vault key provider: tenant for OIDC (CI only)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "kv_client_id" {
  description = "Key Vault key provider: CI identity client ID for OIDC (CI only)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "kv_oidc_request_url" {
  description = "Key Vault key provider: GitHub OIDC token request URL (CI only)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "kv_oidc_request_token" {
  description = "Key Vault key provider: GitHub OIDC token request token (CI only)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "api_allowed_cidr" {
  description = "The only address range allowed to reach the Kubernetes API (your public IPv4 as /32)."
  type        = string
  sensitive   = true

  validation {
    condition     = can(cidrhost(var.api_allowed_cidr, 0)) && endswith(var.api_allowed_cidr, "/32")
    error_message = "Use a single IPv4 address in /32 form."
  }
}

variable "location" {
  description = "Azure region. West Europe refuses new customers; Sweden Central refused new clusters (AKSCapacityHeavyUsage, 2026-12-19). Germany West Central allows Standard_D2s_v7 for this subscription as long as no availability zones are used."
  type        = string
  default     = "germanywestcentral"
}

variable "kubernetes_version" {
  description = "AKS Kubernetes minor version. AKS picks the latest GA patch of this minor."
  type        = string
  default     = "1.37"
}

variable "node_vm_size" {
  description = "VM size of the single system node. B-series is not supported for system pools."
  type        = string
  default     = "Standard_D2s_v7"
}

variable "name" {
  description = "Base name for the lab resources."
  type        = string
  default     = "aks-lab"
}
