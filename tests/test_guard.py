"""The rerun guard: only a listed key can approve a change, and doubt means no."""
import os
import subprocess

import pytest

from conftest import REPO

FAKE_KUBECTL = """#!/usr/bin/env bash
case "$*" in
  *"get configmap"*)
    [ -n "$FAKE_ERROR" ] && { echo "$FAKE_ERROR" >&2; exit 1; }
    [ -f "$FAKE_STATE" ] || { echo 'Error from server (NotFound): configmaps not found' >&2; exit 1; }
    cat "$FAKE_STATE" ;;
  *"create configmap"*) for a in "$@"; do case "$a" in --from-file=*) cp "${a#*=*=}" "$FAKE_STATE";; esac; done ;;
  *"get namespace"*) echo cluster-uid ;;
  *) ;;
esac
"""


def keypair(path):
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(path)], check=True)
    return (path.parent / (path.name + ".pub")).read_text()


@pytest.fixture
def env(tmp_path):
    (tmp_path / "bin").mkdir()
    fake = tmp_path / "bin" / "kubectl"
    fake.write_text(FAKE_KUBECTL)
    fake.chmod(0o755)
    pub = keypair(tmp_path / "admin")
    keypair(tmp_path / "intruder")
    (tmp_path / "signers").write_text("alice " + pub)
    return tmp_path


def guard(tmp, key=None, error="", signers="signers"):
    e = {**os.environ, "PATH": f"{tmp}/bin:{os.environ['PATH']}", "FAKE_STATE": str(tmp / "state"),
         "FAKE_ERROR": error}
    e.pop("APPROVAL_KEY", None)
    e.pop("SSH_AUTH_SOCK", None)
    if key:
        e["APPROVAL_KEY"] = str(tmp / key)
    script = f'set -euo pipefail; source "{REPO}/bootstrap/guard.sh"; require_approval "{REPO}" "{tmp / signers if signers else ""}"'
    return subprocess.run(["bash", "-c", script], env=e, capture_output=True, text=True, stdin=subprocess.DEVNULL)


def test_first_install_records_the_signers(env):
    assert guard(env).returncode == 0
    assert (env / "state").read_text().startswith("alice ")


def test_rerun_needs_an_approved_key(env):
    guard(env)
    assert guard(env).returncode != 0
    assert guard(env, key="intruder").returncode != 0
    ok = guard(env, key="admin")
    assert ok.returncode == 0, ok.stderr
    assert "approved by alice" in ok.stdout


def test_editing_the_local_signers_file_does_not_grant_access(env):
    guard(env)
    (env / "signers").write_text("mallory " + (env / "intruder.pub").read_text())
    assert guard(env, key="intruder").returncode != 0


def test_unreadable_anchor_fails_closed(env):
    result = guard(env, key="admin", error="Error from server (Forbidden): no")
    assert result.returncode != 0
    assert not (env / "state").exists()
