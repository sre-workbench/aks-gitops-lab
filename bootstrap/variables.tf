variable "state_passphrase" {
  description = "Passphrase for OpenTofu state encryption. Read at run time, never stored in a file."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.state_passphrase) >= 16
    error_message = "The state passphrase must be at least 16 characters."
  }
}

variable "location" {
  description = "Azure region for the state storage."
  type        = string
  default     = "swedencentral"
}

variable "github_subject" {
  description = "Who may use the CI identity: repo:OWNER@OWNER_ID/REPO@REPO_ID:ref:refs/heads/main, with your own names and numbers."
  type        = string
}
