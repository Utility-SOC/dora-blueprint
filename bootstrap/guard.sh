#!/usr/bin/env bash
# Rerun guard. Changing an existing cluster needs a signature from an admin's private key; the
# cluster holds only the public keys, so there is no password to leak, copy or hand to an agent.
# With a FIDO2 key (ssh-keygen -t ed25519-sk) every approval also needs a physical touch.
#
# This protects the installer. It is NOT a boundary against someone who already holds a
# cluster-admin kubeconfig: they can use kubectl directly. Restrict that separately.
#
# Sourced by install.sh. Env: APPROVAL_KEY (private key, or a public key held by ssh-agent),
# or leave unset to have someone sign the printed request elsewhere.
ANCHOR_NS=kube-system
ANCHOR=platform-admin-signers
NAMESPACE_TAG=dora-admin

guard_die() { echo "guard: $*" >&2; exit 1; }

require_approval() { # <repo root> <signers file or empty>
  local root="$1" signers_file="$2" out work principal request
  work="$(mktemp -d)"
  if ! out="$(kubectl -n "$ANCHOR_NS" get configmap "$ANCHOR" -o 'jsonpath={.data.allowed_signers}' 2>&1)"; then
    # Only a definite "not there" counts as a first install. Any other error fails closed.
    case "$out" in
      *NotFound*) ;;
      *) rm -rf "$work"; guard_die "cannot read $ANCHOR_NS/$ANCHOR, refusing to continue: $out" ;;
    esac
    rm -rf "$work"
    if [ -z "$signers_file" ]; then
      echo "guard: WARNING: ADMIN_SIGNERS is not set, so reruns on this cluster are NOT protected" >&2
      return 0
    fi
    [ -s "$signers_file" ] || guard_die "ADMIN_SIGNERS file '$signers_file' is missing or empty"
    kubectl -n "$ANCHOR_NS" create configmap "$ANCHOR" --from-file=allowed_signers="$signers_file" >/dev/null
    echo "guard: reruns on this cluster now need a signature from a key in $signers_file"
    return 0
  fi
  [ -n "$out" ] || { rm -rf "$work"; guard_die "$ANCHOR exists but lists no keys"; }
  printf '%s\n' "$out" >"$work/allowed_signers"

  # Bound to this cluster, this exact code and configuration, and used once.
  request="$work/request"
  {
    echo "dora-blueprint change request"
    echo "cluster: $(kubectl get namespace kube-system -o 'jsonpath={.metadata.uid}')"
    echo "commit: $(git -C "$root" rev-parse HEAD)"
    echo "uncommitted: $(git -C "$root" diff HEAD | sha256sum | cut -d' ' -f1)"
    echo "nonce: $(head -c 24 /dev/urandom | base64 | tr -d '\n')"
  } >"$request"

  if [ -n "${APPROVAL_KEY:-}" ]; then
    ssh-keygen -q -Y sign -f "$APPROVAL_KEY" -n "$NAMESPACE_TAG" "$request" >/dev/null ||
      { rm -rf "$work"; guard_die "signing failed"; }
  elif [ -t 0 ]; then
    echo "guard: this cluster is protected. An admin must sign this request:"
    sed 's/^/    /' "$request"
    echo "    ssh-keygen -Y sign -f <their key> -n $NAMESPACE_TAG $request"
    read -r -p "Press Enter once $request.sig exists: " _
  else
    rm -rf "$work"; guard_die "this cluster is protected; set APPROVAL_KEY or run interactively"
  fi
  [ -s "$request.sig" ] || { rm -rf "$work"; guard_die "no signature"; }

  principal="$(ssh-keygen -Y find-principals -f "$work/allowed_signers" -s "$request.sig" 2>/dev/null | head -1)"
  [ -n "$principal" ] || { rm -rf "$work"; guard_die "that key is not an approved signer for this cluster"; }
  ssh-keygen -Y verify -f "$work/allowed_signers" -I "$principal" -n "$NAMESPACE_TAG" -s "$request.sig" <"$request" >/dev/null ||
    { rm -rf "$work"; guard_die "signature does not verify"; }
  echo "guard: change approved by $principal"
  kubectl -n "$ANCHOR_NS" annotate configmap "$ANCHOR" --overwrite \
    "dora-blueprint/last-approval=$(date -u +%Y-%m-%dT%H:%M:%SZ) $principal $(git -C "$root" rev-parse --short HEAD)" >/dev/null
  rm -rf "$work"
}
