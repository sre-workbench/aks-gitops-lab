#!/usr/bin/env bash
# Proof of the aks-lab security settings, the Flux GitOps state and the first app (podinfo).
# Read-only, except two short-lived test pods for the NetworkPolicy test, which are removed again.
# Prints no IDs, addresses or secrets. Exit code 1 if any check fails.
set -uo pipefail

GR=$'\e[1;32m'; RD=$'\e[1;31m'; YL=$'\e[1;33m'; CY=$'\e[1;36m'; X=$'\e[0m'
FAILS=0
ok()   { printf '%sPASS%s %s\n' "$GR" "$X" "$1"; }
bad()  { printf '%sFAIL%s %s\n' "$RD" "$X" "$1"; FAILS=$((FAILS + 1)); }
info() { printf '%sINFO%s %s\n' "$YL" "$X" "$1"; }
head1() { printf '\n%s== %s ==%s\n' "$CY" "$1" "$X"; }

RG=rg-aks-lab
CLUSTER=aks-lab
KCFG="$HOME/.kube/aks-lab.yaml"
LOCATION=germanywestcentral

head1 "security settings as Azure reports them"
SJ=$(mktemp)
trap 'rm -f "$SJ"; kubectl --kubeconfig "$KCFG" -n podinfo delete pod np-client np-stranger --ignore-not-found --wait=false >/dev/null 2>&1' EXIT
if az aks show -g "$RG" -n "$CLUSTER" -o json > "$SJ" 2>/dev/null; then :; else bad "could not read the cluster from Azure"; exit 1; fi
R=$(python3 - "$SJ" "$LOCATION" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
def g(*path):
    v = c
    for k in path:
        v = v.get(k) if isinstance(v, dict) else None
    return v
G, R, Y, X = "\033[1;32m", "\033[1;31m", "\033[1;33m", "\033[0m"
fails = 0
def chk(label, value, want):
    global fails
    shown = str(value).lower() if isinstance(value, bool) else str(value)
    if value == want:
        print(f"{G}PASS{X} {label}: {shown}")
    else:
        fails += 1
        w = str(want).lower() if isinstance(want, bool) else want
        print(f"{R}FAIL{X} {label}: {shown} (expected {w})")
chk("region", c.get("location"), sys.argv[2])
chk("pricing tier", g("sku", "tier"), "Free")
print(f"{Y}INFO{X} Kubernetes version: {c.get('currentKubernetesVersion')}")
chk("local accounts disabled", c.get("disableLocalAccounts"), True)
chk("Azure RBAC for Kubernetes", g("aadProfile", "enableAzureRbac"), True)
chk("API allowed address ranges (count, values not shown)", len(g("apiServerAccessProfile", "authorizedIpRanges") or []), 1)
chk("OIDC issuer", g("oidcIssuerProfile", "enabled"), True)
chk("workload identity", g("securityProfile", "workloadIdentity", "enabled"), True)
chk("run command disabled", g("apiServerAccessProfile", "disableRunCommand"), True)
chk("network plugin mode", g("networkProfile", "networkPluginMode"), "overlay")
chk("data plane", g("networkProfile", "networkDataplane"), "cilium")
chk("network policy engine", g("networkProfile", "networkPolicy"), "cilium")
chk("image cleaner", g("securityProfile", "imageCleaner", "enabled"), True)
chk("encryption at host (node pool)", ((c.get("agentPoolProfiles") or [{}])[0]).get("enableEncryptionAtHost"), True)
print(f"__FAILS__={fails}")
PY
)
printf '%s\n' "$R" | grep -v '^__FAILS__='
N=$(printf '%s\n' "$R" | sed -n 's/^__FAILS__=//p')
FAILS=$((FAILS + ${N:-1}))

head1 "proof: the shared admin certificate is refused"
T=$(mktemp)
if az aks get-credentials -g "$RG" -n "$CLUSTER" --admin --file "$T" >/dev/null 2>&1; then
  bad "an admin kubeconfig was issued, local accounts are NOT off"
else
  ok "Azure refused to issue an admin kubeconfig"
fi
rm -f "$T"

head1 "your Entra identity inside the cluster"
if [ "$(kubectl --kubeconfig "$KCFG" auth can-i '*' '*' 2>/dev/null)" = yes ]; then ok "cluster admin through the Azure role"; else bad "not cluster admin"; fi
P=$(kubectl --kubeconfig "$KCFG" get pods -n kube-system --no-headers 2>/dev/null)
info "kube-system pods running: $(printf '%s\n' "$P" | awk '$3=="Running"' | wc -l), of which Cilium: $(printf '%s\n' "$P" | grep -c '^cilium')"

