#!/usr/bin/env bash
# Idempotent, re-runnable bootstrap for the `core` (default) or `full` tier: Talos cluster
# (Docker provisioner) + Cilium + Argo CD + AppProject + app-of-apps. This is the one
# manual-apply exception build-spec P4 allows — everything after this point is
# GitOps-managed via Argo CD syncing apps/core/ (always) and apps/full/ (TIER=full only).
#
# TIER only gates which Applications get synced (apps/core/ vs apps/core/+apps/full/), i.e.
# what actually runs and consumes cluster resources -- it does NOT skip any of this script's own
# secret-provisioning steps below (7-14 create IAM/Tetragon/etc. secrets and namespaces
# unconditionally). A TIER=core run leaves those secrets unused rather than never-created: safer
# and far simpler than threading tier-conditionals through this script's own numbered,
# trap-chained secret handling, at the cost of a few harmless idle Secrets/namespaces when
# TIER=core -- not a resource cost worth the added risk to the one script here that handles
# real credential material.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-resilience-lab}"
TIER="${TIER:-core}"
case "$TIER" in
  core|full) ;;
  *) echo "unknown TIER '$TIER' -- expected 'core' or 'full' (see README.md's tier table); 'dr' has no bootstrap.install.sh support yet, use \`make lab-dr\`'s own message for why" >&2; exit 1 ;;
esac

TALOS_VERSION="v1.13.7"
KUBERNETES_VERSION="1.36.2"
CILIUM_CHART_VERSION="1.19.6"
ARGOCD_VERSION="v3.4.5"
WORKERS="${WORKERS:-2}"
# Defaults assume a host with real headroom (~20GB+ free) -- see the comment at the
# `talosctl cluster create` call below for why 8/6GB isn't arbitrary. Override both for a
# smaller host; WORKERS=0 (control-plane doubles as worker -- untainted for scheduling below,
# step 4) plus a much smaller MEMORY_CONTROLPLANES is the realistic shape for a single laptop
# rather than trying to shrink three separately-sized nodes down individually.
MEMORY_CONTROLPLANES="${MEMORY_CONTROLPLANES:-8GB}"
MEMORY_WORKERS="${MEMORY_WORKERS:-6GB}"
# talosctl gives each node 2 CPUs by default, which starves a single-node cluster.
CPUS_CONTROLPLANES="${CPUS_CONTROLPLANES:-2.0}"

# This instance's repo URL comes from platform.env, which `make init` rewrites for a fork.
# shellcheck source=../platform.env
source "$REPO_ROOT/platform.env"
# Dedicated per-cluster talosconfig, not the shared ~/.talos/config: `talosctl cluster
# destroy` doesn't clean up the shared config's context entry, so a second create
# collides with the stale one and silently gets renamed ("resilience-lab-1", "-2", ...),
# breaking every later --context reference. Owning this path lets us just overwrite it.
TALOSCONFIG="$HOME/.talos/clusters/${CLUSTER_NAME}/talosconfig"
export TALOSCONFIG

for bin in talosctl kubectl helm sops; do
  command -v "$bin" >/dev/null || { echo "missing required binary: $bin" >&2; exit 1; }
done

echo "==> [1/14] Talos cluster (docker provisioner, pinned $TALOS_VERSION / k8s $KUBERNETES_VERSION)"
# `talosctl cluster show` exits 0 even for a nonexistent cluster (empty NODES table), so
# existence is checked against the actual docker container the provisioner creates.
if docker ps -a --format '{{.Names}}' | grep -q "^${CLUSTER_NAME}-controlplane-1$"; then
  echo "    cluster '$CLUSTER_NAME' already exists — skipping create (destroy first for a clean run)"
