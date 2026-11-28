#!/usr/bin/env bash
# Install the quickstart from inside the cluster by running `make deploy`.
# Configuration comes from the Job environment (see templates/job.yaml).
set -euo pipefail

log() { printf '\n=== %s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

WORK="${HOME:?}"
BIN="${WORK}/bin"
SRC="${WORK}/src"
mkdir -p "${BIN}"
export PATH="${BIN}:${PATH}"

# ── Client tools ──────────────────────────────────────────────────
fetch_tool() {
  local url="$1" sha="$2" member="$3" archive="${WORK}/download.tar.gz"
  curl --fail --silent --show-error --location --retry 5 -o "${archive}" "${url}"
  echo "${sha}  ${archive}" | sha256sum --check --quiet
  tar -xzf "${archive}" -C "${WORK}" "${member}"
  install -m 0755 "${WORK}/${member}" "${BIN}/$(basename "${member}")"
  rm -f "${archive}"
}

log "Installing oc and helm"
fetch_tool "${OC_URL}" "${OC_SHA256}" oc
fetch_tool "${HELM_URL}" "${HELM_SHA256}" linux-amd64/helm

# The Makefile and its scripts expect a current context.
SA_DIR=/var/run/secrets/kubernetes.io/serviceaccount
export KUBECONFIG="${WORK}/kubeconfig"
cat >"${KUBECONFIG}" <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: in-cluster
    cluster:
      server: https://kubernetes.default.svc
      certificate-authority: ${SA_DIR}/ca.crt
users:
  - name: installer
    user:
      tokenFile: ${SA_DIR}/token
contexts:
  - name: in-cluster
    context:
      cluster: in-cluster
      user: installer
current-context: in-cluster
EOF

# ── Prerequisites ─────────────────────────────────────────────────
log "Waiting for the OpenShift AI Llama Stack API"
deadline=$((SECONDS + PREREQUISITE_TIMEOUT_SECONDS))
until oc get crd llamastackdistributions.llamastack.io >/dev/null 2>&1; do
  if [[ "${ENABLE_LLAMA_STACK}" == "true" ]]; then
    for dsc in $(oc get datasciencecluster -o name 2>/dev/null || true); do
      oc patch "${dsc}" --type=merge \
        -p '{"spec":{"components":{"llamastackoperator":{"managementState":"Managed"}}}}' ||
        echo "WARN: could not patch ${dsc}; will retry"
    done
  fi
  if ((SECONDS >= deadline)); then
    fail "LlamaStackDistribution CRD not found. Install the Red Hat OpenShift AI operator and create a DataScienceCluster, then sync the field-content Application again."
  fi
  sleep 20
done

if ! oc get storageclass gp3-csi >/dev/null 2>&1; then
  echo "WARN: storage class gp3-csi not found. The bundled Kafka uses it by default."
fi

# ── Source ────────────────────────────────────────────────────────
log "Cloning ${REPO_URL} at ${REPO_REVISION}"
rm -rf "${SRC}"
git init --quiet "${SRC}"
git -C "${SRC}" fetch --quiet --depth 1 "${REPO_URL}" "${REPO_REVISION}"
git -C "${SRC}" checkout --quiet FETCH_HEAD
cd "${SRC}"

# ── ADNR_LLM_URL must be an OpenAI-compatible base ending in /v1 ──
ADNR_LLM_URL="${ADNR_LLM_URL%/}"
[[ "${ADNR_LLM_URL}" == */v1 ]] || ADNR_LLM_URL="${ADNR_LLM_URL}/v1"
export ADNR_LLM_URL ADNR_LLM_ID ADNR_LLM_TOKEN

enable_ran=false
if [[ -n "${RAN_DETECT_URL}" && -n "${RAN_CLASSIFY_URL}" ]]; then
  enable_ran=true
  export ADNR_DETECT_INFERENCE_URL="${RAN_DETECT_URL}"
  export ADNR_CLASSIFY_INFERENCE_URL="${RAN_CLASSIFY_URL}"
  export ADNR_DETECT_TOKEN ADNR_CLASSIFY_TOKEN
fi

# ── Deploy ────────────────────────────────────────────────────────
# Mock AAP and mock ServiceNow: automation results are simulated.
export NAMESPACE="${APP_NAMESPACE}"
export EDGE_NAMESPACE="${APP_EDGE_NAMESPACE}"
export FRONTEND_AUTH_ENABLED="${APP_FRONTEND_AUTH}"
export CLUSTER_COUNT=1
export EDGE_GITOPS=helm
export EDGE_HEALER_ENABLED=false
export ENABLE_NETWORK_REMEDIATION=true
export ENABLE_TELCO_ORAN="${enable_ran}"
export ENABLE_AAP_MOCK=true
export ENABLE_SERVICENOW_MOCK=true
export ENABLE_LIGHTSPEED=false
export ENABLE_CPU_DEMO=false
export ENABLE_LOKISTACK=false
export GITOPS_REPO_URL="${REPO_URL}"
export GITOPS_REVISION="${REPO_REVISION}"

log "Running make deploy (RAN enabled: ${enable_ran})"
# --silent keeps make from echoing commands that contain the model token.
make --silent deploy

# ── Report access details to RHDP ─────────────────────────────────
route_url() {
  local host
  host=$(oc get route "$1" -n "${NAMESPACE}" -o jsonpath='{.spec.host}')
  [[ -n "${host}" ]] || fail "route $1 has no host"
  printf 'https://%s' "${host}"
}

log "Publishing user info"
info_args=(
  --from-literal=demo_title="AI-Driven Network Remediation"
  --from-literal=network_dashboard_url="$(route_url hub-frontend)"
  --from-literal=app_namespace="${NAMESPACE}"
  --from-literal=edge_namespace="${EDGE_NAMESPACE}"
)
if [[ "${enable_ran}" == "true" ]]; then
  info_args+=(--from-literal=ran_dashboard_url="$(route_url hub-ran-frontend)")
fi
oc create configmap adnr-userinfo -n "${NAMESPACE}" "${info_args[@]}" \
  --dry-run=client -o yaml |
  oc label --local -f - demo.redhat.com/userinfo= \
    demo.redhat.com/application=ai-driven-network-remediation -o yaml |
  oc apply -f -

log "Installation complete"
