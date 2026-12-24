provider "azurerm" {
  features {}

  # Authentication: the logged-in Azure CLI session.
  # Subscription: var.subscription_id (TF_VAR_subscription_id, set by scripts/session.sh).
  # Not ARM_SUBSCRIPTION_ID: the Key Vault key provider would also read it and fail.
  # Resource providers are registered once by hand, so the provider registers nothing.
  subscription_id                 = var.subscription_id
  resource_provider_registrations = "none"
}

data "azurerm_client_config" "current" {}