else
  # --memory-controlplanes/--memory-workers override the provisioner's 2GiB-per-node
  # default. At 2GiB, etcd+kube-apiserver+kube-controller-manager+kube-scheduler+
  # kubelet+cilium-envoy+kube-proxy on the control-plane node hit sustained >90%
  # memory usage once real workloads (Loki, MinIO, Velero, Argo Workflows) landed —
  # kube-controller-manager crash-looped for hours on probe timeouts before this was
  # diagnosed as memory pressure, not a config bug. These values assume a host with
  # real headroom (~20GB+ free); MEMORY_CONTROLPLANES/MEMORY_WORKERS/WORKERS above override
  # these for a tighter deployment. --memory-workers is passed even when WORKERS=0 --
  # talosctl accepts it as a no-op with no worker nodes to apply it to, simpler than
  # conditionally omitting the flag.
  # Single node: ask Talos to allow scheduling. Removing the taint by hand does not stick, because
  # Talos reconciles it back.
  SINGLE_NODE_PATCH=()
  if [ "$WORKERS" = "0" ]; then
    SINGLE_NODE_PATCH=(--config-patch-controlplanes '{"cluster":{"allowSchedulingOnControlPlanes":true}}')
  fi
  talosctl cluster create docker \
    --name "$CLUSTER_NAME" \
    --image "ghcr.io/siderolabs/talos:${TALOS_VERSION}" \
    --kubernetes-version "$KUBERNETES_VERSION" \
    --workers "$WORKERS" \
    --memory-controlplanes "$MEMORY_CONTROLPLANES" \
    --memory-workers "$MEMORY_WORKERS" \
    --cpus-controlplanes "$CPUS_CONTROLPLANES" \
    --talosconfig-destination "$TALOSCONFIG" \
    --config-patch @"$REPO_ROOT/platform/talos/patches/common.yaml" \
    --config-patch-controlplanes @"$REPO_ROOT/platform/talos/patches/control-plane.yaml" \
    "${SINGLE_NODE_PATCH[@]}"
fi

echo "==> [2/14] Merging kubeconfig and waiting for the API server"
# Re-run on both branches: `cluster create` only auto-merges kubeconfig on the create path,
# and the "already exists" branch needs a fresh context set up too. `talosctl kubeconfig`
# needs an explicit node target against a fresh single-context talosconfig (it has no
# implicit default) — read it from docker rather than assume the provisioner's usual
# "first node gets .2" convention.
CP_IP="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "${CLUSTER_NAME}-controlplane-1")"
talosctl kubeconfig --talosconfig "$TALOSCONFIG" --nodes "$CP_IP" --force >/dev/null
kubectl config use-context "admin@${CLUSTER_NAME}" >/dev/null
until kubectl get --raw=/readyz >/dev/null 2>&1; do sleep 2; done

# Before changing anything on a cluster that already exists.
# shellcheck source=guard.sh
source "$REPO_ROOT/bootstrap/guard.sh"
require_approval "$REPO_ROOT" "${ADMIN_SIGNERS:-}"

