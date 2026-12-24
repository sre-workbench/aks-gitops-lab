# Verification

Every security claim in the README is checked against the live cluster by
`scripts/verify.sh`. The script is read-only and prints no IDs, addresses or secrets.

## What each check proves

| Check | How it is proven | Why it matters |
|---|---|---|
| Region, Free tier | Read from Azure (`az aks show`) | Cost and data location are what the code says |
| Local accounts disabled | Setting read from Azure, **and** Azure is asked for an admin kubeconfig, which must be refused | No shared admin certificate that could leak |
| Azure RBAC for Kubernetes | Setting read from Azure; `kubectl auth can-i '*' '*'` succeeds only through an Azure role assignment | Access is tied to an Entra identity and can be revoked centrally |
| API restricted | Exactly one authorized range is configured (the value is not printed) | The Kubernetes API is not open to the internet |
| OIDC issuer, Workload Identity | Read from Azure | Workloads can get Azure access without stored secrets |
| Run command disabled | Read from Azure | No remote command execution through the Azure API |
| Azure CNI overlay, Cilium | Read from Azure; Cilium pods running in `kube-system` | Network policies are enforced by eBPF |
| Image Cleaner | Read from Azure | Unused, possibly vulnerable images are removed from the node |
| Flux source Ready | GitRepository condition `Ready` | Flux reaches the repo with a read-only GitHub App limited to one repository |
| Signed commits | GitRepository condition `SourceVerified` | Flux applies only commits signed by a trusted key |
| Kustomization Ready | Kustomization condition `Ready` for `./clusters/aks` | The cluster state matches Git |
| No SOPS key | The `sops-age` secret does not exist on AKS | The key that decrypts on-prem secrets never reaches the cloud cluster |
| Pod Security | `flux-system` namespace label `enforce: restricted` | Flux itself runs under the strictest Pod Security level |

## Result from 18 December 2026

Security settings, checked live against Azure:

```text
== security settings as Azure reports them ==
PASS region: swedencentral
PASS pricing tier: Free
INFO Kubernetes version: 1.37.2
PASS local accounts disabled: true
PASS Azure RBAC for Kubernetes: true
PASS API allowed address ranges (count, values not shown): 1
PASS OIDC issuer: true
PASS workload identity: true
PASS run command disabled: true
PASS network plugin mode: overlay
PASS data plane: cilium
PASS network policy engine: cilium
PASS image cleaner: true

== proof: the shared admin certificate is refused ==
PASS Azure refused to issue an admin kubeconfig

== your Entra identity inside the cluster ==
PASS you are cluster admin through the Azure role
INFO kube-system pods running: 18, of which Cilium: 2
```

Flux, installed from the shared GitOps repository (the on-prem k3s cluster was
checked in the same run and stayed Ready):

```text
PASS sops-age is NOT on AKS, as intended
PASS Flux controllers running
PASS AKS: source Ready (GitHub App auth works)
PASS AKS: commit signature verified
PASS AKS: kustomization Ready, path ./clusters/aks applied
PASS k3s: source still Ready after the new commit
PASS k3s: kustomization still Ready
```

## Lessons from the first session

- **West Europe refused new customers** (`RequestDisallowedByAzure`). A preflight
  check (`az deployment group validate`, creates nothing) across four EU regions
  found Sweden Central as the only one that accepted the cluster and offered the
  node size.
- **Preflight is not enough on its own:** Germany West Central passed preflight but
  had the node size restricted. Both checks are needed.
- **A failed `apply` must stop the session script.** The first version continued
  after the region error; it now stops and points to `status` and `down`.
