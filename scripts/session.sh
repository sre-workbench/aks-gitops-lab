#!/usr/bin/env bash
# aks-lab session helper.
#   scripts/session.sh up      plan, confirm, create the cluster, get a kubeconfig, test it
#   scripts/session.sh down    destroy everything and prove nothing is left
#   scripts/session.sh flux    install Flux on AKS from the GitOps repo (path clusters/aks)
#   scripts/session.sh status  show whether anything is running and for how long
# No addresses, IDs or secrets are printed. Any failed step stops the script.
set -euo pipefail

GR=$'\e[1;32m'; RD=$'\e[1;31m'; YL=$'\e[1;33m'; CY=$'\e[1;36m'; X=$'\e[0m'
ok()   { printf '%sPASS%s %s\n' "$GR" "$X" "$1"; }
bad()  { printf '%sFAIL%s %s\n' "$RD" "$X" "$1"; }
info() { printf '%sINFO%s %s\n' "$YL" "$X" "$1"; }
head1() { printf '\n%s== %s ==%s\n' "$CY" "$1" "$X"; }
stop_check() {
  printf '\n%sSTOPPED.%s Something may already exist in Azure. Run: scripts/session.sh status\n' "$RD" "$X"
  printf 'If it reports anything, run: scripts/session.sh down\n'
  exit 1
}