echo "==> [3/14] Installing Cilium $CILIUM_CHART_VERSION (CNI is not an Argo CD sync-wave — see platform/talos/README.md)"
helm repo add cilium https://helm.cilium.io/ >/dev/null 2>&1 || true
helm repo update cilium >/dev/null
# Talos-specific settings per docs.siderolabs.com/kubernetes-guides/cni/deploying-cilium:
# Cilium's default capability set assumes a bare-metal/VM node; Talos-in-Docker's outer
# container has a narrower bounding set, so cleanCiliumState's init container fails
# ("unable to apply caps: operation not permitted") without the explicit, narrower list
# below. SYS_MODULE is deliberately absent — Talos doesn't allow workloads to load kernel
# modules. cgroup.autoMount is off because Talos doesn't automount cgroupv2 the way a
# typical distro does.
# The chart's second operator replica can never schedule on a single node (host ports).
OPERATOR_REPLICAS=$(( WORKERS == 0 ? 1 : 2 ))
helm upgrade --install cilium cilium/cilium \
  --set operator.replicas="$OPERATOR_REPLICAS" \
  --version "$CILIUM_CHART_VERSION" \
  --namespace kube-system \
  --set ipam.mode=kubernetes \
  --set kubeProxyReplacement=false \
  --set cgroup.autoMount.enabled=false \
  --set cgroup.hostRoot=/sys/fs/cgroup \
  --set securityContext.capabilities.ciliumAgent="{CHOWN,KILL,NET_ADMIN,NET_RAW,IPC_LOCK,SYS_ADMIN,SYS_RESOURCE,DAC_OVERRIDE,FOWNER,SETGID,SETUID}" \
  --set securityContext.capabilities.cleanCiliumState="{NET_ADMIN,SYS_ADMIN,SYS_RESOURCE}" \
  --set encryption.enabled=true \
  --set encryption.type=wireguard \
  --set hubble.enabled=true \
  --set hubble.relay.enabled=true \
  --set hubble.ui.enabled=true \
  --set resources.requests.cpu=100m \
  --set resources.requests.memory=256Mi \
  --set resources.limits.memory=512Mi \
  --set operator.resources.requests.cpu=50m \
  --set operator.resources.requests.memory=128Mi \
  --set operator.resources.limits.memory=256Mi \
  --set hubble.relay.resources.requests.cpu=50m \
  --set hubble.relay.resources.requests.memory=128Mi \
  --set hubble.relay.resources.limits.memory=256Mi \
  --set hubble.ui.backend.resources.requests.cpu=25m \
  --set hubble.ui.backend.resources.requests.memory=64Mi \
  --set hubble.ui.backend.resources.limits.memory=128Mi \
  --set hubble.ui.frontend.resources.requests.cpu=25m \
  --set hubble.ui.frontend.resources.requests.memory=32Mi \
  --set hubble.ui.frontend.resources.limits.memory=64Mi \
  --wait --timeout 10m
# CPU is requests-only, deliberately -- a CPU *limit* causes throttling under legitimate
# load, which reads to Kubernetes as slow/unhealthy and can itself trigger the exact kind
# of probe-failure restart loop this change is trying to prevent (matches the real
# kube-controller-manager crash-loop already documented above this block, root-caused to
# memory pressure, not a CPU limit -- same root-cause discipline applied forward). Memory
# gets both requests and limits: a runaway container should be cleanly OOMKilled and
# restarted on its own, not silently starve the whole node the way the real Elastic Agent
# fleet-server incident did (25GB RSS, no cgroup limit stopped it, host-wide memory/swap
# exhaustion, api-server timeouts cluster-wide) -- caught live, documented in CHANGELOG.md.

echo "==> [4/14] Waiting for nodes Ready"
kubectl wait --for=condition=Ready nodes --all --timeout=180s

if [ "$WORKERS" -eq 0 ]; then
  # Single-node: Kubernetes taints every control-plane node node-role.kubernetes.io/control-
  # plane:NoSchedule by default, same as any vanilla cluster -- nothing Talos- or
  # provisioner-specific removes it. With no separate worker node to take the load instead,
  # that taint leaves nothing schedulable at all, starting with Argo CD's own pods in the
  # very next step. Untainting here, not by patching every third-party Helm chart's own
  # tolerations (a couple dozen charts in this repo, most with no toleration knob at all).
  echo "    WORKERS=0 -- untainting the control-plane node so it can schedule regular workloads too"
  kubectl taint nodes --all node-role.kubernetes.io/control-plane- 2>&1 | grep -v 'not found' || true
fi

echo "==> [5/14] Installing Argo CD $ARGOCD_VERSION"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
# --server-side: same class of issue build-spec §2 flags for cert-manager CRDs.
# applicationsets.argoproj.io's schema exceeds client-side apply's 262144-byte
# last-applied-configuration annotation limit; server-side apply doesn't use that
# annotation at all. --force-conflicts covers re-running after a partial prior apply.
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=300s
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s

# Before any root app exists, so the first sync already honours the waves.
kubectl -n argocd patch cm argocd-cm --type merge --patch-file "$REPO_ROOT/bootstrap/argocd-cm-health.yaml"

