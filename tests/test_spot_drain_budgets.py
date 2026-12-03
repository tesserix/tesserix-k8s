from pathlib import Path
import subprocess

import pytest
import yaml


ROOT = Path(__file__).parents[1]


@pytest.mark.parametrize('chart', ['sre-ai-agent', 'roamie-ai'])
def test_unhealthy_pods_can_move_without_reducing_healthy_replica_budget(chart):
    rendered = subprocess.check_output([
        'helm', 'template', chart, str(ROOT / 'charts/apps' / chart),
        '--set', 'enabled=true', '--set', 'validationOnly=true',
    ], text=True)
    budgets = [d for d in yaml.safe_load_all(rendered)
               if d and d['kind'] == 'PodDisruptionBudget']
    assert budgets
    for budget in budgets:
        assert budget['spec']['minAvailable'] == 1
        assert budget['spec']['unhealthyPodEvictionPolicy'] == 'AlwaysAllow'
