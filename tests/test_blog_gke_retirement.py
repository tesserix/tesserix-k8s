import subprocess
from pathlib import Path

import yaml

ROOT = Path(__file__).parents[1]


def render(path):
    return [
        doc
        for doc in yaml.safe_load_all(
            subprocess.check_output(
                ["kubectl", "kustomize", str(ROOT / path)], text=True
            )
        )
        if doc
    ]


def test_production_does_not_recreate_blog_database_or_backup():
    apps = render("argocd/prod/apps/blog")
    assert {doc["metadata"]["name"] for doc in apps} == {"tesserix-blog"}
    infrastructure = render("argocd/prod/infrastructure")
    assert "mongodb-blog-backup" not in {
        doc["metadata"]["name"] for doc in infrastructure
    }
    devtest = render("argocd/devtest/apps/blog")
    assert "mongodb-blog" in {doc["metadata"]["name"] for doc in devtest}


def test_retired_database_and_backup_do_not_recreate_secret_consumers():
    docs = render("external-secrets/prod")
    assert all(doc["metadata"].get("namespace") != "mongodb-blog" for doc in docs)
    assert all(doc["metadata"]["name"] != "mongodb-blog-password" for doc in docs)
    assert any(
        doc["kind"] == "ExternalSecret"
        and doc["metadata"]["name"] == "postgresql-homechef-password"
        for doc in docs
    )


def test_retired_namespace_is_not_recreated_but_other_protection_remains():
    docs = list(
        yaml.safe_load_all((ROOT / "k8s/cluster/namespace-protection.yaml").read_text())
    )
    namespaces = {
        doc["metadata"]["name"]: doc
        for doc in docs
        if doc and doc["kind"] == "Namespace"
    }
    assert "mongodb-blog" not in namespaces
    assert (
        namespaces["yes-hospital"]["metadata"]["labels"]["tesserix.io/protected"]
        == "true"
    )
    assert any(
        doc and doc["kind"] == "ValidatingAdmissionPolicyBinding" for doc in docs
    )


def test_shared_backup_service_account_survives_blog_backup_retirement():
    account = next(
        doc
        for doc in render("external-secrets/prod")
        if doc["kind"] == "ServiceAccount"
        and doc["metadata"]["name"] == "postgres-backup"
        and doc["metadata"]["namespace"] == "db-backup-and-restore"
    )
    annotations = account["metadata"]["annotations"]
    assert annotations["iam.gke.io/gcp-service-account"] == (
        "postgres-backup-sa@tesseracthub-480811.iam.gserviceaccount.com"
    )
    options = set(annotations["argocd.argoproj.io/sync-options"].split(","))
    assert {"Delete=false", "Prune=false"} <= options
