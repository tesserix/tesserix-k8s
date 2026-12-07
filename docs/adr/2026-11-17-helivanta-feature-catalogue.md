# Helivanta deployment-owned feature catalogue

The shared onboarding-service Helm chart publishes a schema-validated ConfigMap
in the dedicated helivanta-growthbook namespace. A scheduled reconciler in that
namespace reads the mounted catalogue and the deployed Helivanta release contract,
then creates missing provider flags. Existing values are owned by console operators
and are never reset, updated or deleted by reconciliation. Missing flags always
start disabled, including flags already eligible for release.

The initial bounds are 100 definitions, a 256 KiB catalogue, one reconciliation
every five minutes, one active job, a 120-second deadline and a 15-second timeout
per provider request. This is an administrative workload below one write/second,
with reads dominating writes. Catalogue provisioning targets convergence within
ten minutes after dependency recovery, not synchronous application availability.
There is no new service, datastore or always-running controller to pay for.

The catalogue is product-scoped, not tenant-scoped. It contains keys, product
owners, dependencies, eligibility and a policy version, never users, tenant IDs,
secrets or clinical information. Helm schema validation and runtime validation
reject unknown fields, duplicates, missing dependencies, cycles and excessive
sizes. Runtime parity with the published release contract prevents a ConfigMap
from inventing releasable product capabilities. A new key needs reviewed application
UI/API bindings and a new release contract before provisioning. Arbitrary draft
controls cannot make application functionality appear.

Console manual creation uses the same approved catalogue and the existing
platform + manage-feature-flags capability, durable command journal and audit.
It creates an absent definition disabled; enabling is a separate, reviewed command
subject to compiled release eligibility and dependencies. Missing provider entries
are shown as not provisioned, rather than hiding them or claiming the provider is
down. Unexpected provider entries/configuration still fail closed.

The scheduled reconciler uses the existing private provider namespace and admin
credential; it neither reads Kubernetes resources through the API nor receives a
Kubernetes API token. It cannot modify the GitOps-owned ConfigMap. Its image is
pinned with the provider release. The credential remains server-only. GrowthBook
is the record of provisioned definitions and revisions; Job completion/logs record
machine outcomes. No credential rotation or database migration is required.

A timeout during create is resolved by reading on the next run; creates are keyed
by the provider's unique flag ID. A conflict is read and validated, never followed
by an overwrite. Preflight validates the complete catalogue and all existing
features before the first create. Partial progress is preserved and retryable;
unavailable provider/configuration stops the run and does not reset live values.
Removed entries are retained for explicit retirement review. Rollback disables the
CronJob and restores prior Git configuration; completed provider definitions are
retained disabled or at their existing operator-selected values.

Rolling compatibility must deploy first: Helivanta ignores only structurally valid,
unconditional, disabled future keys in its own release namespace. Unknown enabled,
foreign, malformed or targeted features are rejected. Unknown keys are removed
before SDK evaluation, so they cannot grant access. The console applies the same
rule for future disabled keys while requiring every known provider entry to have
valid project/environment/type metadata.

Alternatives: a long-lived Kubernetes operator adds RBAC/watch/leader-election
cost without a latency need; imperative console edits to this ConfigMap would be
reverted by Argo; blindly publishing arbitrary keys breaks older SDK consumers.
A bounded scheduled reconciler and manual provisioning of released definitions
avoid those failure modes.

Acceptance requires schema negative tests, actual Helm rendering, replay and
partial-failure tests, provider creation tests, UI creation tests, local builds,
hosted provider integration, deployment health and browser verification. Test code
or a rendered CronJob alone does not establish production acceptance.


## Existing console acceptance and API-only cutover

The deployed console authenticated the authorized platform owner, listed all 22
flags and exercised Pharmacy staff disable and restoration through the durable
journal. Commands `7e49d731-3cd5-4566-9d38-1eafb3859a55` and
`6dd90685-30d5-4595-8fdb-7b801ac25495` succeeded with provider revisions 2 and 3;
the SDK changed from six enabled flags to five and back to six. The original
provider state was restored. These checks authorize the previously approved
API-only cutover; they do not claim browser acceptance of new catalogue creation
or authenticated Helivanta tenant API gating.

The production intent now enables `apiOnly`, retaining the provider backend,
MongoDB and PVCs. The new catalogue CronJob remains disabled pending ordered
compatibility deployment and activation. No live flag deletion or value reset is
part of this change.

## Adding a future control

1. Add the capability and dependencies to Helivanta's canonical
   `contracts/release-capabilities.json`. Classify the API routes, pages and panels
   in that contract and implement their behavior. Keep `eligible: false` until the
   release tests and review are complete. Run Helivanta's canonical generators and
   checks; a provider flag alone cannot create an application feature.
2. Project the reviewed catalogue into the onboarding chart from the infrastructure
   checkout:

   ```sh
   python3 scripts/sync-helivanta-feature-catalogue.py ../helivanta/contracts/release-capabilities.json
   python3 scripts/sync-helivanta-feature-catalogue.py ../helivanta/contracts/release-capabilities.json --check
   ```

   The generated Helm values contain the full definition list; the same canonical
   JSON schema validates both Helm input and the mounted runtime catalogue. Current
   product owners are `platform`, `workforce` and `pharmacy`.
