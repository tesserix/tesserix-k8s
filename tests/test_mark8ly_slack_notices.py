import subprocess
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]


def _platform_api_env(*sets):
    args = ["helm", "template", "mark8ly-platform-api", str(ROOT / "charts/apps/mark8ly-platform-api")]
    for s in sets:
        args += ["--set", s]
    docs = list(yaml.safe_load_all(subprocess.check_output(args, text=True)))
    deployment = next(d for d in docs if d and d["kind"] == "Deployment")
    return {e["name"]: e for e in deployment["spec"]["template"]["spec"]["containers"][0]["env"]}


def test_platform_api_has_no_rocketchat_settings():
    env = _platform_api_env()
    assert not [k for k in env if k.startswith("ROCKETCHAT_")]
    assert not (ROOT / "external-secrets/prod/mark8ly/rocketchat.yaml").exists()


def test_operator_notices_go_to_slack_from_openbao():
    env = _platform_api_env()
    assert env["SLACK_NOTICES_ENABLED"]["value"] == "true"
    assert env["SLACK_WEBHOOK_URL"]["valueFrom"]["secretKeyRef"] == {
        "name": "mark8ly-slack-notices", "key": "SLACK_WEBHOOK_URL",
    }
    secret = yaml.safe_load((ROOT / "external-secrets/prod/mark8ly/slack-notices.yaml").read_text())
    assert secret["spec"]["secretStoreRef"] == {"name": "openbao-mark8ly-production", "kind": "SecretStore"}
    assert secret["spec"]["target"]["name"] == "mark8ly-slack-notices"
    assert secret["spec"]["data"] == [{
        "secretKey": "SLACK_WEBHOOK_URL",
        "remoteRef": {"key": "mark8ly/app/mark8ly-supports-slack-webhook", "property": "value"},
    }]
    resources = yaml.safe_load((ROOT / "external-secrets/prod/mark8ly/kustomization.yaml").read_text())["resources"]
    assert "slack-notices.yaml" in resources
    text = (ROOT / "charts/thirdparty/openbao/values.yaml").read_text()
    policy = text.split("- name: read-mark8ly-mark8ly-production", 1)[1].split("- name:", 1)[0]
    assert 'path "kv/data/mark8ly/app/mark8ly-supports-slack-webhook" { capabilities = ["read"] }' in policy
