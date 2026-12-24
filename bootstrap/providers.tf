provider "azurerm" {
  features {}

  # Shared keys are disabled on the account, so data-plane calls must use Entra ID.
  storage_use_azuread             = true
  resource_provider_registrations = "none"
}

data "azurerm_client_config" "current" {}
