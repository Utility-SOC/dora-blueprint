"""Sync waves in the app-of-apps only wait if Argo CD can judge a child Application's health."""
import yaml

from conftest import REPO


def test_application_health_check_is_defined():
    data = yaml.safe_load((REPO / "bootstrap/argocd-cm-health.yaml").read_text())["data"]
    lua = data["resource.customizations.health.argoproj.io_Application"]
    assert "obj.status.health.status" in lua


def test_health_check_is_applied_before_the_root_app():
    script = (REPO / "bootstrap/install.sh").read_text()
    assert script.index("argocd-cm-health.yaml") < script.index("bootstrap/root-app.yaml")
