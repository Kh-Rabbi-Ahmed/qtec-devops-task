# Demonstrates how application secrets WOULD be managed via HashiCorp Vault
# instead of hardcoding them anywhere in the repo or container images.
#
# This is illustrative/documented as the intended pattern. To actually run
# it, a Vault server address + token would be supplied via environment
# variables (VAULT_ADDR, VAULT_TOKEN) — never committed to source control.

terraform {
  required_providers {
    vault = {
      source  = "hashicorp/vault"
      version = "~> 4.0"
    }
  }
}

provider "vault" {
  # address and token are read from VAULT_ADDR / VAULT_TOKEN env vars
}

# Store the (example) database credential in Vault's KV v2 secrets engine
# rather than in a .env file or Kubernetes Secret manifest.
resource "vault_kv_secret_v2" "qtec_api" {
  mount = "secret"
  name  = "qtec-api/production"

  data_json = jsonencode({
    database_url = var.database_url
  })
}

variable "database_url" {
  description = "Set via TF_VAR_database_url or a CI secret — never hardcoded"
  type        = string
  sensitive   = true
  default     = ""
}

# A real deployment would also configure:
#  - vault_policy        -> least-privilege read access for the app's role
#  - vault_auth_backend   (kubernetes) -> lets pods auth to Vault via their
#                                          service account, no static tokens
#  - External Secrets Operator (in the cluster) to sync this KV path into
#    a native Kubernetes Secret that k8s/deployment.yaml consumes.
