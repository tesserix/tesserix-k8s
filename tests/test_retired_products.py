"""Retired products retain their definitions but cannot reconcile in prod."""
from pathlib import Path
import subprocess

import yaml

ROOT = Path(__file__).resolve().parents[1]
RETIRED = {"devai", "devai-previews", "planning-poker", "stockpilot", "dwellm8"}


def documents(path):
    return [d for d in yaml.safe_load_all((ROOT / path).read_text()) if d]


def kustomize(path):
    return list(yaml.safe_load_all(subprocess.check_output(
        ["kubectl", "kustomize", str(ROOT / path)], text=True
    )))


def test_production_application_roots_exclude_retired_products():
    apps = kustomize("argocd/prod/apps") + kustomize("argocd/prod/apps/ai-apps")
    assert not [a["metadata"]["name"] for a in apps
                if a.get("spec", {}).get("destination", {}).get("namespace") in RETIRED]
    assert not [a for a in apps if a.get("spec", {}).get("source", {}).get("path") in {"argocd/prod/apps/dwellm8", "argocd/prod/apps/planning-poker"}]
    names = {a["metadata"]["name"] for a in apps}
    assert {"agentic-registry", "agentgateway-console", "devai-ai-gateway", "temporal"} <= names


def test_kargo_cannot_regenerate_retired_projects():
    appset = documents("argocd/prod/apps/release/kargo-projects-appset.yaml")[0]
    exclusions = {x["path"] for x in appset["spec"]["generators"][0]["git"]["directories"] if x.get("exclude")}
    assert {f"projects/{x}" for x in RETIRED - {"devai-previews"}} <= exclusions


def test_external_secrets_do_not_recreate_retired_namespaces():
    resources = kustomize("external-secrets/prod")
    assert not [r["metadata"] for r in resources if r.get("metadata", {}).get("namespace") in RETIRED]


def test_shared_mesh_does_not_recreate_retired_namespaces():
    rendered = subprocess.check_output([
        "helm", "template", "istio-config", str(ROOT / "charts/thirdparty/istio-config"),
        "--namespace", "istio-system", "-f", str(ROOT / "charts/thirdparty/istio-config/values-prod.yaml")
    ], text=True)
    resources = [r for r in yaml.safe_load_all(rendered) if r]
    assert not [r["metadata"] for r in resources
                if r["metadata"].get("namespace") in RETIRED
                or r["kind"] == "Namespace" and r["metadata"]["name"] in RETIRED]
    assert any(r["kind"] == "Namespace" and r["metadata"]["name"] == "tesserix" for r in resources)
    assert all(r["metadata"].get("namespace") for r in resources if r["kind"] != "Namespace")


def test_namespace_protection_does_not_recreate_retired_namespaces():
    assert not [r for r in documents("k8s/cluster/namespace-protection.yaml")
                if r["kind"] == "Namespace" and r["metadata"]["name"] in RETIRED]


def test_helm_and_application_definitions_are_preserved():
    for p in ["argocd/prod/apps/dwellm8/kustomization.yaml", "argocd/prod/apps/planning-poker/kustomization.yaml",
              "charts/apps/devai-postgres/Chart.yaml", "charts/apps/stockpilot-postgres/Chart.yaml"]:
        assert (ROOT / p).exists()


def test_shared_secret_readers_remain_registered():
    live = kustomize("external-secrets/prod")
    def identity(d):
        return d["kind"], d["metadata"].get("namespace"), d["metadata"]["name"]
    actual = {identity(d) for d in live}
    for name in ["fe3dr-appdeps-readers.yaml", "kora-openbao-readers.yaml", "devai-openbao-readers.yaml"]:
        assert {identity(d) for d in documents("external-secrets/prod/" + name)} <= actual


def test_kora_keeps_shared_sandbox_sync_operator_without_devai_namespace():
    resources = kustomize("k8s/operators/db-anonymise-kora")
    deployment = next(d for d in resources if d["kind"] == "Deployment")
    assert deployment["metadata"]["namespace"] == "kora"
    binding = next(d for d in resources if d["kind"] == "ClusterRoleBinding")
    assert binding["subjects"][0]["namespace"] == "kora"
    assert any(d["kind"] == "SandboxDataSync" and d["metadata"]["name"] == "kora-evals" for d in resources)
    assert not any(d.get("metadata", {}).get("namespace") == "devai" for d in resources)
    apps = kustomize("argocd/prod/infrastructure")
    assert any(d.get("metadata", {}).get("name") == "sandbox-sync-operator" for d in apps)
