"""Otto's Rocket.Chat staff handoff is gone with Rocket.Chat itself."""
from pathlib import Path
import subprocess

import yaml

ROOT = Path(__file__).resolve().parents[1]


def test_otto_has_no_rocketchat_handoff():
    out = subprocess.run(
        ["helm", "template", "support-platform-otto", str(ROOT / "charts/apps/support-platform-otto")],
        check=True, capture_output=True, text=True,
    ).stdout
    deployment = next(d for d in yaml.safe_load_all(out) if d and d["kind"] == "Deployment")
    env = {v["name"]: v for v in deployment["spec"]["template"]["spec"]["containers"][0]["env"]}
    assert env["ROCKETCHAT_SUPPORT_ENABLED"]["value"] == "false"
    assert not [k for k in env if k.startswith("ROCKETCHAT_") and k != "ROCKETCHAT_SUPPORT_ENABLED"]
    assert not (ROOT / "external-secrets/prod/support-platform/rocketchat.yaml").exists()
