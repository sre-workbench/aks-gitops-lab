terraform {
  required_version = ">= 1.13.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "5.16.0" # pinned: last release before the 5 Dec 2026 HashiCorp CI incident
    }
  }

  # Remote state in Azure Storage, reached with Entra ID only (no account keys).
  # Account and container names come from backend.hcl (written from the bootstrap outputs).
  backend "azurerm" {}

  # OpenTofu state and plan encryption with a key in Azure Key Vault (created by bootstrap/).
  # Reached with Entra ID: no passphrase, nothing secret in this repository.
  encryption {
    key_provider "azure_vault" "main" {
      vault_uri      = var.state_vault_uri
      vault_key_name = "tofu-state"
      key_length     = 32

      # On the laptop: the Azure CLI sign-in. In CI: the short-lived token of GitHub (OIDC).
      use_cli            = var.kv_use_cli
      use_oidc           = var.kv_use_oidc
      tenant_id          = var.kv_tenant_id
      client_id          = var.kv_client_id
      oidc_request_url   = var.kv_oidc_request_url
      oidc_request_token = var.kv_oidc_request_token
    }

    method "aes_gcm" "main" {
      keys = key_provider.azure_vault.main
    }

    state {
      method   = method.aes_gcm.main
      enforced = true
    }

    plan {
      method   = method.aes_gcm.main
      enforced = true
    }
  }
}