mask() { sed -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<id>/g; s/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?/x.x.x.x/g'; }

timed() {  # timed <label> <done-pattern> <total> <command...>: run quietly, show elapsed time and progress, show masked errors on failure
  local label=$1 pat=$2 total=$3 out err pid s e n rc
  shift 3
  out=$(mktemp); err=$(mktemp)
  "$@" >"$out" 2>"$err" &
  pid=$!
  trap 'printf "\n%sInterrupted.%s OpenTofu may still be working. Wait a minute, then run: scripts/session.sh status\n" "$RD" "$X"; exit 130' INT
  s=$(date +%s)
  while kill -0 "$pid" 2>/dev/null; do
    e=$(( $(date +%s) - s ))
    n=$(grep -c -- "$pat" "$out" || true)
    printf '\r  %s: %d min %02d s, %s of %s resource(s) done ' "$label" $(( e / 60 )) $(( e % 60 )) "$n" "$total"
    sleep 5
  done
  if wait "$pid"; then rc=0; else rc=$?; fi
  trap - INT
  e=$(( $(date +%s) - s ))
  n=$(grep -c -- "$pat" "$out" || true)
  printf '\r  %s: %d min %02d s, %s of %s resource(s) done \n' "$label" $(( e / 60 )) $(( e % 60 )) "$n" "$total"
  if [ "$rc" != 0 ]; then
    printf '%s-- OpenTofu error (IDs and addresses hidden) --%s\n' "$RD" "$X"
    mask < "$err" | grep -v '^[[:space:]]*$' | tail -n 25
  fi
  rm -f "$out" "$err"
  return "$rc"
}

cd "$(dirname "$0")/.."
RG=rg-aks-lab
NODE_RG=rg-aks-lab-nodes
CLUSTER=aks-lab
KCFG="$HOME/.kube/aks-lab.yaml"
STAMP=.session-started

need_login() {
  if az account show >/dev/null 2>&1; then :; else bad "not logged in to Azure, run: az login --use-device-code"; exit 1; fi
  # The subscription goes only to the azurerm provider (variable), never to ARM_SUBSCRIPTION_ID:
  # the Key Vault key provider would pass it to the Azure CLI together with the tenant, which the CLI refuses.
  TF_VAR_subscription_id=$(az account show --query id -o tsv)
  export TF_VAR_subscription_id
  unset ARM_SUBSCRIPTION_ID
  if [ -z "${TF_VAR_state_vault_uri:-}" ]; then bad "set TF_VAR_state_vault_uri first (bootstrap output key_vault_uri)"; exit 1; fi
}

need_ip() {
  local ip
  ip=$(curl -4 -s --max-time 10 https://1.1.1.1/cdn-cgi/trace | sed -n 's/^ip=//p')
  if [[ $ip =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then
    export TF_VAR_api_allowed_cidr="$ip/32"
    ok "your public IPv4 was found (not shown)"
  else
    bad "could not find your public IPv4 address"; exit 1
  fi
}

running_for() {
  if [ -f "$STAMP" ]; then
    local s now
    s=$(cat "$STAMP"); now=$(date +%s)
    printf '%d h %02d min' $(( (now - s) / 3600 )) $(( (now - s) % 3600 / 60 ))
  else
    printf 'unknown'
  fi
}

anything_exists() {
  local n
  n=$(az resource list --tag purpose=aks-lab --query 'length(@)' -o tsv)
  [ "$(az group exists -n "$RG")" = true ] || [ "$(az group exists -n "$NODE_RG")" = true ] || [ "${n:-0}" != 0 ]
}

cmd_status() {
  need_login
  head1 "what exists in Azure"
  if anything_exists; then
    printf '%sAKS LAB RESOURCES EXIST%s (running for %s). Remove them with: scripts/session.sh down\n' "$RD" "$X" "$(running_for)"
  else
    ok "nothing from aks-lab exists in Azure, no cost"
  fi
  if [ "$(az group exists -n rg-aks-lab-state)" = true ]; then
    info "state storage rg-aks-lab-state is present (kept on purpose, a few cents a month)"
  else
    info "state storage rg-aks-lab-state does not exist"
  fi
}

cmd_up() {
  need_login
  head1 "preparing"
  need_ip
  if tofu init -input=false -lockfile=readonly -backend-config=backend.hcl >/dev/null; then ok "tofu init"; else bad "tofu init failed, nothing created"; exit 1; fi
  if tofu validate -no-color >/dev/null; then ok "tofu validate"; else bad "tofu validate failed, nothing created"; exit 1; fi

  head1 "plan (resource list only, values hidden)"
  if tofu plan -input=false -out=session.tfplan >/dev/null; then :; else bad "tofu plan failed, nothing created"; rm -f session.tfplan; exit 1; fi
  tofu show -json session.tfplan | python3 -c '
import sys, json
p = json.load(sys.stdin)
for r in p.get("resource_changes", []):
    a = ",".join(r["change"]["actions"])
    if a != "no-op":
        print("  " + a + "  " + r["address"])
'
  printf '\n%sThis starts paid resources (about 0.20 EUR per hour).%s Type yes to create them: ' "$YL" "$X"
  read -r ans
  if [ "$ans" = yes ]; then :; else info "cancelled, nothing created"; rm -f session.tfplan; exit 0; fi

  date +%s > "$STAMP"
  head1 "creating (takes about 5 to 10 minutes)"
  local total
  total=$(tofu show -json session.tfplan | python3 -c 'import sys, json; print(sum(1 for r in json.load(sys.stdin).get("resource_changes", []) if "create" in r["change"]["actions"]))')
  if timed "creating" "Creation complete" "$total" tofu apply -input=false -no-color session.tfplan; then
    rm -f session.tfplan
    ok "cluster created"
  else
    rm -f session.tfplan
    bad "tofu apply failed (error shown above)"
    stop_check
  fi
  printf '%sAKS LAB IS RUNNING%s from %s. Before you leave: scripts/session.sh down\n' "$RD" "$X" "$(date '+%H:%M')"

  head1 "kubeconfig (Entra ID login, no admin certificate)"
  mkdir -p "$HOME/.kube"
  if az aks get-credentials -g "$RG" -n "$CLUSTER" --file "$KCFG" --overwrite-existing >/dev/null \
     && chmod 600 "$KCFG" \
     && kubelogin convert-kubeconfig -l azurecli --kubeconfig "$KCFG"; then
    ok "kubeconfig written to ~/.kube/aks-lab.yaml"
  else
    bad "could not write the kubeconfig"
    stop_check
  fi

  head1 "test"
  local i
  for i in $(seq 1 20); do
    if kubectl --kubeconfig "$KCFG" --request-timeout=10s get nodes -o name >/dev/null 2>&1; then
      ok "kubectl reaches the cluster with your Entra identity"
      kubectl --kubeconfig "$KCFG" get nodes -o wide | awk '{print $1, $2, $5, $8}'
      cmd_rbac
      info "next: scripts/session.sh flux   (installs Flux from the GitOps repo)"
      return 0
    fi
    info "waiting for the role assignment to take effect ($i/20)"
    sleep 15
  done
  bad "kubectl could not reach the cluster after 5 minutes"
  stop_check
}

cmd_down() {
  need_login
  need_ip
  head1 "destroying (takes about 5 to 10 minutes, progress below)"
  if tofu init -input=false -lockfile=readonly -backend-config=backend.hcl >/dev/null; then :; else bad "tofu init failed"; exit 1; fi
  local total
  total=$(tofu state list 2>/dev/null | grep -vc '^data\.' || true)
  if timed "destroying" "Destruction complete" "$total" tofu destroy -input=false -auto-approve -no-color; then ok "tofu destroy finished"; else bad "tofu destroy failed (error shown above), checking what is left"; fi

  head1 "proof that nothing is left"
  local fail=0 n
  if [ "$(az group exists -n "$RG")" = false ]; then ok "resource group $RG is gone"; else bad "resource group $RG still exists"; fail=1; fi
  if [ "$(az group exists -n "$NODE_RG")" = false ]; then ok "node resource group $NODE_RG is gone"; else bad "node resource group $NODE_RG still exists"; fail=1; fi
  n=$(az resource list --tag purpose=aks-lab --query 'length(@)' -o tsv)
  if [ "${n:-0}" = 0 ]; then ok "no resources tagged purpose=aks-lab remain"; else bad "$n tagged resources remain"; fail=1; fi
  if [ -z "$(az aks list --query '[].name' -o tsv)" ]; then ok "no AKS clusters in the subscription"; else bad "an AKS cluster still exists"; fail=1; fi
  rm -f "$KCFG" session.tfplan
  ok "local kubeconfig removed"
  if [ "$fail" = 0 ]; then
    rm -f "$STAMP"
    printf '\n%sAll clear. Nothing is running, nothing costs money.%s\n' "$GR" "$X"
  else
    printf '\n%sSomething is left. Do not leave yet. Send the output above.%s\n' "$RD" "$X"
    exit 1
  fi
}

# Azure RBAC for Kubernetes: shows, request by request, what your Entra identity is allowed to do.
# Added after a session where "get nodes" worked but "get namespace kube-system" stayed Forbidden.
# Prints only allowed/refused per request, the cluster settings and role names; no IDs.
cmd_rbac() {
  head1 "Azure RBAC check (what your identity may do, request by request)"
  az aks show -g "$RG" -n "$CLUSTER" --query '{k8s:currentKubernetesVersion, azureRbac:aadProfile.enableAzureRbac, managedAad:aadProfile.managed, localAccountsDisabled:disableLocalAccounts}' -o tsv 2>/dev/null \
    | awk '{printf "  kubernetes %s | Azure RBAC %s | managed Entra %s | local accounts disabled %s\n", $1, $2, $3, $4}'
  local scope me
  scope=$(az aks show -g "$RG" -n "$CLUSTER" --query id -o tsv 2>/dev/null)
  me=$(az ad signed-in-user show --query id -o tsv 2>/dev/null)
  printf '  your roles on the cluster: %s\n' "$(az role assignment list --scope "$scope" --assignee "$me" --include-inherited --query '[].roleDefinitionName' -o tsv 2>/dev/null | sort -u | paste -sd ',' -)"
  unset scope me
  local round req out
  for round in 1 2 3; do
    printf '  round %s:\n' "$round"
    for req in "get nodes" "get namespace default" "get namespace kube-system" "get namespaces" "get pods -n kube-system" "auth can-i get namespaces/kube-system" "auth can-i create namespaces" "create namespace rbac-probe --dry-run=server"; do
      # shellcheck disable=SC2086  # the request is split into kubectl arguments on purpose
      if out=$(kubectl --kubeconfig "$KCFG" --request-timeout=15s $req 2>&1 >/dev/null); then
        printf '    %-46s %sallowed%s\n' "$req" "$GR" "$X"
      else
        printf '    %-46s %srefused%s %s\n' "$req" "$RD" "$X" "$(printf '%s' "$out" | grep -o 'User does not have access[^.]*\|forbidden[^:]*' | head -n 1 | cut -c1-60)"
      fi
    done
    [ "$round" -lt 3 ] && sleep 60
  done
}

cmd_flux() {
  local GITOPS="${GITOPS_REPO:-$HOME/gitops}"
  local K3S="${K3S_KUBECONFIG:-$HOME/.kube/k3s.yaml}"
  head1 "checks"
  if [ -f "$GITOPS/clusters/aks/flux-system/kustomization.yaml" ]; then ok "GitOps repo has clusters/aks"; else bad "clusters/aks not found in $GITOPS"; exit 1; fi
  git -C "$GITOPS" fetch -q origin main
  if [ -z "$(git -C "$GITOPS" status --porcelain)" ] && [ "$(git -C "$GITOPS" rev-parse HEAD)" = "$(git -C "$GITOPS" rev-parse origin/main)" ]; then ok "local GitOps repo equals GitHub main"; else bad "local GitOps repo is not clean or not equal to GitHub main"; exit 1; fi
  if kubectl --kubeconfig "$KCFG" get ns kube-system >/dev/null 2>&1; then ok "AKS reachable"; else bad "AKS not reachable, run: scripts/session.sh up"; exit 1; fi
  if kubectl --kubeconfig "$K3S" -n flux-system get secret git-verify-keys >/dev/null 2>&1; then ok "k3s reachable (source of the public commit-signing keys)"; else bad "k3s not reachable"; exit 1; fi
  local KVN
  KVN=$(az keyvault list -g rg-aks-lab-state --query '[0].name' -o tsv 2>/dev/null)
  if [ -n "$KVN" ] && az keyvault secret show --vault-name "$KVN" --name github-app-aks-private-key --query id -o tsv >/dev/null 2>&1; then ok "AKS GitHub App credentials found in Key Vault"; else bad "AKS GitHub App credentials not in Key Vault"; exit 1; fi

  head1 "secrets (never printed or written to disk)"
  kubectl --kubeconfig "$KCFG" get ns flux-system >/dev/null 2>&1 || kubectl --kubeconfig "$KCFG" create namespace flux-system >/dev/null
  # AKS has its own read-only GitHub App, so each cluster's access can be revoked on its own.
  if python3 - "$KVN" "${GITHUB_OWNER:?set GITHUB_OWNER to the owner of the GitOps repository}" <<'PY' | kubectl --kubeconfig "$KCFG" apply -f - >/dev/null
import base64, json, subprocess, sys
kv = sys.argv[1]
def get(name):
    out = subprocess.run(["az", "keyvault", "secret", "show", "--vault-name", kv, "--name", name, "--query", "value", "-o", "json"],
                         capture_output=True, text=True, check=True).stdout
    return json.loads(out)
# Client ID (GitHub's recommended identifier) and the installation owner: Flux looks up the
# installation itself, so nothing breaks if the App is ever reinstalled.
data = {"githubAppClientID": get("github-app-aks-client-id"),
        "githubAppInstallationOwner": sys.argv[2],
        "githubAppPrivateKey": get("github-app-aks-private-key")}
print(json.dumps({"apiVersion": "v1", "kind": "Secret", "type": "Opaque",
                  "metadata": {"name": "flux-system", "namespace": "flux-system"},
                  "data": {k: base64.b64encode(v.encode()).decode() for k, v in data.items()}}))
PY
  then ok "secret flux-system in place (AKS's own GitHub App, read from Key Vault)"; else bad "secret flux-system not created"; exit 1; fi
  # Only the public commit-signing keys are copied from k3s.
  local S=git-verify-keys
  if kubectl --kubeconfig "$K3S" -n flux-system get secret "$S" -o json | python3 -c '
import json, sys
s = json.load(sys.stdin)
print(json.dumps({"apiVersion": "v1", "kind": "Secret", "type": s.get("type", "Opaque"),
  "metadata": {"name": s["metadata"]["name"], "namespace": "flux-system"}, "data": s.get("data", {})}))
' | kubectl --kubeconfig "$KCFG" apply -f - >/dev/null; then ok "secret $S in place (public keys only)"; else bad "secret $S not copied"; exit 1; fi

  head1 "install Flux from clusters/aks"
  kubectl --kubeconfig "$KCFG" apply --server-side -k "$GITOPS/clusters/aks/flux-system" >/dev/null 2>&1 || true
  kubectl --kubeconfig "$KCFG" wait --for condition=established --timeout=120s crd/gitrepositories.source.toolkit.fluxcd.io crd/kustomizations.kustomize.toolkit.fluxcd.io >/dev/null
  if kubectl --kubeconfig "$KCFG" apply --server-side -k "$GITOPS/clusters/aks/flux-system" >/dev/null; then ok "Flux manifests applied"; else bad "apply failed"; exit 1; fi
  if kubectl --kubeconfig "$KCFG" -n flux-system wait deploy --all --for condition=available --timeout=300s >/dev/null; then ok "Flux controllers running"; else bad "Flux controllers not available"; exit 1; fi
  kubectl --kubeconfig "$KCFG" -n flux-system wait gitrepository/flux-system --for condition=ready --timeout=180s >/dev/null 2>&1 || true
  kubectl --kubeconfig "$KCFG" -n flux-system wait kustomization/flux-system --for condition=ready --timeout=180s >/dev/null 2>&1 || true

  head1 "verify"
  scripts/verify.sh
}

case "${1:-}" in
  up) cmd_up ;;
  rbac-check) need_login; cmd_rbac ;;
  down) cmd_down ;;
  flux) cmd_flux ;;
  status) cmd_status ;;
  *) echo "usage: scripts/session.sh up|flux|rbac-check|down|status"; exit 2 ;;
esac
