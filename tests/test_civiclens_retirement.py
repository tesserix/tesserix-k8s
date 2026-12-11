import pathlib
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class CivicLensRetirementTests(unittest.TestCase):
    def test_active_enrollment_cannot_recreate_civiclens(self):
        for relative in [
            'argocd/prod/apps/kustomization.yaml',
            'argocd/prod/projects/kustomization.yaml',
            'external-secrets/prod/kustomization.yaml',
            'k8s/operators/zitadel/claims/kustomization.yaml',
            'k8s/operators/zitadel/resources.yaml',
            'charts/apps/global-postgres/values.yaml',
            'charts/thirdparty/openbao/values.yaml',
            'charts/apps/openbao-namespace/values.yaml',
            'charts/thirdparty/istio-config/values.yaml',
            'charts/thirdparty/istio-config/values-prod.yaml',
            'argocd/prod/infrastructure/istio-auth-policies.yaml',
        ]:
            with self.subTest(path=relative):
                self.assertFalse('civiclens' in (ROOT / relative).read_text().lower(), relative)

    def test_retired_product_charts_and_deployment_roots_are_absent(self):
        for relative in ['charts/apps/civiclens-api', 'charts/apps/civiclens-ai-gateway',
                         'argocd/prod/apps/civiclens', 'argocd/prod/apps/civiclens-app-of-apps.yaml',
                         'argocd/prod/projects/civiclens.yaml', 'manifests/civiclens-istio']:
            self.assertFalse((ROOT / relative).exists(), relative)

    def test_shared_postgres_stays_rendered_without_retired_roles(self):
        rendered = subprocess.check_output(['helm', 'template', 'retirement-check',
                                            str(ROOT / 'charts/apps/global-postgres')], text=True)
        self.assertIn('kind: Cluster', rendered)
        self.assertIn('name: global-postgres', rendered)
        self.assertIn('kora_db', rendered)
        self.assertIn('homechef_db', rendered)
        self.assertFalse('civiclens' in rendered.lower(), 'Retired database or roles still rendered')


if __name__ == '__main__':
    unittest.main()
