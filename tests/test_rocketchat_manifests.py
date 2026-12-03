import subprocess
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]


# Values that un-park Rocket.Chat; the running-state contracts below use them.
RUNNING = ["replicas=1", "mongodb.replicas=3", "membership.enabled=true"]


def render(*sets):
    if not sets:
        sets = tuple(RUNNING)
    extra = [a for s in sets for a in ("--set", s)]
    result = subprocess.run(
        [
            "helm",
            "template",
            "rocketchat",
            str(ROOT / "charts/thirdparty/rocketchat"),
            "--namespace",
            "rocketchat",
            *extra,
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    return [doc for doc in yaml.safe_load_all(result.stdout) if doc]


def test_default_values_keep_rocketchat_parked_with_data_retained():
    docs = render("parked=true")  # any no-op set: render the chart defaults
    app = next(d for d in docs if d["kind"] == "Deployment")
    db = next(d for d in docs if d["kind"] == "StatefulSet")
    assert app["spec"]["replicas"] == 0
    assert db["spec"]["replicas"] == 0
    assert db["spec"]["persistentVolumeClaimRetentionPolicy"]["whenScaled"] == "Retain"
    assert not any(d["kind"] == "CronJob" for d in docs)
    assert not any(
        d["kind"] == "PodDisruptionBudget" and d["metadata"]["name"].startswith("rocketchat-mongodb")
        for d in docs
    )


def test_only_named_members_can_provision_through_zitadel():
    docs = render()
    project = next(d for d in docs if d["kind"] == "ZitadelProject")
    assert project["spec"]["access"] == {
        "mode": "restricted",
        "members": [
            {"email": "samyak.rout@gmail.com", "roles": ["admin"]},
            {"email": "mahesh.sangawar@gmail.com", "roles": ["admin"]},
        ],
    }
    deploy = next(d for d in docs if d["kind"] == "Deployment")
    env = {
        v["name"]: v.get("value")
        for v in deploy["spec"]["template"]["spec"]["containers"][0]["env"]
    }
    for setting in [
        "Accounts_AllowAnonymousRead",
        "Accounts_AllowAnonymousWrite",
        "Accounts_PasswordReset",
        "Accounts_AllowPasswordChange",
        "Accounts_AllowPasswordChangeForOAuthUsers",
        "Accounts_AllowEmailChange",
    ]:
        assert env[f"OVERWRITE_SETTING_{setting}"] == "false"
    assert env["OVERWRITE_SETTING_Accounts_RegistrationForm"] == "Disabled"
    assert (
        env["OVERWRITE_SETTING_Accounts_Registration_AuthenticationServices_Enabled"]
        == "true"
    )
    assert (
        env[
            "OVERWRITE_SETTING_Accounts_Registration_AuthenticationServices_Default_Roles"
        ]
        == "user,admin"
    )
    assert env["Accounts_OAuth_Custom_Zitadel_key_field"] == "sub"
    assert env["Accounts_OAuth_Custom_Zitadel_merge_users"] == "false"


def test_database_is_authenticated_replicated_and_storage_retained():
    docs = render()
    db = next(d for d in docs if d["kind"] == "StatefulSet")
    assert db["spec"]["replicas"] == 3
    assert db["spec"]["podManagementPolicy"] == "Parallel"
    container = db["spec"]["template"]["spec"]["containers"][0]
    assert "--replSet" in container["args"]
    assert "--keyFile" in container["args"]
    assert "--auth" in container["args"]
    assert "@sha256:" in container["image"]
    assert db["spec"]["persistentVolumeClaimRetentionPolicy"] == {
        "whenDeleted": "Retain",
        "whenScaled": "Retain",
    }
    assert (
        db["spec"]["volumeClaimTemplates"][0]["spec"]["storageClassName"]
        == "economy-rwo-retain"
    )
    assert (
        next(d for d in docs if d["kind"] == "PodDisruptionBudget")["spec"][
            "minAvailable"
        ]
        == 2
    )


def test_database_ports_are_not_public_and_secrets_are_scoped():
    docs = render()
    service = next(
        d
        for d in docs
        if d["kind"] == "Service" and d["metadata"]["name"] == "rocketchat-mongodb"
    )
    assert service["spec"]["clusterIP"] == "None"
    policies = [d for d in docs if d["kind"] == "NetworkPolicy"]
    assert any(
        d["spec"]["podSelector"] == {} and d["spec"]["ingress"] == [] for d in policies
    )
    store = next(
        d
        for d in docs
        if d["kind"] == "SecretStore"
        and d["metadata"]["name"] == "openbao-rocketchat-production"
    )
    auth = store["spec"]["provider"]["vault"]["auth"]["kubernetes"]
    assert auth["role"] == "read-rocketchat-production"
    secrets = [d for d in docs if d["kind"] == "ExternalSecret"]
    assert len(secrets) == 3
    for secret in secrets:
        assert secret["spec"]["refreshInterval"] == "1m"
        for item in secret["spec"]["data"]:
            assert item["remoteRef"]["key"].startswith(
                "rocketchat/prod/app/rocketchat-"
            )
    route = next(d for d in docs if d["kind"] == "VirtualService")
    assert route["spec"]["hosts"] == ["rocketchat.tesserix.app"]
    assert "timeout" not in route["spec"]["http"][0]


def test_openbao_role_cannot_read_other_products():
    config = yaml.safe_load(
        (ROOT / "charts/thirdparty/openbao/values.yaml").read_text()
    )["bootstrap"]
    role = next(
        r
        for r in config["kubernetesRoles"]
        if r["name"] == "read-rocketchat-production"
    )
    assert role["namespaces"] == ["rocketchat"]
    assert role["serviceAccounts"] == ["rocketchat-production-reader"]
    policy = next(
        p for p in config["policies"] if p["name"] == "read-rocketchat-production"
    )
    assert "*" not in policy["hcl"]
    assert policy["hcl"].count('capabilities = ["read"]') == 6


def test_bootstrap_writer_is_bound_to_platform_bootstrap_identity():
    config = yaml.safe_load(
        (ROOT / "charts/thirdparty/openbao/values.yaml").read_text()
    )["bootstrap"]
    role = next(
        r
        for r in config["kubernetesRoles"]
        if r["name"] == "seed-rocketchat-production"
    )
    assert role["namespaces"] == ["openbao"]
    assert role["serviceAccounts"] == ["openbao-bootstrap"]
    assert role["ttl"] == "15m"
    policy = next(
        p for p in config["policies"] if p["name"] == "seed-rocketchat-production"
    )
    assert "*" not in policy["hcl"]
    assert policy["hcl"].count('capabilities = ["create", "read", "update"]') == 6


def test_dns_egress_allows_the_cluster_dns_service_ip():
    dns = next(
        d
        for d in render()
        if d["kind"] == "NetworkPolicy" and d["metadata"]["name"] == "dns"
    )
    assert any(
        peer.get("ipBlock", {}).get("cidr") == "10.30.0.10/32"
        for rule in dns["spec"]["egress"]
        for peer in rule.get("to", [])
    )


def test_zitadel_login_does_not_add_a_rocketchat_otp_challenge():
    deployment = next(d for d in render() if d["kind"] == "Deployment")
    env = {
        item["name"]: item.get("value")
        for item in deployment["spec"]["template"]["spec"]["containers"][0]["env"]
    }
    assert env["OVERWRITE_SETTING_Accounts_TwoFactorAuthentication_Enabled"] == "false"
    assert (
        env["OVERWRITE_SETTING_Accounts_TwoFactorAuthentication_By_Email_Auto_Opt_In"]
        == "false"
    )
    assert env["OVERWRITE_SETTING_Accounts_ShowFormLogin"] == "false"
    assert env["OVERWRITE_SETTING_Accounts_RegistrationForm"] == "Disabled"


def test_notifications_default_to_all_messages_with_audible_chime():
    deployment = next(d for d in render() if d["kind"] == "Deployment")
    env = {
        item["name"]: item.get("value")
        for item in deployment["spec"]["template"]["spec"]["containers"][0]["env"]
    }
    expected = {
        "Push_enable": "true",
        "Push_enable_gateway": "true",
        "Push_production": "true",
        "Accounts_Default_User_Preferences_desktopNotifications": "all",
        "Accounts_Default_User_Preferences_pushNotifications": "all",
        "Accounts_Default_User_Preferences_newMessageNotification": "chime",
        "Accounts_Default_User_Preferences_notificationsSoundVolume": "100",
        "Accounts_Default_User_Preferences_masterVolume": "100",
        "Accounts_Default_User_Preferences_muteFocusedConversations": "false",
    }
    for setting, value in expected.items():
        assert env.get(f"OVERWRITE_SETTING_{setting}") == value, setting


def test_membership_job_uses_supported_api_and_a_separate_scoped_secret():
    result = subprocess.run(
        [
            "helm",
            "template",
            "rocketchat",
            str(ROOT / "charts/thirdparty/rocketchat"),
            "--namespace",
            "rocketchat",
            "--set",
            "membership.enabled=true",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    docs = [doc for doc in yaml.safe_load_all(result.stdout) if doc]
    job = next(d for d in docs if d["kind"] == "CronJob")
    assert job["spec"]["schedule"] == "* * * * *"
    assert job["spec"]["concurrencyPolicy"] == "Forbid"
    pod = job["spec"]["jobTemplate"]["spec"]["template"]["spec"]
    assert pod["automountServiceAccountToken"] is False
    container = pod["containers"][0]
    assert "@sha256:" in container["image"]
    assert container["command"] == ["node", "/scripts/ensure-membership.mjs"]
    env = {item["name"]: item for item in container["env"]}
    assert env["ROCKETCHAT_AUTH_TOKEN"]["valueFrom"]["secretKeyRef"] == {
        "name": "rocketchat-membership",
        "key": "auth-token",
    }
    assert "MONGO_URL" not in env
    secret = next(
        d
        for d in docs
        if d["kind"] == "ExternalSecret"
        and d["metadata"]["name"] == "rocketchat-membership"
    )
    assert secret["spec"]["secretStoreRef"]["name"] == "openbao-rocketchat-membership"
    assert {item["remoteRef"]["key"] for item in secret["spec"]["data"]} == {
        "rocketchat/prod/app/rocketchat-membership-auth-token",
        "rocketchat/prod/app/rocketchat-membership-user-id",
    }
    config = yaml.safe_load(
        (ROOT / "charts/thirdparty/openbao/values.yaml").read_text()
    )["bootstrap"]
    policy = next(
        p
        for p in config["policies"]
        if p["name"] == "read-rocketchat-membership-production"
    )
    assert "*" not in policy["hcl"]
    assert policy["hcl"].count('capabilities = ["read"]') == 2
    role = next(
        r
        for r in config["kubernetesRoles"]
        if r["name"] == "read-rocketchat-membership-production"
    )
    assert role["namespaces"] == ["rocketchat"]
    assert role["serviceAccounts"] == ["rocketchat-membership-reader"]