echo "==> [6/14] Repo credential, AppProject (never 'default'), and app-of-apps (TIER=$TIER)"
SSH_KEY_TMP="$(mktemp)"
trap 'shred -u "$SSH_KEY_TMP" 2>/dev/null || rm -f "$SSH_KEY_TMP"' EXIT
# A public https repo (the default for a fork after `make init`) needs no credential at all;
# only an SSH REPO_URL gets the deploy key.
case "$REPO_URL" in
  git@*|ssh://*)
    sops --decrypt "$REPO_ROOT/bootstrap/secrets/argocd-repo-key.enc.yaml" \
      | awk '/^argocd_ssh_private_key:/{f=1;next} f' | sed 's/^    //' > "$SSH_KEY_TMP"
    kubectl -n argocd create secret generic dora-blueprint-repo \
      --from-literal=type=git \
      --from-literal=url="$REPO_URL" \
      --from-file=sshPrivateKey="$SSH_KEY_TMP" \
      --dry-run=client -o yaml \
      | kubectl label -f - --local -o yaml argocd.argoproj.io/secret-type=repository \
      | kubectl apply -f -
    ;;
  *) echo "    $REPO_URL is https -- no repository credential needed (repo must be public)" ;;
esac

kubectl apply -n argocd -f "$REPO_ROOT/bootstrap/appproject-platform.yaml"
kubectl apply -n argocd -f "$REPO_ROOT/bootstrap/root-app.yaml"
if [ "$TIER" = "full" ]; then
  echo "    TIER=full — also applying root-app-full (IAM, Tetragon, Trivy Operator)"
  kubectl apply -n argocd -f "$REPO_ROOT/bootstrap/root-app-full.yaml"
fi

# cilium-policies (core tier) includes a policy in `lam`, which only the full tier creates.
kubectl create namespace lam --dry-run=client -o yaml | kubectl apply -f -

echo "==> [7/14] cert-manager Intermediate CA secret"
# cert-manager's ca-type ClusterIssuer (infrastructure/cert-manager/cluster-issuer.yaml)
# reads this secret directly — it needs to exist before that Application syncs
# successfully, same "manual step creates the Secret, GitOps references it via
# existingSecret/secretName" pattern as MinIO/Velero below and the Argo CD repo
# credential above. tls.crt is the full chain (Intermediate + Root, in that order) —
# leaf certs need the whole chain to verify back to a client's trusted Root, not just
# the immediate issuer. See docs/runbooks/pki-root-ca-issuance.md for how these were
# generated.
kubectl create namespace cert-manager --dry-run=client -o yaml | kubectl apply -f -

CERT_CA_TMP="$(mktemp)"
trap 'shred -u "$SSH_KEY_TMP" "$CERT_CA_TMP" 2>/dev/null || rm -f "$SSH_KEY_TMP" "$CERT_CA_TMP"' EXIT
sops --decrypt "$REPO_ROOT/infrastructure/cert-manager/secrets/intermediate-ca.enc.yaml" > "$CERT_CA_TMP"
CERT_CA_CRT_TMP="$(mktemp)"
CERT_CA_KEY_TMP="$(mktemp)"
awk '/^tls_crt:/{f=1;next} /^tls_key:/{f=0} f' "$CERT_CA_TMP" | sed 's/^    //' > "$CERT_CA_CRT_TMP"
awk '/^tls_key:/{f=1;next} f' "$CERT_CA_TMP" | sed 's/^    //' > "$CERT_CA_KEY_TMP"

kubectl -n cert-manager create secret tls intermediate-ca \
  --cert="$CERT_CA_CRT_TMP" --key="$CERT_CA_KEY_TMP" \
  --dry-run=client -o yaml | kubectl apply -f -
rm -f "$CERT_CA_TMP" "$CERT_CA_CRT_TMP" "$CERT_CA_KEY_TMP"

