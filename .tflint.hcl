# TFLint: the bundled Terraform language rules plus the azurerm ruleset.
# The ruleset is loaded from TFLINT_PLUGIN_DIR (set by scripts/lint.sh after a sha256 check),
# so no plugin is downloaded by TFLint itself.
config {
  call_module_type = "none"
}

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

plugin "azurerm" {
  enabled = true
}
