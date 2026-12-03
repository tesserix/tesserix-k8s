from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / 'argocd/prod/apps/ax/runtime'


def objects():
    files = list(RUNTIME.glob('*.yaml'))
    assert files, 'AX runtime manifests must exist'
    return [obj for path in files for obj in yaml.safe_load_all(path.read_text()) if obj]


def test_runtime_does_not_claim_legacy_objects_or_host_ports():
    for obj in objects():
        meta = obj.get('metadata', {})
        assert meta.get('namespace', 'ax-system') in ('ax-system', 'global')
        if obj['kind'] in ('ClusterRole', 'ClusterRoleBinding', 'PriorityClass'):
            assert meta['name'].startswith('ax-')
        if obj['kind'] == 'CustomResourceDefinition':
            assert obj['spec']['group'] == 'ax.ate.dev'
        spec = obj.get('spec', {}).get('template', {}).get('spec', {})
        for volume in spec.get('volumes', []):
            assert volume.get('hostPath', {}).get('path') != '/var/lib/ateom-gvisor'
        for container in spec.get('containers', []):
            for port in container.get('ports', []):
                assert port.get('hostPort') not in (8085, 9090)
        for rule in obj.get('rules', []):
            assert 'ate.dev' not in rule.get('apiGroups', [])


def test_ax_gitops_is_registered_and_private():
    app = yaml.safe_load((ROOT / 'argocd/prod/infrastructure/ax.yaml').read_text())
    parent = yaml.safe_load((ROOT / 'argocd/prod/infrastructure/kustomization.yaml').read_text())
    assert 'ax.yaml' in parent['resources']
    assert app['spec']['destination']['namespace'] == 'ax-system'
    for obj in objects():
        assert obj['kind'] not in ('Ingress', 'Gateway', 'HTTPRoute')
        if obj['kind'] == 'Service':
            assert obj['spec'].get('type', 'ClusterIP') == 'ClusterIP'


def test_runtime_is_rendered_unique_and_memory_bounded():
    identities = set()
    for obj in objects():
        if obj['kind'] == 'Kustomization':
            continue
        identity = (obj['apiVersion'], obj['kind'], obj['metadata'].get('namespace'), obj['metadata']['name'])
        assert identity not in identities, identity
        identities.add(identity)
        assert '${SUBSTRATE_VERSION' not in yaml.safe_dump(obj)
        spec = obj.get('spec', {}).get('template', {}).get('spec', {})
        for c in spec.get('containers', []):
            assert '@sha256:' in c['image']
            assert c['resources']['limits']['memory']


def test_control_plane_runs_nonroot_with_seccomp_and_readonly_root():
    for obj in objects():
        if obj['kind'] != 'Deployment':
            continue
        spec = obj['spec']['template']['spec']
        assert spec['securityContext']['runAsNonRoot'] is True
        assert spec['securityContext']['seccompProfile']['type'] == 'RuntimeDefault'
        for c in spec['containers']:
            assert c['securityContext']['readOnlyRootFilesystem'] is True
            assert c['securityContext']['allowPrivilegeEscalation'] is False
            assert c['securityContext']['capabilities']['drop'] == ['ALL']


def test_bootstrap_has_scoped_openbao_network_access_and_retry_hook():
    values = yaml.safe_load((ROOT / 'charts/apps/openbao-namespace/values.yaml').read_text())
    matches = [x for x in values['allowedPodSources'] if x['namespace'] == 'ax-system']
    assert matches == [{'namespace': 'ax-system', 'podLabels': {'app': 'ax-secret-bootstrap'}}]
    assert 'ax-system' not in values['allowedSources']
    job = next(o for o in objects() if o['kind'] == 'Job' and o['metadata']['name'] == 'ax-secret-bootstrap')
    assert job['metadata']['annotations']['argocd.argoproj.io/hook'] == 'Sync'


def test_required_secret_volumes_are_provisioned():
    resources = list(objects())
    provided = {'ax-postgres-ca'}  # CNPG's generated server CA.
    provided |= {o['spec']['target']['name'] for o in resources if o['kind'] == 'ExternalSecret'}
    def visit(value):
        if isinstance(value, dict):
            if 'secretName' in value and not value.get('optional', False):
                assert value['secretName'] in provided, value['secretName']
            for child in value.values():
                visit(child)
        elif isinstance(value, list):
            for child in value:
                visit(child)
    for resource in resources:
        visit(resource)


def test_sandbox_agents_cannot_preempt_existing_workloads():
    resources = list(objects())
    priorities = {o['metadata']['name']: o for o in resources if o['kind'] == 'PriorityClass'}
    for obj in resources:
        if obj['kind'] == 'DaemonSet':
            spec = obj['spec']['template']['spec']
            assert priorities[spec['priorityClassName']]['preemptionPolicy'] == 'Never'
            expressions = spec['affinity']['nodeAffinity']['requiredDuringSchedulingIgnoredDuringExecution']['nodeSelectorTerms'][0]['matchExpressions']
            assert {'key': 'topology.kubernetes.io/zone', 'operator': 'In', 'values': ['asia-south1-b', 'asia-south1-c']} in expressions


def test_argo_uses_live_server_schema_for_gke_certificate_fields():
    app = yaml.safe_load((ROOT / 'argocd/prod/infrastructure/ax.yaml').read_text())
    assert app['metadata']['annotations']['argocd.argoproj.io/compare-options'] == 'ServerSideDiff=true'


def test_sandbox_workers_follow_infrastructure_across_pool_migration():
    resources = list(objects())
    worker = next(o for o in resources if o['kind'] == 'WorkerPool')
    assert worker['spec']['template']['nodeSelector'] == {'workload': 'infrastructure'}
    assert worker['spec']['sandboxClass'] == 'gvisor'
    for obj in resources:
        if obj['kind'] == 'DaemonSet':
            assert obj['spec']['template']['spec']['nodeSelector'] == {'workload': 'infrastructure'}
