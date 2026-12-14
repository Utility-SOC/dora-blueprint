#!/usr/bin/env bash
# Render a Helm-based Argo CD Application exactly as configured, then run the cluster's own
# Kyverno policy against the result, so an admission denial shows up in CI rather than live.
# Usage: check-chart-policy.sh <application.yaml>...   (needs helm, kyverno, python3 + PyYAML)
set -euo pipefail
POLICY=infrastructure/kyverno/policies/require-pod-security-restricted.yaml
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
for app in "$@"; do
  read -r name repo chart version namespace < <(python3 - "$app" "$work/values.yaml" <<'PY'
import sys, yaml
app = yaml.safe_load(open(sys.argv[1]))
src = app["spec"]["source"]
yaml.safe_dump(src.get("helm", {}).get("valuesObject", {}), open(sys.argv[2], "w"))
print(app["metadata"]["name"], src["repoURL"], src["chart"], src["targetRevision"],
      app["spec"]["destination"]["namespace"])
PY
)
  helm template "$name" "$chart" --repo "$repo" --version "$version" \
    --namespace "$namespace" -f "$work/values.yaml" >"$work/rendered.yaml"
  echo "== $name: pod labels"
  grep -E "^\s+app.kubernetes.io/(name|component):" "$work/rendered.yaml" | sort | uniq -c
  kyverno apply "$POLICY" --resource "$work/rendered.yaml"
done
