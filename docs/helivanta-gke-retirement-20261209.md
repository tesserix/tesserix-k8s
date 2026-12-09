# Helivanta GKE retirement — 9 December 2026

The owner explicitly approved deleting Helivanta from GKE and then explicitly
included its GCP backups and dedicated storage. This supersedes the earlier
retain-until-AWS-acceptance condition. The AWS application remains incomplete;
this retirement removes the currently serving application.

Target: `unidevidp@gmail.com`, project `tesseracthub-480811`, cluster
`tesseract-prod-in-gke` in `asia-south1`; namespaces `helivanta`,
`helivanta-growthbook` and `kargo-helivanta` only. Shared controllers, identity,
GrowthBook, ingress and unrelated products must remain.

Before deletion, resource manifests, seven PV/disk references and secret
metadata (no values) were captured locally in an AWS KMS envelope-encrypted
configuration archive. No database contents were copied. Private evidence:
`~/.local/state/tesserix-parallel-dev/2026-12-09/helivanta-gke-retirement/`.
Archive manifest SHA256:
`3ac8cc8ee3d9556d0ce64185c194f61d53f63286493d305b88e09b5ad8383a38`.

The first GitOps step empties the child app inventory with allowEmpty enabled,
removes dedicated tunnel/recovery/token-review consumers and excludes Helivanta
from Kargo generation. Parent removal and residual namespace/PV cleanup follow
only after child pruning. The final deletion record must distinguish GCP
soft-delete/key/log retention from active resources actually removed.

Initial GitOps retirement merged as `d8533e91` (PR #1793); Kargo infra
promotions retired as `b0524a4`. Twenty-five affected historical manifest
checks pass after relocating fixtures outside the active reconciliation tree.
Repository Tests initially failed fetching the upstream Istio index (HTTP 502);
the catalogue contract initially failed on its moved manifest path, now corrected.

All three dedicated namespaces and the product workloads are now gone. CNPG
had `Delete=false`, so its approved deletion and residual namespaces were
explicitly completed after GitOps stopped managing them. The parent inventory
is now unregistered to prevent re-creation.

The four private-file buckets reject the human owner's metadata/IAM reads.
An initial local files plan was incomplete due to those 403 errors and MUST
NOT be applied; its partial change summary is not an accepted plan. The
separate backup target plan succeeded and selected exactly nine product
resources. Terraform source removes product provisioning while preserving the
project-wide storage DATA_READ/DATA_WRITE audit setting used by other products.
Historical module fixtures and tests remain archived outside deployed stacks.


## Verified deletion results

GKE GitOps completion merged in PR #1795 as `d155c801`: the empty parent is
removed, shared onboarding explicitly disables all Helivanta integrations and
its API remains ready (2 replicas, observed generation current). Readback finds
no Helivanta Argo applications or any of the three dedicated namespaces.

Deleted: CNPG/application resources; seven GKE disks/PVs; the dedicated CNPG
backup bucket (soft deletion disabled before removing all object versions);
both verification-file buckets; backup/restore service accounts; monitoring
uptime check and alert; file audit sink; dedicated custom roles and their
provisioner/key grants; two cached container packages. A further inventory
identified the terminated Tally QA VM by its exact tag and disk owner label;
that VM, its 50 GiB disk and two dedicated firewall rules were also deleted.
The shared throwaway network was preserved. No matching disk snapshots were
found for the captured product disks.

Both private-file and audit KMS version 1 are DESTROY_SCHEDULED until
2027-01-08 (GCP's 30-day delay). The file audit log bucket is DELETE_REQUESTED;
GCP controls its final removal delay. Key metadata cannot be deleted in GCP.

**Incomplete:** production quarantine/released buckets remain nonempty. The
human principal has bucket-delete permission but no object list/delete access;
a bounded DELETE returned 409, while both empty verification buckets returned
204. A separately presented approval request proposes temporary Storage Admin
access restricted to just the two remaining buckets and objects, removed after
deletion. No IAM permission widening has been performed.

Terraform retirement remains proposed in PR #1794. The valid nine-resource
backup deletion plan could not apply because Atlantis held an active plan lock;
no force-unlock was attempted. The files plan was incomplete on metadata/IAM
403s and was not applied. The active Atlantis job for an earlier revision
prevents replanning newer commits; preserve that lock until it completes. Do
not claim Terraform state reconciliation or the whole GCP cleanup is complete.

Hosted catalogue-contract, PR validation and Terraform static checks passed on
`8e358b94`. Repository Tests failed before test execution while fetching the
upstream Istio Helm repository (403/502). Historical manifest checks passed
locally (25 affected checks, then 14 focused parent/retirement checks).