echo "==> [8/14] IAM secrets (OpenLDAP bind password, Keycloak admin, OIDC client secrets)"
# Same "manual step creates the Secret(s), GitOps references them" pattern as every
# other credential in this repo. One encrypted source
# (infrastructure/keycloak/secrets/iam-secrets.enc.yaml), several K8s Secrets across
# namespaces since Secrets don't cross namespace boundaries: openldap-admin (the
# directory's own bind password), keycloak-admin (Keycloak's own bootstrap admin user),
# and the two OIDC client secrets duplicated into both their consuming app's namespace
# AND keycloak's own namespace -- infrastructure/keycloak/configure-realm.sh (run
# separately, once Keycloak is actually up) needs its own copy of the same secrets the
# client apps hold, to configure the matching client credentials via kcadm.sh.
kubectl create namespace openldap --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace keycloak --dry-run=client -o yaml | kubectl apply -f -

IAM_TMP="$(mktemp)"
trap 'shred -u "$SSH_KEY_TMP" "$IAM_TMP" 2>/dev/null || rm -f "$SSH_KEY_TMP" "$IAM_TMP"' EXIT
sops --decrypt "$REPO_ROOT/infrastructure/keycloak/secrets/iam-secrets.enc.yaml" > "$IAM_TMP"
LDAP_BIND_PW="$(awk '/^ldap_bind_password:/ {print $2}' "$IAM_TMP")"
ARGOCD_OIDC_SECRET="$(awk '/^argocd_oidc_client_secret:/ {print $2}' "$IAM_TMP")"
GRAFANA_OIDC_SECRET="$(awk '/^grafana_oidc_client_secret:/ {print $2}' "$IAM_TMP")"
KEYCLOAK_ADMIN_PW="$(awk '/^keycloak_admin_password:/ {print $2}' "$IAM_TMP")"
KEYCLOAK_POSTGRES_PW="$(awk '/^keycloak_postgres_password:/ {print $2}' "$IAM_TMP")"
# minio_oidc_client_secret doesn't exist until infrastructure/keycloak/configure-minio-oidc.sh
# has been run once against a live Keycloak (same bootstrapping order as the GLPI API token
# below) -- awk prints nothing rather than erring if the key is absent yet, so a first run
# before that script exists is a no-op here, not a hard failure.
MINIO_OIDC_SECRET="$(awk '/^minio_oidc_client_secret:/ {print $2}' "$IAM_TMP")"

kubectl -n openldap create secret generic openldap-admin \
  --from-literal=password="$LDAP_BIND_PW" \
  --dry-run=client -o yaml | kubectl apply -f -

# Duplicated into glpi's own namespace too, same "Secrets don't cross namespace
# boundaries" reason as every other cross-namespace credential here --
# infrastructure/glpi/configure-glpi-ldap.sh needs it to bind as cn=admin (the same
# LDAP admin DN Keycloak's own federation already uses, not a separate scoped bind
# user -- a real deployment should use a dedicated read-only bind account; this lab
# reuses the one admin DN it already has, stated plainly rather than silently done).
kubectl create namespace glpi --dry-run=client -o yaml | kubectl apply -f -
kubectl -n glpi create secret generic openldap-bind \
  --from-literal=password="$LDAP_BIND_PW" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl -n keycloak create secret generic keycloak-admin \
  --from-literal=password="$KEYCLOAK_ADMIN_PW" \
  --dry-run=client -o yaml | kubectl apply -f -

# Phase 8 follow-up: infrastructure/keycloak/postgres.yaml's own DB password -- key name
# "password" matches apps/full/keycloak.yaml's existingSecretKey: password, which the
# keycloakx chart reads directly (KC_DB_PASSWORD), and infrastructure/keycloak/postgres.yaml's
# own POSTGRES_PASSWORD env var reads the same secret/key.
kubectl -n keycloak create secret generic keycloak-db \
  --from-literal=password="$KEYCLOAK_POSTGRES_PW" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl -n keycloak create secret generic iam-secrets \
  --from-literal=ldapBindPassword="$LDAP_BIND_PW" \
  --from-literal=argocdClientSecret="$ARGOCD_OIDC_SECRET" \
  --from-literal=grafanaClientSecret="$GRAFANA_OIDC_SECRET" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl -n argocd create secret generic argocd-oidc-secret \
  --from-literal=oidc.keycloak.clientSecret="$ARGOCD_OIDC_SECRET" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl create namespace observability --dry-run=client -o yaml | kubectl apply -f -