3. Deploy the reviewed application release and Helm catalogue through GitOps/Kargo.
   The reconciler refuses a catalogue that differs from the published release
   contract. Once they match, its next five-minute run creates absent definitions
   disabled. A failed dependency or lost response can be retried on the next run;
   existing settings and completed creates are retained.
4. Alternatively, an authorized operator opens **Platform → Feature flags →
   Helivanta** in `console.tesserix.app`. Missing reviewed definitions appear as
   **Not provisioned** with **Create disabled flag**. Confirm a reason to provision
   one immediately using the durable command journal. When all definitions already
   exist, that creation action is absent. The console does not accept arbitrary
   keys outside the reviewed application catalogue.
5. Enabling is a separate console command. Compiled eligibility and dependencies
   must permit it; user identity, tenant isolation and business permissions remain
   independently enforced by Helivanta. Disabling a prerequisite preserves its
   dependents' desired values and changes their effective availability.

Removing a Helm entry does not delete a flag. Retirement needs an explicit review
of application references and old replicas before any separately approved deletion.

## Staff authenticator recovery candidate

The generated catalogue for policy `2026-11-19-r1` includes
`staff_mfa_recovery`, owned by Workforce and dependent on `staff_core` and
`team_accounts`. The recovery candidate makes it eligible after isolated native
acceptance; its provider definition still starts disabled. The chart render regression checks
the published ConfigMap, not just the input values. The standard reconciler
creates the provider definition disabled only after the deployed Helivanta
contract matches this catalogue; a mismatch stops writes. Existing operator
values remain untouched.

This publishes the pending control for Console discovery; it does not enable
MFA resets, change credentials or prove a deployed recovery workflow. Final release
checks, operator activation and actual hospital/pharmacy acceptance are separate release
gates. Console currently controls availability across the product's production
environment; this change introduces no tenant-cohort targeting.

## Reviewed stocktake release candidate

Candidate application policy `2026-11-24.pharmacy-stocktake.v1` makes only
`pharmacy_stocktake` eligible, dependent on `pharmacy_setup`. Catalogue, general
stock, counter, payables and supplier collaboration stay ineligible. The rendered
ConfigMap regression asserts this exact boundary. Provisioning still creates
missing definitions disabled and preserves every existing desired value.

Deploy this catalogue after the matching Helivanta application revision is
published and verified through Kargo. The scheduled job must match the exact
public release contract before it writes. Eligibility is separate from Console
activation and grants no Staff, department or outlet authority. Current protected
checks and authenticated live acceptance remain application release gates.

The preceding catalogue repair merged in #1720. Its live scheduled job created
one disabled stocktake definition and preserved 23 existing definitions; subsequent
runs preserved all 24. This candidate does not itself enable that definition.

## Catalogue proposals release

The user-requested Helivanta proposal release adds only
`pharmacy_catalogue_proposals`, dependent on `pharmacy_setup`, in policy
`2026-12-07.pharmacy-catalogue-proposals.v1`. The dedicated workspace prepares
private sources/previews and retains reasoned row proposals under existing current
permissions and exact outlet/actor admission. Catalogue, Stock, counter and other
existing capabilities retain their prior eligibility, dependencies and desired
values. The application source is Helivanta85fd1c81; actual hosted owner/route and
release checks are recorded in its proposal implementation journal.

This generated catalogue changes no provider value. A matching deployed Helivanta
contract is required before the standard reconciler creates the one absent flag
disabled. Enabling it is the separately user-authorized audited Console operation.
No credential, role, licence, source data, product/stock effect or new database
migration is introduced by this chart change.

The updated rendered-ConfigMap regression first failed against the old policy,
then passed after the canonical sync. All four focused Helm-render/schema/no-token
checks and five fake-provider catalogue unit checks pass. Canonical sync/check and
diff whitespace checks pass. No local application or container runtime was started.

## Catalogue identity policy coordination

Helivanta candidate25207c66 adds `pharmacy_catalogue_identity` under policy
`2026-12-08.pharmacy-catalogue-identity.v1`. The generated chart mirrors its29-key
contract. Identity depends on Catalogue proposals and remains production/pilot
ineligible; this change cannot enable identity work. All28 predecessor definitions
remain byte-for-byte equivalent after parsing. Existing desired values and command
history remain owned by Console, and the reconciler creates missing definitions
disabled only after deployed application/contract parity succeeds.

Merge this chart in coordination with the paired API/shell application release.
An old running application will refuse the new catalogue epoch before any provider
write; investigate that expected mismatch rather than editing provider values.
After the matching application is healthy, verify scheduled reconciliation creates
only the disabled identity definition, preserves existing values, and still exposes
the released proposal page. Old browser clients must reload to the new policy.

The rendered-policy regression failed against the predecessor epoch and passed
after canonical regeneration. All four focused render/schema/reconciler checks and
canonical sync/check pass. This is configuration evidence, not a production rollout
or migration result. The application release retains its own protected checks,
signed-image, migration and live acceptance gates.
