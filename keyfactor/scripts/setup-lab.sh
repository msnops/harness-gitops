#!/usr/bin/env bash
# One-time lab setup: kind + Vault (dev mode) + two PKI CAs + Kubernetes auth. Safe to re-run.
set -euo pipefail

# USE_CURRENT_CONTEXT=1 installs into the cluster kubectl already points at (e.g. Floci EKS)
if [ -z "${USE_CURRENT_CONTEXT:-}" ]; then
  kind get clusters | grep -qx certlab || kind create cluster --name certlab
  kubectl config use-context kind-certlab
fi
helm repo add hashicorp https://helm.releases.hashicorp.com --force-update
helm upgrade --install vault hashicorp/vault -n vault --create-namespace \
  --set server.dev.enabled=true --set injector.enabled=false
kubectl -n vault wait --for=condition=Ready pod/vault-0 --timeout=180s

kubectl create namespace certlab --dry-run=client -o yaml | kubectl apply -f -
kubectl -n certlab create serviceaccount vault-auth --dry-run=client -o yaml | kubectl apply -f -

kubectl -n vault exec -i vault-0 -- sh -eu <<'VAULT'
for type in internal external; do
  m="pki_$type"
  vault secrets list | grep -q "^$m/" || vault secrets enable -path="$m" pki
  vault secrets tune -max-lease-ttl=87600h "$m"
  vault read "$m/cert/ca" >/dev/null 2>&1 ||
    vault write "$m/root/generate/internal" common_name="Lab $type CA" ttl=87600h >/dev/null
  vault write "$m/roles/lab" allowed_domains=lab.local allow_subdomains=true max_ttl=2160h >/dev/null
done

vault policy write cert-issuer - <<'POLICY'
path "pki_internal/sign/lab"  { capabilities = ["update"] }
path "pki_external/sign/lab"  { capabilities = ["update"] }
POLICY

vault auth list | grep -q '^kubernetes/' || vault auth enable kubernetes
vault write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc
vault write auth/kubernetes/role/cert-issuer bound_service_account_names=vault-auth \
  bound_service_account_namespaces=certlab token_policies=cert-issuer ttl=10m
VAULT
# Certificate stores: two OpenBao servers (dev, non-dev) with namespaces, like hcvdev and hcv
helm repo add openbao https://openbao.github.io/openbao-helm --force-update
store() {  # <release/k8s namespace> <vault namespaces...>
  rel="$1"; shift
  helm upgrade --install "$rel" openbao/openbao -n "$rel" --create-namespace \
    --set fullnameOverride="$rel" --set server.dev.enabled=true --set injector.enabled=false
  kubectl -n "$rel" wait --for=condition=Ready "pod/$rel-0" --timeout=180s
  for ns in "$@"; do
    kubectl -n "$rel" exec -i "$rel-0" -- env NS="$ns" sh -eu <<'BAO'
bao namespace list | grep -qx "$NS/" || bao namespace create "$NS"
export BAO_NAMESPACE="$NS"
bao secrets list | grep -q '^kv/' || bao secrets enable -path=kv -version=2 kv
echo 'path "kv/data/tls/*" { capabilities = ["create", "read", "update"] }' | bao policy write cert-writer -
bao auth list | grep -q '^kubernetes/' || bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc
bao write auth/kubernetes/role/cert-writer bound_service_account_names=vault-auth \
  bound_service_account_namespaces=certlab token_policies=cert-writer ttl=10m
BAO
  done
}
store bao-dev sysdev1
store bao syssit1 sysprod1
echo "Lab ready."