kubectl -n observability create secret generic grafana-oidc-secret \
  --from-literal=clientSecret="$GRAFANA_OIDC_SECRET" \
  --dry-run=client -o yaml | kubectl apply -f -

if [ -n "$MINIO_OIDC_SECRET" ]; then
  kubectl create namespace velero --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n velero create secret generic minio-oidc-secret \
    --from-literal=clientSecret="$MINIO_OIDC_SECRET" \
    --dry-run=client -o yaml | kubectl apply -f -
else
  echo "    minio_oidc_client_secret not yet in iam-secrets.enc.yaml — skipping minio-oidc-secret"
  echo "    (run infrastructure/keycloak/configure-minio-oidc.sh once MinIO/Keycloak are up, add"
  echo "    the printed secret to iam-secrets.enc.yaml, then re-run this script)"
fi
rm -f "$IAM_TMP"

echo "==> [9/14] Argo CD OIDC + RBAC config"
# argocd-cm/argocd-rbac-cm are part of the raw upstream Argo CD manifest applied in step
# 5/10 above (not Helm-managed, so no valuesObject to add this to) -- patched here as an
# additive merge, same "manual step, survives a re-run" discipline as every other
# bootstrap change in this repo. issuer is the EXTERNAL LAN address
# (192.168.1.106:9083), not Keycloak's in-cluster Service name -- deliberate, not a
# shortcut: Keycloak detects its own issuer dynamically from each request's Host header,
# so a server-to-server call via the in-cluster name would get a different issuer string
# than the browser's authorization-code flow used, and Argo CD validates the token's
# `iss` claim against its configured issuer exactly. Requires
# `kubectl -n keycloak port-forward --address 192.168.1.106 svc/keycloak-keycloakx-http
# 9083:80` running for both the browser redirect AND argocd-server's own token/JWKS
# calls to reach Keycloak (confirmed hairpin NAT works for the latter -- see
# infrastructure/cilium/argocd/argocd-server.yaml's own comment).
# Real bug caught live (resilience pass): argocd-cm never set `url`, Argo CD's own field
# for its externally-reachable base address. Without it, Argo CD constructs its OIDC
# redirect_uri by guessing from the incoming request instead of a fixed value -- worked by
# coincidence as long as every login happened to arrive with a matching Host header, broke
# with "Invalid redirect URL: the protocol and host (including port) must match" once it
# didn't. Set explicitly so the redirect_uri Argo CD sends is always
# https://192.168.1.106:9080/auth/callback, matching exactly what's registered on the
# Keycloak client (infrastructure/keycloak/configure-realm.sh), not guessed per-request.
kubectl -n argocd patch cm argocd-cm --type merge -p "$(cat <<'PATCH'
{"data":{"url":"https://192.168.1.106:9080","oidc.config":"name: Keycloak\nissuer: http://192.168.1.106:9083/auth/realms/platform\nclientID: argocd\nclientSecret: $argocd-oidc-secret:oidc.keycloak.clientSecret\nrequestedScopes: [\"openid\", \"profile\", \"email\", \"groups\"]\n"}}
PATCH
)"

kubectl -n argocd patch cm argocd-rbac-cm --type merge -p "$(cat <<'PATCH'
{"data":{"policy.default":"role:readonly","policy.csv":"g, platform-admins, role:admin\ng, platform-viewers, role:readonly\n"}}
PATCH
)"

kubectl -n argocd rollout restart deploy/argocd-server
kubectl -n argocd rollout status deploy/argocd-server --timeout=120s

