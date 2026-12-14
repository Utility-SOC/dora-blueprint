"""`make configure` is safe to rerun and never writes an invalid value."""
import shutil
import subprocess
import sys

from conftest import REPO


def run(env_file, *args):
    return subprocess.run([sys.executable, str(REPO / "bootstrap/configure.py"), "--env-file", str(env_file), *args],
                          capture_output=True, text=True, stdin=subprocess.DEVNULL)


def test_set_is_idempotent_and_keeps_comments(tmp_path):
    env = tmp_path / "platform.env"
    shutil.copy(REPO / "platform.env", env)
    assert run(env, "--set", "ALERT_EMAIL=ops@example.com").returncode == 0
    once = env.read_text()
    assert "Nothing changed" in run(env, "--set", "ALERT_EMAIL=ops@example.com").stdout
    assert env.read_text() == once and once.startswith("#")


def test_open_to_the_world_is_refused(tmp_path):
    env = tmp_path / "platform.env"
    shutil.copy(REPO / "platform.env", env)
    assert run(env, "--set", "ADMIN_CIDRS=0.0.0.0/0").returncode != 0


def test_check_reports_missing_required_values(tmp_path):
    env = tmp_path / "platform.env"
    env.write_text("REPO_URL=\n")
    result = run(env, "--check")
    assert result.returncode == 1 and "MISSING: REPO_URL" in result.stdout
