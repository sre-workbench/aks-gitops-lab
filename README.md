# aks-gitops-lab

A small, secure Azure Kubernetes Service (AKS) lab, built with OpenTofu and created
only for the length of a working session. It is the cloud half of a hybrid GitOps
setup: one Flux repository drives both an on-prem k3s cluster and this AKS cluster,
with read-only GitHub App access, signed-commit verification, and the SOPS key kept
off the cloud cluster.

> This is a clean public copy of the lab that I run. It has no access to Azure and holds no real names, addresses
> or IDs. The GitOps repository is private; its public k3s version is
> [k3s-gitops-lab](https://github.com/sre-workbench/k3s-gitops-lab).

Every security claim below is proven against the live cluster by `scripts/verify.sh`;
see [docs/verification.md](docs/verification.md) for the checks and a real result.

## Architecture

```mermaid
flowchart LR
  dev["Laptop (WSL)<br/>OpenTofu + session.sh"]
  ci["GitHub Actions<br/>fmt, validate, TFLint, Checkov<br/>actions pinned by commit"]
  repo["This code<br/>OpenTofu"]
  gitops["GitOps repo<br/>signed commits<br/>clusters/lab + clusters/aks"]

  subgraph onprem["Private site"]
    k3s["k3s cluster<br/>Flux + SOPS age key"]
  end

  subgraph keep["Azure, Sweden Central (kept)"]
    state["State storage + Key Vault<br/>Entra ID only, no keys<br/>versioning, delete lock"]
  end

  subgraph azure["Azure, Germany West Central (session only)"]
    aks["AKS Free tier<br/>1 node, Azure Linux<br/>Cilium, Workload Identity"]
    entra["Entra ID<br/>Azure RBAC, no local accounts"]
  end

  dev -- "plan / apply / destroy" --> azure
  dev -- "encrypted state<br/>Entra ID sign-in" --> state
  dev -- push --> repo --> ci
  dev -- "kubectl via Entra<br/>API limited to one /32" --> aks
  aks -. "sign-in" .-> entra
  gitops -- "GitHub App, read-only, one repo<br/>only signed commits applied" --> k3s
  gitops -- "its own GitHub App, same checks<br/>no SOPS key on AKS" --> aks
```

One Git repository drives both clusters. The on-prem cluster keeps the SOPS key for
encrypted secrets; the cloud cluster never receives it, so a compromise of the
short-lived AKS cluster cannot decrypt anything in the repository.

## What it builds

| Part | Choice |
|---|---|
| Cluster | AKS Free tier in Germany West Central, one system node (`Standard_D2s_v7`, Azure Linux), Kubernetes 1.37 |
| Identity | Entra ID sign-in with Azure RBAC, local accounts disabled |
| API access | Kubernetes API limited to one /32 address, set at run time |
| Workload access to Azure | OIDC issuer and Workload Identity enabled, no stored secrets |
| Network | Azure CNI overlay with the Cilium data plane and network policies |
| Hardening | Run command disabled, Image Cleaner on, 30 GB OS disk |
| State | Azure Storage with Entra ID access only (account keys disabled), versioning, 30-day soft delete and a delete lock; encrypted client-side by OpenTofu with a key in Azure Key Vault |
| Supply chain | Provider pinned to an exact version, lock file committed, CI actions pinned by commit |
| CI checks | `tofu fmt` and `validate`, a read-only `tofu plan` signed in with OIDC, TFLint with the azurerm ruleset (pinned, hash-checked), plus a Checkov scan of the OpenTofu code, workflows and secrets (installed from PyPI with every package pinned by hash) |
| GitOps | Flux from the shared repo (`clusters/aks`): GitHub App with read access to one repo, only signed commits applied, no SOPS key on AKS, Pod Security `restricted` |

## Security scan

Checkov runs on every push. Current result: 0 failed, 21 accepted on purpose: 8 for the
cluster and 13 for the state storage and Key Vault.
Three findings were fixed in code (automatic patch upgrades, explicit max pods per node, encryption at host for the node disks and caches).
The accepted ones are written next to the resource in `main.tf`, each with its reason:

| Check | Why it is accepted in this lab |
|---|---|
| Private cluster (CKV_AZURE_115) | Needs a VPN or bastion; the API is limited to one /32 address and Entra ID sign-in instead |
| Paid SLA tier (CKV_AZURE_170) | Not needed for a cluster that only runs during a session |
| Azure Monitor logs (CKV_AZURE_4) | Log Analytics is billed per GB; the cluster is destroyed after each session |
| Customer-managed disk key (CKV_AZURE_117) | Disks are already encrypted with platform keys; a customer key needs Key Vault and a disk encryption set |
| Ephemeral OS disk (CKV_AZURE_226) | The node size has no local disk |
| System-only node pool (CKV_AZURE_232) | There is one node pool; tainting it would leave no node for workloads |
| Azure Policy add-on (CKV_AZURE_116) | Pod Security Admission (`restricted`) is used instead on one small node |
| Secrets Store CSI rotation (CKV_AZURE_172) | The Key Vault CSI driver is not used |

The scanner is installed with `pip --require-hashes` instead of a marketplace action,
because the Trivy GitHub Actions were tag-hijacked in March 2026: a version tag can be
moved, a file hash cannot.

## Remote state

The state lives in a storage account created once by `bootstrap/` (its own small, encrypted local state).

| Control | Setting |
|---|---|
| Access | Entra ID only: account keys, SAS tokens, anonymous access and local users are all disabled |
| Who | Only the owner has `Storage Blob Data Contributor`; the CI identity may only read, for `tofu plan` |
| Network | Public endpoint on purpose, so CI runners can reach it; access is decided by identity, not by IP |
| Data | Encrypted twice: by Azure at rest (with infrastructure encryption) and by OpenTofu before upload, with a Key Vault key (no passphrase anywhere) |
| Recovery | Blob versioning, 30-day soft delete for blobs and containers |
| Protection | `CanNotDelete` lock on the resource group, and `prevent_destroy` on the account and container (found by TFLint); `down` never touches it |

Checkov findings accepted for the storage account are written next to the resource in `bootstrap/main.tf`
(private endpoint, customer-managed key, geo-replication and read logging are not worth their cost for
a few KB of encrypted lab state).

## State encryption key

OpenTofu encrypts the state and plan files before they leave the machine. The key that does this is
protected by an RSA key in Azure Key Vault (`azure_vault` key provider), so there is no passphrase to
type, store or leak.

| Control | Setting |
|---|---|
| Access | Entra ID roles only (RBAC mode): the owner manages the key; CI may only use it |
| Recovery | Soft delete (7 days) and purge protection; `prevent_destroy` on the vault and the key; delete lock on the resource group |
| Migration | Switched from a passphrase with OpenTofu's `fallback` block: read with the old key, written with the new one, then the old key removed |

Accepted Checkov findings (open network for CI runners, no expiry date so older state versions stay
readable, software-protected key instead of the Premium HSM tier) are written next to each resource
in `bootstrap/main.tf`.

## CI plan with OIDC (no secrets)

On every push to `main`, after the checks pass, CI in the working copy runs a read-only `tofu plan` against the real state.
In this public copy the job is switched off with the repository variable `AZURE_PLAN`.

| Control | Setting |
|---|---|
| Sign-in | GitHub OIDC: each run gets a short-lived token for a user-assigned managed identity; no password, key or client secret exists |
| Trust | Federated credential limited to the `main` branch of this repo, matched on GitHub's immutable owner and repo IDs (`owner@id/repo@id`): other repos, branches, pull requests and a re-created repo with the same name cannot get a token |
| Rights | `Reader` on the subscription, `Storage Blob Data Reader` on the state, `Key Vault Crypto User` on the vault: it can read and decrypt, never change |
| Output | Only the plan's summary line is printed; IDs and addresses never reach the logs |
| Settings | The client ID, tenant ID and subscription ID are stored as repository secrets so GitHub masks them in logs (they grant nothing on their own) |

## Cost controls

- Control plane on the Free tier, a single small node, no paid add-ons.
- Created and destroyed in one session (`scripts/session.sh up` / `down`).
- `down` proves that no resource group, tagged resource or cluster is left.
- A monthly budget with alerts at 50, 80 and 100 percent.

## Usage

```sh
scripts/session.sh status   # is anything running?
scripts/session.sh up       # plan, confirm, create, get kubeconfig, test
scripts/session.sh flux     # install Flux on AKS from the GitOps repo, then verify
scripts/verify.sh           # read-only proof of every security setting
scripts/lint.sh             # TFLint with the azurerm ruleset, same as CI
scripts/session.sh down     # destroy (with a progress timer) and verify nothing is left
```

Requirements: OpenTofu 1.13, Azure CLI (logged in), kubectl, kubelogin. Copy `backend.hcl.example` to `backend.hcl`,
and set `TF_VAR_state_vault_uri` and, for `flux`, `GITHUB_OWNER`.
No passphrase: state and plans are encrypted with a key in Azure Key Vault, reached with your Entra ID sign-in.

## Decisions

- **Free tier, one node:** enough for a lab; the SLA of the Standard tier is not needed.
- **No B-series VM:** AKS does not support B-series sizes for system node pools.
- **Entra ID only:** no shared admin certificate to leak.
- **Germany West Central, not West Europe:** West Europe refuses new customers (`RequestDisallowedByAzure`). Sweden Central worked at first, then had no capacity for new clusters. The state storage stays in Sweden Central.
- **One TFLint finding ignored, on one line:** the azurerm ruleset (v0.33.0) does not know `Standard_D2s_v7` yet and calls it invalid. Azure accepts it (the cluster runs on it), so only that rule is ignored on the `vm_size` line, with the reason next to it.
- **OIDC instead of a client secret:** a secret in GitHub would be long-lived and could be copied; an OIDC token lives minutes and only a run of `main` in this repo can get one.
- **Key Vault instead of a passphrase:** a passphrase in CI would be a long-lived secret that unlocks every old state copy; a Key Vault key is used through short-lived Entra ID tokens and access can be revoked per identity.
- **Remote state with identity, not IP allow-lists:** CI runners have no fixed address, so access is decided by Entra ID roles; there are no keys to leak, and the file is encrypted before upload.

## A GitHub App per cluster

Each cluster reads the GitOps repository through its own read-only GitHub App (contents: read, one
repository), so either cluster's access can be revoked without touching the other. The AKS App is
identified by its Client ID (GitHub's recommended identifier) and the installation owner, so Flux
looks up the installation itself. Its credentials live as secrets in the Key Vault, set with the Azure CLI and never through OpenTofu, so
the private key is in no state file. `session.sh flux` reads them with your Entra ID sign-in and
creates the Kubernetes secret directly; `verify.sh` proves the two clusters use different Apps by
comparing the private keys by hash, without printing anything.

## Security posture

Microsoft Defender for Cloud (free tier) reported 13 recommendations. Four were fixed (security
contact, alert emails, Key Vault audit logs). The rest were accepted with a written reason, mostly
because they need paid plans or would break the OIDC CI job.
See [docs/security-posture.md](docs/security-posture.md).

## Lessons learned

Real problems hit while building this, and how each was found and fixed.

| Symptom | Cause | Fix |
|---|---|---|
| `Please specify only one of subscription and tenant` when OpenTofu used the Key Vault key | `ARM_SUBSCRIPTION_ID` is also read by the `azure_vault` key provider, which passes it to the Azure CLI together with the tenant (a known upstream bug) | The subscription goes to the azurerm provider as a variable; `ARM_SUBSCRIPTION_ID` is never set |
| `decryption failed for all provided methods` during the passphrase-to-Key-Vault migration | The key provider's name is stored inside the encrypted state; the temporary fallback used a new name | The fallback kept the original name (`pbkdf2.main`); both keys coexist because their types differ |
| CI: `Tenant ID is missing` from the key provider although `ARM_TENANT_ID` was set | The `azure_vault` key provider does not read the `ARM_*` environment variables the backend and provider use | Its OIDC settings are passed explicitly as variables, empty on the laptop and filled only in CI |
| CI: `AADSTS700213 No matching federated identity record` | GitHub's OIDC subject now carries the immutable owner and repo IDs (`owner@id/repo@id`) | The federated credential matches that exact subject, which also stops a re-created repo with the same name from taking over the trust |
| `AKSCapacityHeavyUsage`: Sweden Central refused new clusters, twice | Azure had no capacity for new AKS clusters in that region; nothing in the code was wrong | Checked every EU region for the VM size with `az vm list-skus --all`: Germany West Central allows it for this subscription, restricted only for availability zones, which this single-node lab does not use. The cluster moved there; state storage and Key Vault stay in Sweden Central |
| `MissingSubscriptionRegistration` for `Microsoft.KeyVault` | Automatic resource provider registration is switched off on purpose (`resource_provider_registrations = "none"`) | Registered once by hand, like the other providers this lab uses |
| Region and node size refused | West Europe refuses new customers; some sizes are restricted on trial subscriptions | Sweden Central and `Standard_D2s_v7`, after quota, size and preflight checks |

## Security

See [SECURITY.md](SECURITY.md). Licence: [MIT](LICENSE).
