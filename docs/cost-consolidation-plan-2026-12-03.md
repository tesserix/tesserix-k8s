# Production cost consolidation plan — 3 December 2026

Goal: cut the production GKE bill from ~A$1,800/month (A$2,540 once the E2
commitments end) to ~A$1,260–1,630 by keeping four products live, shutting four
services down, parking the rest and right-sizing what stays. No cloud migration.

All figures are AUD/month incl. GST, from the billing export (30 days to
1 Dec) and a single `kubectl top` snapshot on 3 Dec. Re-check peaks before each
trim; do not treat the targets below as load-tested values.

## Decisions (owner, 3 Dec)

| Keep live | Shut down | Park (scale to zero, keep data) |
|---|---|---|
| mark8ly, helivanta, kora, roamie | support-platform (Otto) and mark8ly-otto/mongodb, openpanel, postiz, rocketchat | devai, dwellm8, scrapper, planning-poker, stockpilot, typesense, yes-hospital, civiclens, translation, gameverse, blog (mongodb-blog, cms), onboarding, homechef leftovers, kagent, ax, evals, ai-agents, ai-database |

Kept products also need: document-intelligence (`prod` and `roamie-prod`
copies), agentgateway and agentregistry, zitadel, openbao, global
(Postgres/Valkey), nats, temporal, `tesserix` (platform-api, company), and the
platform layer (istio, argocd, kargo, cert-manager, external-secrets, ESO,
cnpg-system, cloudflared, external-dns, keda, kyverno, reloader).

## Current cost by product (3 Dec)

Method: each namespace is charged `max(requested, used)` CPU and memory at the
billed E2 Mumbai rates (A$27.2/vCPU-month, A$3.65/GiB-month), scaled so the
total equals the node bill, plus its PVCs at observed PD rates. Idle node
capacity is spread pro rata. OpenCost is installed but its pod is not running,
so these are computed, not read from OpenCost.

