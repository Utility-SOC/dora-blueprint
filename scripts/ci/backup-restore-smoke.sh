#!/usr/bin/env bash
# Proves Velero can write to the backup store and read it back: a marker file on a volume must
# survive deleting its namespace. Independent of the canary and its private image.
set -euo pipefail
NS=restore-smoke
diagnose() {
  echo "--- diagnostics ---" >&2
  kubectl -n "$NS" get pods,pvc -o wide >&2 || true
  kubectl -n "$NS" describe pod holder >&2 || true
  kubectl -n "$NS" get events --sort-by=.lastTimestamp >&2 || true
  kubectl -n velero get backupstoragelocations,pods >&2 || true
  kubectl -n openebs get pods >&2 || true
}
trap 'rc=$?; [ $rc -eq 0 ] || diagnose; exit $rc' EXIT
ID="smoke-$(date +%s)"
MARKER="$(openssl rand -hex 16)"

wait_phase() { # kind name
  for _ in $(seq 1 90); do
    phase="$(kubectl -n velero get "$1" "$2" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    case "$phase" in
      Completed) echo "$1 $2: Completed"; return 0 ;;
      Failed | PartiallyFailed | FailedValidation) break ;;
    esac
    sleep 5
  done
  echo "$1 $2: ${phase:-no status}" >&2
  kubectl -n velero get "$1" "$2" -o yaml >&2
  kubectl -n velero logs deploy/velero --tail=60 >&2
  return 1
}

kubectl -n velero rollout status deploy/versitygw --timeout=300s
kubectl -n velero rollout status deploy/velero --timeout=300s
for _ in $(seq 1 60); do
  [ "$(kubectl -n velero get backupstoragelocation default -o jsonpath='{.status.phase}' 2>/dev/null)" = Available ] && break
  sleep 5
done

kubectl create namespace "$NS"
kubectl -n "$NS" apply -f - <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: data}
spec:
  accessModes: ["ReadWriteOnce"]
  # File-system backup cannot read hostPath-backed (local-path) volumes.
  storageClassName: openebs-hostpath
  resources: {requests: {storage: 64Mi}}
---
apiVersion: v1
kind: Pod
metadata: {name: holder}
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    fsGroup: 1000
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: holder
      image: busybox:1.37
      command: ["sleep", "3600"]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: {drop: ["ALL"]}
      volumeMounts: [{name: data, mountPath: /data}]
  volumes: [{name: data, persistentVolumeClaim: {claimName: data}}]
YAML
kubectl -n "$NS" wait --for=condition=Ready pod/holder --timeout=180s
kubectl -n "$NS" exec holder -- sh -c "echo $MARKER > /data/marker && sync"

kubectl apply -f - <<YAML
apiVersion: velero.io/v1
kind: Backup
metadata: {name: $ID, namespace: velero}
spec:
  includedNamespaces: ["$NS"]
  defaultVolumesToFsBackup: true
  storageLocation: default
YAML
wait_phase backups.velero.io "$ID"

kubectl delete namespace "$NS" --wait=true --timeout=180s

kubectl apply -f - <<YAML
apiVersion: velero.io/v1
kind: Restore
metadata: {name: $ID, namespace: velero}
spec:
  backupName: $ID
YAML
wait_phase restores.velero.io "$ID"

kubectl -n "$NS" wait --for=condition=Ready pod/holder --timeout=300s
restored="$(kubectl -n "$NS" exec holder -- cat /data/marker)"
[ "$restored" = "$MARKER" ] || { echo "restored content differs" >&2; exit 1; }
echo "PASS: volume content survived namespace deletion"