echo "==> [10/14] MinIO/Velero credentials"
# Namespace created here, not left to Argo CD's CreateNamespace=true on the minio/velero
# Applications — those sync asynchronously, and this step needs the namespace to exist
# right now, not eventually.
kubectl create namespace velero --dry-run=client -o yaml | kubectl apply -f -
# Velero's node-agent DaemonSet needs hostPath mounts to reach kubelet's pod volumes
# for File System Backup — the cluster's baseline Pod Security Standard rejects those
# outright ("forbidden: violates PodSecurity \"baseline:latest\": hostPath volumes"),
# same class of fix as local-path-storage's namespace label.
kubectl label namespace velero pod-security.kubernetes.io/enforce=privileged --overwrite

MINIO_CREDS_TMP="$(mktemp)"
# Replaces (doesn't add to) the earlier SSH_KEY_TMP trap — clean up both here.
trap 'shred -u "$SSH_KEY_TMP" "$MINIO_CREDS_TMP" 2>/dev/null || rm -f "$SSH_KEY_TMP" "$MINIO_CREDS_TMP"' EXIT
sops --decrypt "$REPO_ROOT/infrastructure/velero/secrets/minio-root-credentials.enc.yaml" > "$MINIO_CREDS_TMP"
MINIO_ROOT_USER="$(awk '/^rootUser:/ {print $2}' "$MINIO_CREDS_TMP")"
MINIO_ROOT_PASSWORD="$(awk '/^rootPassword:/ {print $2}' "$MINIO_CREDS_TMP")"

kubectl -n velero create secret generic minio-root-credentials \
  --from-literal=rootUser="$MINIO_ROOT_USER" \
  --from-literal=rootPassword="$MINIO_ROOT_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -

# Velero's AWS plugin wants an INI-format credentials file under a single key ("cloud"),
# not separate literals — same root credentials, different shape for a different consumer.
kubectl -n velero create secret generic cloud-credentials \
  --from-literal=cloud="$(printf '[default]\naws_access_key_id=%s\naws_secret_access_key=%s\n' "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD")" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "==> [11/14] Tetragon namespace (Phase 13 endpoint runtime security)"
# Same PSS-labeling pattern as velero's node-agent above: Tetragon's DaemonSet needs
# privileged+hostNetwork+hostPath for eBPF process visibility, which the cluster's own
# built-in PSS baseline controller rejects outright — confirmed live via a real admission
# denial before this label was added (see docs/exceptions/tetragon.md). The matching
# Kyverno exclude (require-pod-security-restricted.yaml) is the *second*, independent
# mechanism this needs — Kyverno re-implements the PSS check itself rather than deferring
# to this namespace label, so both are required, neither alone is sufficient.
kubectl create namespace tetragon --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace tetragon pod-security.kubernetes.io/enforce=privileged --overwrite

echo "==> [12/14] Grafana Alerting API token (Phase 9 detection)"
# infrastructure/observability/configure-grafana-alerting.sh creates this token, once,
# against a live Grafana instance -- can't be file-provisioned like the datasource/alert
# rule, since it's server-side secret material. Applied here into argo-workflows, the
# namespace that actually needs it (the ns-restore drill workflow reads real alert state
# from it to populate t_detect) -- same "Secrets don't cross namespace boundaries" reason
# Phase 8's IAM secrets got duplicated per-namespace.
kubectl create namespace argo-workflows --dry-run=client -o yaml | kubectl apply -f -

GRAFANA_TOKEN_TMP="$(mktemp)"
trap 'shred -u "$SSH_KEY_TMP" "$GRAFANA_TOKEN_TMP" 2>/dev/null || rm -f "$SSH_KEY_TMP" "$GRAFANA_TOKEN_TMP"' EXIT
sops --decrypt "$REPO_ROOT/infrastructure/observability/secrets/grafana-api-token.enc.yaml" > "$GRAFANA_TOKEN_TMP"
GRAFANA_API_TOKEN="$(awk '/^grafana_api_token:/ {print $2}' "$GRAFANA_TOKEN_TMP")"

