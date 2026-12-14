#!/usr/bin/env bash
# Render a Helm-based Argo CD Application exactly as configured, then run the cluster's own
# Kyverno policy against the result, so an admission denial shows up in CI rather than live.
# Usage: check-chart-policy.sh <application.yaml>...   (needs helm, kyverno, python3 + PyYAML)
set -euo pipefail
POLICY=infrastructure/kyverno/policies/require-pod-security-restricted.yaml
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=()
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
  grep -E "^\s+app.kubernetes.io/(name|component):" "$work/rendered.yaml" | sort | uniq -c || true
  # The CLI evaluates Pod rules against Pods only here, so check each workload's pod template.
  python3 - "$work/rendered.yaml" "$work/pods.yaml" "$namespace" <<'PY'
import sys, yaml
pods = []
for d in yaml.safe_load_all(open(sys.argv[1])):
    if not d:
        continue
    # Argo CD does not sync Helm test hooks.
    if "test" in (d.get("metadata", {}).get("annotations") or {}).get("helm.sh/hook", ""):
        continue
    spec = d.get("spec", {})
    tmpl = spec.get("template") or spec.get("jobTemplate", {}).get("spec", {}).get("template")
    if d.get("kind") == "Pod":
        tmpl = d
    if tmpl:
        meta = dict(tmpl.get("metadata", {}), name=d["metadata"]["name"], namespace=sys.argv[3])
        pods.append({"apiVersion": "v1", "kind": "Pod", "metadata": meta, "spec": tmpl["spec"]})
if not pods:
    sys.exit("no pod templates found in the rendered chart")
yaml.safe_dump_all(pods, open(sys.argv[2], "w"))
PY
  kyverno apply "$POLICY" --resource "$work/pods.yaml" | tee "$work/result.txt" || true
  # An evaluation that checked nothing is not a pass.
  grep -qE "pass: [1-9][0-9]*, fail: 0," "$work/result.txt" || failed+=("$name")
done
if [ "${#failed[@]}" -gt 0 ]; then echo "failed admission policy: ${failed[*]}" >&2; exit 1; fi
