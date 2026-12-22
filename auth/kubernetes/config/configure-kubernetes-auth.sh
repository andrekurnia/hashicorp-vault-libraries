#!/usr/bin/env bash
# Registers the Kubernetes API endpoint with Vault for the `kubernetes/` auth mount
# (POST auth/kubernetes/config). Run on an operator workstation that holds a Vault
# token allowed to write auth/kubernetes/config.
#
# Required environment:
#   VAULT_ADDR               Vault address, e.g. https://<VAULT_ADDR>
#   VAULT_TOKEN              operator token (never hard-code it)
#   K8S_HOST                 Kubernetes API base URL, e.g. https://<K8S_API_SERVER>:6443
#   K8S_CA_CERT              path to the Kubernetes API server CA certificate (PEM)
#   K8S_REVIEWER_JWT_FILE    path to a file holding a token for a service account
#                            bound to the system:auth-delegator ClusterRole
#
# If Vault itself runs in a Kubernetes pod with a service account bound to
# system:auth-delegator, you can omit K8S_CA_CERT and K8S_REVIEWER_JWT_FILE and
# pass only kubernetes_host: Vault 1.9.3+ then uses the pod's local CA file and
# service account token. Set disable_local_ca_jwt=true to turn that off (Vault 1.9+).
set -euo pipefail

: "${VAULT_ADDR:?export VAULT_ADDR=https://<VAULT_ADDR> first}"
: "${K8S_HOST:?export K8S_HOST=https://<K8S_API_SERVER>:6443 first}"
: "${K8S_CA_CERT:?export K8S_CA_CERT=/path/to/k8s-ca.crt first}"
: "${K8S_REVIEWER_JWT_FILE:?export K8S_REVIEWER_JWT_FILE=/path/to/reviewer-token first}"

# kubernetes_ca_cert=@file reads the PEM from disk so it never appears in shell history.
# The reviewer JWT is read from disk the same way. Neither value is echoed here.
vault write auth/kubernetes/config \
  kubernetes_host="$K8S_HOST" \
  kubernetes_ca_cert=@"$K8S_CA_CERT" \
  token_reviewer_jwt=@"$K8S_REVIEWER_JWT_FILE" \
  disable_local_ca_jwt=true

# Show only non-sensitive configuration fields (never the CA PEM or the reviewer JWT).
vault read -format=json auth/kubernetes/config \
  | grep -E '"(kubernetes_host|disable_local_ca_jwt|token_reviewer_jwt_set)"'