# Unset on a fresh `make init` instance (null) until the service is up and has issued one.
case "$GRAFANA_API_TOKEN" in
  ""|null)
    echo "    grafana api token not issued yet -- run infrastructure/observability/configure-grafana-alerting.sh once the service is up,"
    echo "    put the printed token in the matching *.enc.yaml (sops), then re-run this script" ;;
  *)
    kubectl -n argo-workflows create secret generic grafana-api-token \
      --from-literal=token="$GRAFANA_API_TOKEN" \
      --dry-run=client -o yaml | kubectl apply -f - ;;
esac
rm -f "$GRAFANA_TOKEN_TMP"

echo "==> [13/14] GLPI/MariaDB credentials (Phase 11 incident response)"
# Same "manual step creates the Secret(s), GitOps references them" pattern as every other
# credential in this repo. glpi-db lives in the glpi namespace itself (both MariaDB and GLPI
# read it directly, no cross-namespace duplication needed here since both consumers are
# in the same namespace, unlike Phase 8/9's IAM/Grafana secrets).
kubectl create namespace glpi --dry-run=client -o yaml | kubectl apply -f -

GLPI_SECRETS_TMP="$(mktemp)"
trap 'shred -u "$SSH_KEY_TMP" "$GLPI_SECRETS_TMP" 2>/dev/null || rm -f "$SSH_KEY_TMP" "$GLPI_SECRETS_TMP"' EXIT
sops --decrypt "$REPO_ROOT/infrastructure/glpi/secrets/glpi-secrets.enc.yaml" > "$GLPI_SECRETS_TMP"
MARIADB_ROOT_PASSWORD="$(awk '/^mariadb_root_password:/ {print $2}' "$GLPI_SECRETS_TMP")"
GLPI_DB_PASSWORD="$(awk '/^glpi_db_password:/ {print $2}' "$GLPI_SECRETS_TMP")"

kubectl -n glpi create secret generic glpi-db \
  --from-literal=mariadbRootPassword="$MARIADB_ROOT_PASSWORD" \
  --from-literal=glpiDbPassword="$GLPI_DB_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -
rm -f "$GLPI_SECRETS_TMP"

echo "==> [14/14] GLPI drill-automation API token (Phase 11 incident response)"
# infrastructure/glpi/configure-glpi.sh creates this token, once, against a live GLPI
# instance -- can't be file-provisioned like the Deployment env vars, since it's server-side
# secret material GLPI only ever shows via a direct DB read (never through its own API).
# Applied here into argo-workflows, the namespace that actually needs it (the ns-restore
# drill's open-incident.py creates real tickets from it) -- same "Secrets don't cross
# namespace boundaries" reason Phase 9's Grafana token got its own per-namespace copy.
kubectl create namespace argo-workflows --dry-run=client -o yaml | kubectl apply -f -

GLPI_TOKEN_TMP="$(mktemp)"
trap 'shred -u "$SSH_KEY_TMP" "$GLPI_TOKEN_TMP" 2>/dev/null || rm -f "$SSH_KEY_TMP" "$GLPI_TOKEN_TMP"' EXIT
sops --decrypt "$REPO_ROOT/infrastructure/glpi/secrets/glpi-api-token.enc.yaml" > "$GLPI_TOKEN_TMP"
GLPI_API_TOKEN="$(awk '/^glpi_api_token:/ {print $2}' "$GLPI_TOKEN_TMP")"

# Unset on a fresh `make init` instance (null) until the service is up and has issued one.
case "$GLPI_API_TOKEN" in
  ""|null)
    echo "    glpi api token not issued yet -- run infrastructure/glpi/configure-glpi.sh once the service is up,"
    echo "    put the printed token in the matching *.enc.yaml (sops), then re-run this script" ;;
  *)
    kubectl -n argo-workflows create secret generic glpi-api-token \
      --from-literal=token="$GLPI_API_TOKEN" \
      --dry-run=client -o yaml | kubectl apply -f - ;;
esac
rm -f "$GLPI_TOKEN_TMP"

echo "==> done. kubectl context: admin@${CLUSTER_NAME}"
