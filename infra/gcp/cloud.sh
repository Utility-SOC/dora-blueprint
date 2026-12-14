#!/usr/bin/env bash
# Up/down driver for the ephemeral GKE lab -- same contract as infra/aws/cloud.sh:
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

: "${GCP_PROJECT_ID:?set GCP_PROJECT_ID}"
STATE_BUCKET="${STATE_BUCKET:-$(persistent state_bucket)}"
BACKUPS_BUCKET="${BACKUPS_BUCKET:-$(persistent backups_bucket)}"
export TF_VAR_project_id="$GCP_PROJECT_ID" TF_VAR_name_prefix="$NAME_PREFIX" TF_VAR_backups_bucket="$BACKUPS_BUCKET"
[ -z "${GCP_REGION:-}" ] || export TF_VAR_region="$GCP_REGION"

init() {
  "$TF" -chdir="$HERE/cluster" init -input=false -reconfigure \
    -backend-config="bucket=$STATE_BUCKET" -backend-config="prefix=cluster/$1" >/dev/null
}

case "$ACTION" in
  up)
    need_cidrs
    EXPIRES="$(( $(date +%s) + $(python3 -c 'import sys; print(int(float(sys.argv[1]) * 3600))' "$TTL_HOURS") ))"
    init "$LAB_NAME"
    TF_VAR_name="$LAB_NAME" TF_VAR_expires_at_epoch="$EXPIRES" TF_VAR_admin_cidrs="$(hcl_list "$ADMIN_CIDRS")" \
      "$TF" -chdir="$HERE/cluster" apply -input=false ${AUTO_APPROVE:+-auto-approve}
    eval "$("$TF" -chdir="$HERE/cluster" output -raw kubeconfig_command)"
    echo "lab $LAB_NAME is up until epoch $EXPIRES"
    ;;
  down)
    init "$LAB_NAME"
    TF_VAR_name="$LAB_NAME" TF_VAR_expires_at_epoch="0" TF_VAR_admin_cidrs='["127.0.0.1/32"]' \
      "$TF" -chdir="$HERE/cluster" destroy -input=false ${AUTO_APPROVE:+-auto-approve}
    ;;
  reap)
    NOW="$(date +%s)"
    gcloud container clusters list --project "$GCP_PROJECT_ID" --filter="resourceLabels.project=$NAME_PREFIX" \
      --format='value(name, resourceLabels.expires-at)' |
      while read -r lab expiry; do
        if [ -n "$expiry" ] && [ "$expiry" -lt "$NOW" ]; then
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
