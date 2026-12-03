import json
import re

from test_homechef_openbao_access import render, resource

READERS = {
    "tesserix": ["bff-internal-hmac-key", "platform-admin-password"],
    "roamie": ["google-weather-api-key"],
    "agentgateway-system": ["mcp-key"],
    "db-backup-and-restore": ["postgresql-password"],
}


def test_cross_namespace_consumers_have_only_exact_read_paths():
    import pathlib
    import subprocess
    import yaml

    root = pathlib.Path(__file__).parents[1]
    bao_docs = render("charts/thirdparty/openbao")
    assert not any(
        d["metadata"].get("name") == "openbao-fe3dr-shared" for d in bao_docs
    )
    docs = list(
        yaml.safe_load_all(
            subprocess.check_output(
                ["kubectl", "kustomize", str(root / "external-secrets/prod")],
                text=True,
            )
        )
    )
    config = resource(bao_docs, "ConfigMap", "openbao-bootstrap")["data"]
    for namespace, suffixes in READERS.items():
        role_name = "read-fe3dr-" + namespace
        policy = config["policy-" + role_name + ".hcl"]
        assert set(re.findall(r'path "([^"]+)"', policy)) == {
            "kv/data/homechef/homechef-api/fe3dr-" + suffix for suffix in suffixes
        }
        assert all(
            c.strip() == '"read"'
            for c in re.findall(r"capabilities = \[([^]]+)\]", policy)
        )
        role = json.loads(config["role-" + role_name + ".json"])
        assert role["bound_service_account_names"] == ["fe3dr-secret-reader"]
        assert role["bound_service_account_namespaces"] == [namespace]
        assert role["token_policies"] == [role_name]
        stores = [
            d
            for d in docs
            if d["kind"] == "SecretStore"
            and d["metadata"].get("namespace") == namespace
            and d["metadata"]["name"] == "openbao-fe3dr-shared"
        ]
        assert len(stores) == 1
        auth = stores[0]["spec"]["provider"]["vault"]["auth"]["kubernetes"]
        assert auth["role"] == role_name
        assert auth["serviceAccountRef"] == {"name": "fe3dr-secret-reader"}
        sa = next(
            d
            for d in docs
            if d["kind"] == "ServiceAccount"
            and d["metadata"].get("namespace") == namespace
            and d["metadata"]["name"] == "fe3dr-secret-reader"
        )
        assert sa["automountServiceAccountToken"] is False


def test_namespace_manifests_no_longer_reference_coordinated_gcp_sources():
    import pathlib
    import subprocess
    import yaml

    root = pathlib.Path(__file__).parents[1]
    docs = list(
        yaml.safe_load_all(
            subprocess.check_output(
                ["kubectl", "kustomize", str(root / "external-secrets/prod")], text=True
            )
        )
    )
    old = {
        "prod-homechef-bff-internal-hmac-key",
        "prod-homechef-support-hook-secret",
        "prod-support-platform-homechef-mcp-key",
        "prod-homechef-platform-admin-password",
        "prod-homechef-postgresql-password",
    }
    switched = []
    for doc in docs:
        if not doc or doc.get("kind") != "ExternalSecret":
            continue
        for entry in doc["spec"].get("data", []):
            assert entry.get("remoteRef", {}).get("key") not in old
            if (
                entry.get("sourceRef", {}).get("storeRef", {}).get("name")
                == "openbao-fe3dr-shared"
            ):
                assert doc["metadata"]["namespace"] in READERS
                assert entry["remoteRef"]["property"] == "value"
                assert entry["remoteRef"]["key"].startswith(
                    "homechef/homechef-api/fe3dr-"
                )
                switched.append(entry)
    # support-platform's two consumers went with Otto (2026-12-03).
    assert len(switched) == 3


def test_reader_owner_project_permits_every_destination_and_resource_kind():
    import pathlib
    import yaml

    root = pathlib.Path(__file__).parents[1]
    application = yaml.safe_load(
        (
            root / "argocd/prod/infrastructure/external-secrets-resources.yaml"
        ).read_text()
    )
    assert application["spec"]["project"] == "infrastructure"
    project = yaml.safe_load(
        (root / "argocd/prod/projects/infrastructure.yaml").read_text()
    )["spec"]
    for namespace in READERS:
        assert any(
            d["namespace"] in ("*", namespace)
            and d["server"] in ("*", "https://kubernetes.default.svc")
            for d in project["destinations"]
        )
    for group, kind in [("", "ServiceAccount"), ("external-secrets.io", "SecretStore")]:
        whitelist = project.get("namespaceResourceWhitelist")
        assert not whitelist or any(
            r["group"] in ("*", group) and r["kind"] in ("*", kind) for r in whitelist
        )
        assert not any(
            r["group"] in ("*", group) and r["kind"] in ("*", kind)
            for r in project.get("namespaceResourceBlacklist", [])
        )


def test_postgres_remote_reference_preserves_openbao_mapping():
    import pathlib
    import subprocess
    import yaml

    root = pathlib.Path(__file__).parents[1]
    docs = list(yaml.safe_load_all(subprocess.check_output(
        ["kubectl", "kustomize", str(root / "external-secrets/prod")], text=True
    )))
    secret = resource(
        docs,
        "ExternalSecret",
        "homechef-postgres-app-credentials",
    )
    entry = secret["spec"]["data"][0]
    remote = entry["remoteRef"]
    assert remote["conversionStrategy"] == "Default"
    assert remote["decodingStrategy"] == "None"
    assert remote["metadataPolicy"] == "None"
    assert remote["key"] == "homechef/homechef-api/fe3dr-postgresql-password"
    assert remote["property"] == "value"
    assert entry["sourceRef"]["storeRef"]["name"] == "openbao-homechef-api"


def test_postgres_secret_has_one_gitops_owner_without_atomic_list_restore():
    import pathlib
    import subprocess
    import yaml

    root = pathlib.Path(__file__).parents[1]
    postgres = render("charts/apps/homechef-postgres")
    assert not any(d["kind"] == "ExternalSecret" for d in postgres)
    docs = list(yaml.safe_load_all(subprocess.check_output(
        ["kubectl", "kustomize", str(root / "external-secrets/prod")], text=True
    )))
    secret = resource(docs, "ExternalSecret", "homechef-postgres-app-credentials")
    assert secret["metadata"]["namespace"] == "homechef"
    assert secret["spec"]["target"]["name"] == "homechef-postgres-app-credentials"
    assert secret["spec"]["target"]["template"]["data"] == {
        "username": "homechef", "password": "{{ .password | trim }}"
    }
    app = yaml.safe_load((root / "argocd/prod/infrastructure/external-secrets-resources.yaml").read_text())
    assert "RespectIgnoreDifferences=true" not in app["spec"]["syncPolicy"]["syncOptions"]
    old_app = yaml.safe_load((root / "argocd/prod/apps/homechef/homechef-postgres.yaml").read_text())
    assert not old_app["spec"]["syncPolicy"]["automated"].get("prune", False)