| Product | Memory (GiB) | Today, with commitments (A$) | Commitments ended (A$) | Keep? |
|---|---|---|---|---|
| AI platform (agentgateway, agentregistry, kagent, ax, ai-database, evals) | 21.9 | 204 | 350 | gateway + registry only |
| document-intelligence (kora, roamie use it) | 12.0 | 144 | 275 | yes, trim |
| roamie (roamie-weather alone requests 16 Gi) | 17.9 | 101 | 190 | yes, trim |
| mark8ly | 19.7 | 81 | 142 | yes, trim |
| helivanta | 6.3 | 68 | 128 | yes |
| openpanel | 4.6 | 67 | 118 | shut down |
| support-platform (Otto) | 9.1 | 41 | 70 | shut down |
| rocketchat | 4.2 | 23 | 39 | shut down |
| devai | 3.9 | 15 | 29 | park |
| tesserix (home, platform-api) | 3.1 | 16 | 25 | yes (mark8ly calls it) |
| dwellm8 | 2.8 | 9 | 18 | park |
| kora | 1.8 | 11 | 17 | yes |
| postiz | 2.0 | 10 | 17 | shut down (#1739) |
| tesserix blog + cms | 1.0 | 10 | 15 | park |
| scrapper | 1.6 | 8 | 14 | park |
| planning-poker | 1.5 | 5 | 9 | park |
| stockpilot, typesense, onboarding, yes-hospital, civiclens, translation | ~2 | ~12 | ~23 | park |

Shared, paid regardless of which products run:

| | Today (A$) | Commitments ended (A$) |
|---|---|---|
| Platform (istio, argocd, kargo, monitoring, kube-system, falco, …) | 207 | 390 |
| Shared services (zitadel, openbao, global Postgres/Valkey, nats, temporal, growthbook) | 169 | 271 |
| Outside the cluster: GKE fee 102, networking 126, boot disks + snapshots ~97, Secret Manager 37, Singapore GPUs 42, other ~16 | ~420 | ~420 |
| GST ("Invoice" in the export) | ~164 | ~250 |

The kept products, fully loaded:

| | Today (A$) | Commitments ended (A$) |
|---|---|---|
| kora + roamie (own pods + AI platform + document-intelligence) | ~460 | ~830 |
| mark8ly | 81 | 142 |
| helivanta | 68 | 128 |
| Shared platform + services | ~376 | ~660 |

Zitadel and OpenFGA within the shared line:

| Component | Pods | Today (A$) | Commitments ended (A$) |
|---|---|---|---|
| Zitadel server | 3 | 15 | 29 |
| Zitadel Postgres (56 Gi PD) | 2 | ~20 | ~29 |
| Zitadel login UI | 2 | 5 | 10 |
| identity-operator | 1 | 1 | 2 |
| OpenFGA (helivanta, mark8ly, dwellm8) | 4 | ~3 | ~6 |

Self-hosted Zitadel (~A$70) is cheaper than Zitadel Cloud Pro (US$100/month,
needed for a custom domain); keep it and trim to 2 server pods.

Billing export total for the 30 days to 1 Dec: **A$1,802**.

## Step 0 — commitment cancellation (confirmed 3 Dec)

Google support confirmed all four E2 commitments are cancelled, effective
midnight Pacific on 3 Dec 2026 (08:00 UTC). At 00:23 UTC the API still listed
them `ACTIVE`, as expected before that time. From then on every node is paid
in full (~A$11/day each at the November SKU), so the six-node cluster costs
~A$31/day more than before until steps 1–5 land. Re-check after 08:00 UTC:

```bash
gcloud compute commitments list --project tesseracthub-480811
```

From 4 Dec, check the billing export for which SKU the nodes bill under. They
are provisioned as spot, but in November billed as on-demand
`E2 Instance Core/Ram running in Mumbai`. If they move to the Spot SKU the
per-node cost, and every saving below, is substantially lower.

## Step 1 — mark8ly and roamie trims (one PR each, ~29 GiB freed)

**mark8ly** — `charts/apps/mark8ly-postgres/values.yaml`
- Data is 60 MB on a 60 Gi volume; memory use 127–180 MiB against 8 Gi.
- `resources.requests/limits.memory: 8Gi → 1536Mi`,
  `postgresql.maxConnections: 400 → 100`, `sharedBuffers: 2GB → 384MB`,
  `effectiveCacheSize: 6GB → 1GB`.
- `pooler.instances: 3 → 2`; recompute the pooler pool-size budget in the
  comment block against `maxConnections` before merging.
- CNPG restarts replicas then switches over: expect a few seconds of failed
  writes. Merge outside Sydney evening.
- Leave volume sizes alone (GKE cannot shrink PVCs in place).

**mark8ly Otto removal** — `argocd/prod/apps/mark8ly/otto.yaml`,
`argocd/prod/apps/mark8ly/mongodb.yaml`, plus the admin env
`support-platform-otto` URL in `charts/apps/mark8ly-admin/templates/deployment.yaml`.
- Hide the Otto entry point in admin first (mark8ly repo), then remove the two
  Applications. Mongo PVC is `Retain`: snapshot before deletion (Step 6).

**roamie-weather** — `charts/apps/roamie-ai/values.yaml` (`weather:` block)
- Two pods request 1 CPU / 8 Gi each and use ~36 MiB total; see `WEATHER.md`.
- Decision (owner, 3 Dec): `weather.enabled: false`. The manager derives its
  self-hosted flag from this and falls back to the Google Weather API (no
  daily forecasts in Japan and a few other countries). Google gives 10,000
  free calls/month, then US$0.15 per 1,000; the export shows 8 calls in the
  last 60 days, all free. Saves ~A$165/month once commitments end.

## Step 2 — shut down Otto, openpanel, rocketchat, postiz

| Service | Where | Before removal |
|---|---|---|
| support-platform (Otto) | `argocd/prod/apps/ai-apps/support-platform-*.yaml` (10 apps) | Step 1 admin change merged. Preserve the retain decision for its four GCP secret originals (`AGENTS.md`). |
| openpanel | `argocd/prod/infrastructure/openpanel.yaml`, its entry in `istio-auth-policies.yaml` | Cloudflare Web Analytics now (owner enables per zone; mark8ly CSP allows `static.cloudflareinsights.com`), PostHog later, then ~2 weeks of overlap. Callers: mark8ly admin/storefront/onboarding/marketplace-api-admin, helivanta-api, company, tesserix-blog, tesserix-docs, homechef-web — each no-ops on an empty client ID. |
| rocketchat | `argocd/prod/infrastructure/rocketchat.yaml` | mark8ly platform-api posts onboarding to `rocketchat.tesserix.app` (`charts/apps/mark8ly-platform-api/values.yaml` ~L198): disable that integration first. |
| postiz | PR #1739 (`feat/remove-postiz`) already open | postiz.tesserix.app schedules social posts; confirm with whoever now owns content. |

Prefer park-first (replicas 0 via Application Helm parameters, as in
`monitoring-cost-park-2026-10-04.md`), delete the Applications after a week
with no complaints.

## Step 3 — park the products not kept

Park via Application Helm parameters (replicas 0, CronJobs suspended). Do not
delete namespaces, PVCs or secrets; disks stay so any product can return.

| Product | Applications |
|---|---|
| devai | `argocd/prod/apps/ai-apps/devai-*.yaml` |
| stockpilot | `argocd/prod/apps/ai-apps/stockpilot-*.yaml` |
| dwellm8 | `argocd/prod/apps/dwellm8/*` |
| planning-poker | `argocd/prod/apps/planning-poker/*` |
| gameverse | `argocd/prod/apps/gameverse/*`, `ai-apps/gameverse-mcp.yaml` |
| civiclens | `argocd/prod/apps/civiclens/*` |
| yes-hospital | `argocd/prod/apps/global/yes-hospital.yaml` |
| scrapper | `argocd/prod/projects/scrapper.yaml` |
| typesense | `argocd/prod/infrastructure/typesense.yaml` |
| blog | `argocd/prod/apps/blog/*` |
| kagent, ax, evals | `infrastructure/kagent.yaml`, `kagent-crds.yaml`, `ai-apps/kagent-agent-sync.yaml`, `infrastructure/ax-foundation.yaml`, `ax-valkey.yaml`, `apps/ax/runtime/*`, `infrastructure/evals-onboarding-operator.yaml` |
| ai-database | `argocd/prod/apps/ai-database/*` |
| homechef leftovers | `argocd/prod/apps/homechef/*`; drop the zero-allowed PDBs in `homechef` and `cloudflared-homechef` |

Before parking kagent/ax/evals/ai-database, confirm kora and roamie only use
`agentgateway-system` (`ai-gateway`, `kora-ai`, `roamie-ai`, `agentgateway-mcp`)
and `agentregistry-system` — that is what their charts reference today.

## Step 4 — trim what stays

Targets ≈ 1.5× observed memory. CPU must also come down for 2 nodes.

| Namespace | Memory reserved → target | CPU reserved → target | File(s) |
|---|---|---|---|
| document-intelligence | 12 Gi → 4.5 Gi | 5.25 → ~0.6 | `charts/apps/document-intelligence/values.yaml`, `products/roamie-prod.yaml`, `infrastructure/document-intelligence-prod.yaml`; homechef copy already at 0 — remove `products/homechef-prod.yaml` |
| agentgateway-system | 7.3 → 2.5 Gi | 1.1 → 0.3 | agentgateway charts |
| temporal-system | 6 → 1.5 Gi | — | temporal charts (helivanta and document-intelligence use it) |
| argocd | 8 → 4 Gi | — | argocd operator/chart values |
| zitadel | 3 → 2 Gi | 1.2 → 0.5 | 3 → 2 server pods; trim zitadel-postgres |
| nats | 3 → 0.5 Gi | — | nats chart |
| helivanta | — | 2.0 → ~0.8 | helivanta charts (check the API's own peak first) |
| roamie (rest) | — | 2.3 → ~0.5 | `charts/apps/roamie-*` |

## Step 5 — drain to 3 nodes, then 2

After steps 1–4 the snapshot model gives ~44 Gi reserved / 26 Gi used:

| Nodes | Memory reserved | CPU reserved |
|---|---|---|
| 3 | 52% | 87% (before step 4 CPU trims) |
| 2 | 78% | ~79% after step 4 CPU trims; 130% without them |

- ~20 CNPG primaries carry PDBs with 0 disruptions allowed (mark8ly, helivanta,
  zitadel, roamie, kora, global, tesserix, …). The autoscaler will not remove a
  node hosting one. For each node to empty: CNPG switchover of the primary to a
  replica elsewhere, then cordon and drain.
- Lower the node pool max in Terraform (`terraform-new`, via Atlantis) so the
  autoscaler cannot add the nodes back.
- Two nodes leave one zone empty; check zone-spread constraints on 3-replica
  workloads (nats, zitadel) before going below 3.

## Step 6 — disks and stray resources (approval required, irreversible)

- Snapshot then delete shut-down services' PVCs (~365 Gi standard PD, ~A$27):
  openpanel 145, support-platform 90, rocketchat 80, postiz 30, mark8ly-mongodb 20.
  Follow `storage-retirement-2026-10-04.md` (snapshot, verify restore, delete).
- Stop the Singapore spot GPU VMs when not in active use (~A$42/month).
- Delete disks of terminated VMs `win-test-vm` and `polymarket-access` after
  checking they hold nothing needed.

## Expected bill (no commitments)

| | Now | No change | After, 3 nodes | After, 2 nodes |
|---|---|---|---|---|
| Nodes (A$330 each) | CUD | 1,976 | 990 | 660 |
| Disks + snapshots | 278 | 278 | 234 | 229 |
| GKE fee | 102 | 102 | 102 | 102 |
| Networking | 126 | 126 | 111 | 106 |
| GPU VMs | 42 | 42 | 0 | 0 |
| Secrets, KMS, storage, AR, licence | 53 | 53 | 48 | 48 |
| GST | 164 | ~258 | ~149 | ~115 |
| **Total** | **1,802** | **~2,540** | **~1,630** | **~1,260** |

If the commitments stay active: ~A$1,685 after these changes.

Later (not costed above): a zonal cluster would drop the A$102 GKE fee (free
tier) and most cross-zone transfer, at the cost of a rebuild and zone-level
failure risk.

## Rollback

Parking is reversible by removing the Helm parameters. Trims are reversible by
reverting the PR. Deleted PVCs are only recoverable from their snapshots.
