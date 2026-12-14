#!/usr/bin/env bash
# Up/down driver for the ephemeral AKS lab -- same contract as infra/aws/cloud.sh:
#   cloud.sh up | down | reap    (env: LAB_NAME, TTL_HOURS, ADMIN_CIDRS, TF)
# Persistent-stack values come from the environment (CI) or that stack's local state.
set -euo pipefail

ACTION="${1:-}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF="${TF:-tofu}"
LAB_NAME="${LAB_NAME:-dora-lab}"
TTL_HOURS="${TTL_HOURS:-4}"
NAME_PREFIX="${NAME_PREFIX:-dora-blueprint}"

persistent() { "$TF" -chdir="$HERE/persistent" output -raw "$1"; }
hcl_list() { python3 -c 'import json, sys; print(json.dumps([x.strip() for x in sys.argv[1].split(",") if x.strip()]))' "${1:-}"; }
need_cidrs() { [ -n "${ADMIN_CIDRS:-}" ] || { echo "ADMIN_CIDRS is required, e.g. ADMIN_CIDRS=203.0.113.4/32" >&2; exit 1; }; }

: "${AZURE_SUBSCRIPTION_ID:?set AZURE_SUBSCRIPTION_ID}"
STORAGE_ACCOUNT="${STORAGE_ACCOUNT:-$(persistent storage_account)}"
STATE_RESOURCE_GROUP="${STATE_RESOURCE_GROUP:-$(persistent resource_group)}"
BACKUPS_CONTAINER_ID="${BACKUPS_CONTAINER_ID:-$(persistent backups_container_id)}"
export TF_VAR_subscription_id="$AZURE_SUBSCRIPTION_ID" TF_VAR_name_prefix="$NAME_PREFIX" \
  TF_VAR_backups_container_id="$BACKUPS_CONTAINER_ID"
[ -z "${AZURE_LOCATION:-}" ] || export TF_VAR_location="$AZURE_LOCATION"

init() {
  "$TF" -chdir="$HERE/cluster" init -input=false -reconfigure \
    -backend-config="resource_group_name=$STATE_RESOURCE_GROUP" \
    -backend-config="storage_account_name=$STORAGE_ACCOUNT" \
    -backend-config="container_name=tfstate" \
    -backend-config="key=cluster/$1.tfstate" \
    -backend-config="use_azuread_auth=true" >/dev/null
}

case "$ACTION" in
  up)
    need_cidrs
    EXPIRES_AT="$(python3 -c 'import datetime, sys; print((datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=float(sys.argv[1]))).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$TTL_HOURS")"
    init "$LAB_NAME"
    TF_VAR_name="$LAB_NAME" TF_VAR_expires_at="$EXPIRES_AT" TF_VAR_admin_cidrs="$(hcl_list "$ADMIN_CIDRS")" \
      "$TF" -chdir="$HERE/cluster" apply -input=false ${AUTO_APPROVE:+-auto-approve}
    eval "$("$TF" -chdir="$HERE/cluster" output -raw kubeconfig_command)"
    echo "lab $LAB_NAME is up until $EXPIRES_AT"
    ;;
  down)
    init "$LAB_NAME"
    TF_VAR_name="$LAB_NAME" TF_VAR_expires_at="1970-01-01T00:00:00Z" TF_VAR_admin_cidrs='["127.0.0.1/32"]' \
      "$TF" -chdir="$HERE/cluster" destroy -input=false ${AUTO_APPROVE:+-auto-approve}
    ;;
  reap)
    NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    az aks list --query "[?tags.project=='$NAME_PREFIX'].[tags.lab, tags.\"expires-at\"]" -o tsv |
      while read -r lab expiry; do
        if [ -n "$expiry" ] && [[ "$expiry" < "$NOW" ]]; then
          echo "reaping $lab (expired $expiry)"
          LAB_NAME="$lab" AUTO_APPROVE=1 bash "$0" down </dev/null
        fi
      done
    ;;
  *)
    echo "usage: $0 up|down|reap" >&2
    exit 1
    ;;
esac