head1 "GitOps (Flux)"
if kubectl --kubeconfig "$KCFG" get ns flux-system >/dev/null 2>&1; then
  st() { kubectl --kubeconfig "$KCFG" -n flux-system get "$1" flux-system -o jsonpath="{.status.conditions[?(@.type==\"$2\")].status}" 2>/dev/null; }
  # why KIND [NAME]: Flux's own Ready message, shortened and masked (no addresses, tokens or credentials in URLs)
  why() { kubectl --kubeconfig "$KCFG" -n flux-system get "$1" "${2:-flux-system}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].message}' 2>/dev/null \
    | tr '\n' ' ' | sed -E 's#[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+#x.x.x.x#g; s#(gh[pousr]_|github_pat_)[A-Za-z0-9_]+#<token>#g; s#://[^/@ ]+@#://<cred>@#g' | cut -c1-220; }
  if [ "$(st gitrepository Ready)" = True ]; then ok "source Ready (GitHub App, read-only, one repo)"; else bad "source not Ready: $(why gitrepository)"; fi
  if [ "$(st gitrepository SourceVerified)" = True ]; then ok "HEAD commit signature verified"; else bad "commit signature not verified: $(why gitrepository)"; fi
  if [ "$(st kustomization Ready)" = True ]; then ok "kustomization Ready ($(kubectl --kubeconfig "$KCFG" -n flux-system get kustomization flux-system -o jsonpath='{.spec.path}'))"; else bad "kustomization not Ready: $(why kustomization)"; fi
  if kubectl --kubeconfig "$KCFG" -n flux-system get secret sops-age >/dev/null 2>&1; then bad "the SOPS age key is on this cluster"; else ok "no SOPS age key on this cluster"; fi
  K3S="${K3S_KUBECONFIG:-$HOME/.kube/k3s.yaml}"
  # Different Apps always have different private keys, so compare the keys by hash (nothing shown).
  appid() { kubectl --kubeconfig "$1" -n flux-system get secret flux-system -o jsonpath='{.data.githubAppPrivateKey}' 2>/dev/null | sha256sum | cut -c1-16; }
  if [ -f "$K3S" ]; then
    A=$(appid "$KCFG"); B=$(appid "$K3S"); E0=$(printf '' | sha256sum | cut -c1-16)
    if [ "$A" != "$E0" ] && [ "$A" != "$B" ]; then ok "AKS uses its own GitHub App, not the k3s one (private keys compared by hash, nothing shown)"; else bad "AKS uses the same GitHub App as k3s, or none"; fi
  else
    info "k3s kubeconfig not found, separate-App check skipped"
  fi
  E=$(kubectl --kubeconfig "$KCFG" get ns flux-system -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}')
  if [ "$E" = restricted ]; then ok "flux-system namespace enforces Pod Security 'restricted'"; else bad "Pod Security on flux-system: ${E:-none}"; fi

  head1 "first app: podinfo, deployed by Flux from the same signed commit"
  kst() { kubectl --kubeconfig "$KCFG" -n flux-system get kustomization podinfo -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null; }
  for _ in $(seq 1 18); do [ "$(kst)" = True ] && break; sleep 10; done
  if [ "$(kst)" = True ]; then
    SRC=$(kubectl --kubeconfig "$KCFG" -n flux-system get gitrepository flux-system -o jsonpath='{.status.artifact.revision}')
    APP=$(kubectl --kubeconfig "$KCFG" -n flux-system get kustomization podinfo -o jsonpath='{.status.lastAppliedRevision}')
    ok "Flux Kustomization podinfo Ready"
    if [ -n "$SRC" ] && [ "$SRC" = "$APP" ]; then ok "podinfo applied from the verified commit ${SRC##*:}"; else bad "podinfo applied from a different revision than the verified source"; fi
    if [ "$(kubectl --kubeconfig "$KCFG" -n podinfo get deploy podinfo -o jsonpath='{.status.availableReplicas}' 2>/dev/null)" = 2 ]; then ok "2 of 2 podinfo pods running"; else bad "podinfo pods not running"; fi
    E=$(kubectl --kubeconfig "$KCFG" get ns podinfo -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}')
    if [ "$E" = restricted ]; then ok "podinfo namespace enforces Pod Security 'restricted'"; else bad "Pod Security on podinfo: ${E:-none}"; fi
    IMGSPEC=$(kubectl --kubeconfig "$KCFG" -n podinfo get deploy podinfo -o jsonpath='{.spec.template.spec.containers[0].image}')
    DG="sha256:${IMGSPEC##*@sha256:}"
    if printf '%s' "$DG" | grep -Eq '^sha256:[0-9a-f]{64}$' && kubectl --kubeconfig "$KCFG" -n podinfo get pods -l app.kubernetes.io/name=podinfo -o jsonpath='{.items[*].status.containerStatuses[*].imageID}' | grep -q "$DG"; then
      ok "running pods use exactly the pinned digest"
    else
      bad "image not pinned by digest, or running a different digest"
    fi
    # A new pod can be refused for a moment until the policy engine knows it, so both pods try 10 times.
    IMG="ghcr.io/stefanprodan/podinfo@$DG"
    # shellcheck disable=SC2016  # the $ signs are for the test pod's shell, not this one
    ov() { IMG="$IMG" python3 -c '
import json,os
loop = "for n in 1 2 3 4 5 6 7 8 9 10; do c=$(curl -s -o /dev/null -w %{http_code} --max-time 3 http://podinfo:9898/healthz); echo try$n=$c; [ \"$c\" = 200 ] && break; sleep 2; done"
print(json.dumps({"spec":{"automountServiceAccountToken":False,"securityContext":{"runAsNonRoot":True,"runAsUser":65532,"seccompProfile":{"type":"RuntimeDefault"}},
 "containers":[{"name":"t","image":os.environ["IMG"],"command":["sh","-c",loop],
 "securityContext":{"allowPrivilegeEscalation":False,"readOnlyRootFilesystem":True,"capabilities":{"drop":["ALL"]}}}]}}))'; }
    kubectl --kubeconfig "$KCFG" -n podinfo delete pod np-client np-stranger --ignore-not-found >/dev/null 2>&1
    kubectl --kubeconfig "$KCFG" -n podinfo run np-client --image="$IMG" --restart=Never --labels=podinfo-client=true --overrides="$(ov)" >/dev/null 2>&1
    kubectl --kubeconfig "$KCFG" -n podinfo run np-stranger --image="$IMG" --restart=Never --overrides="$(ov)" >/dev/null 2>&1
    for pd in np-client np-stranger; do for _ in $(seq 1 30); do
      case "$(kubectl --kubeconfig "$KCFG" -n podinfo get pod "$pd" -o jsonpath='{.status.phase}' 2>/dev/null)" in Succeeded|Failed) break;; esac; sleep 3; done; done
    A=$(kubectl --kubeconfig "$KCFG" -n podinfo logs np-client 2>/dev/null | tr '\n' ' ')
    B=$(kubectl --kubeconfig "$KCFG" -n podinfo logs np-stranger 2>/dev/null | tr '\n' ' ')
    info "client: $A"
    info "stranger: $B"
    if printf '%s' "$A" | grep -q '=200'; then ok "a pod labelled as client gets HTTP 200"; else bad "the labelled client never got HTTP 200"; fi
    if printf '%s' "$B" | grep -q '=200'; then bad "an unlabelled pod reached podinfo: NetworkPolicy NOT enforced"
    elif printf '%s' "$B" | grep -q 'try10='; then ok "an unlabelled pod is blocked on all 10 tries (Cilium enforces the NetworkPolicy)"
    else bad "the unlabelled test pod did not finish its 10 tries"; fi
    kubectl --kubeconfig "$KCFG" -n podinfo delete pod np-client np-stranger --ignore-not-found --wait=false >/dev/null 2>&1
    O=$(kubectl --kubeconfig "$KCFG" -n podinfo run psa-test --image="$IMG" --restart=Never --dry-run=server --overrides='{"spec":{"containers":[{"name":"x","image":"'"$IMG"'","securityContext":{"privileged":true}}]}}' 2>&1)
    if printf '%s' "$O" | grep -q 'violates PodSecurity'; then ok "a privileged pod is refused by Pod Security (dry run, nothing created)"; else bad "a privileged pod was not refused"; fi
  else
    bad "Flux Kustomization podinfo not Ready after 3 minutes: $(why kustomization podinfo)"
  fi
else
  info "Flux is not installed on this cluster yet (run: scripts/session.sh flux)"
fi

printf '\n'
if [ "$FAILS" = 0 ]; then printf '%sAll checks passed. Nothing was changed (the two test pods are removed).%s\n' "$GR" "$X"; else printf '%s%s check(s) failed. Nothing was changed (the two test pods are removed).%s\n' "$RD" "$FAILS" "$X"; exit 1; fi
