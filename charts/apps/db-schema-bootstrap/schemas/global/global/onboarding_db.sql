-- onboarding_db — projection and audit ledger for onboarding-service.
-- Zitadel is the source of truth; on disagreement the projection is repaired.
-- Idempotent: safe to run on every CronJob execution. See docs/onboarding-api.md.

SET client_min_messages = warning;
SET lock_timeout = '5s';
SET statement_timeout = '2min';

-- The application connects as "onboarding", which is NOT the owner of these
-- tables. That is what makes the REVOKE at the bottom of this file stick: a
-- table owner can always re-grant itself the privileges it revoked.
-- The role itself is reconciled by CNPG managedRoles in global-postgres.

-- identity and tenant_secrets are the two questions CLAUDE.md requires before
-- any product is built, recorded as data rather than as tribal knowledge: an
-- org endpoint refuses a product whose identity is 'gip' instead of silently
-- doing nothing.
CREATE TABLE IF NOT EXISTS products (
    key                TEXT PRIMARY KEY,
    display_name       TEXT        NOT NULL,
    zitadel_project_id TEXT        NOT NULL UNIQUE,
    machine_user_id    TEXT        NOT NULL UNIQUE,
    oidc_client_id     TEXT,
    hosts              TEXT[]      NOT NULL DEFAULT '{}',
    identity           TEXT        NOT NULL DEFAULT 'zitadel'
                       CHECK (identity IN ('zitadel', 'gip')),
    tenant_secrets     TEXT        NOT NULL DEFAULT 'none'
                       CHECK (tenant_secrets IN ('openbao', 'none')),
    tenancy            TEXT        NOT NULL DEFAULT 'org'
                       CHECK (tenancy IN ('org', 'ephemeral+org')),
    roles              TEXT[]      NOT NULL DEFAULT '{}',
    data_residency     TEXT        NOT NULL DEFAULT 'in',
    state              TEXT        NOT NULL DEFAULT 'active'
                       CHECK (state IN ('active', 'suspended')),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- id IS the tenant_id: generated here, written to Zitadel org metadata, carried
-- in the token, stored on the product's own tenant row. One value, four places.
CREATE TABLE IF NOT EXISTS organizations (
    id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    zitadel_org_id     TEXT        NOT NULL UNIQUE,
    name               TEXT        NOT NULL,
    primary_domain     TEXT,
    state              TEXT        NOT NULL DEFAULT 'active'
                       CHECK (state IN ('active', 'inactive')),
    created_by_product TEXT REFERENCES products (key),
    billing_email      TEXT,
    support_email      TEXT,
    plan               TEXT,
    seats              INTEGER,
    region             TEXT,
    -- The caller's own id for this customer (a CRM record, a signup id). The
    -- one field that makes reconciliation possible without matching on name.
    external_ref       TEXT,
    labels             JSONB       NOT NULL DEFAULT '{}'::jsonb,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS organizations_external_ref_idx
    ON organizations (created_by_product, external_ref) WHERE external_ref IS NOT NULL;

-- The entitlement join. Every product-scoped read and write is gated on a live
-- row here; without one the API answers 404 rather than confirming the org id.
CREATE TABLE IF NOT EXISTS org_products (
    org_id      UUID NOT NULL REFERENCES organizations (id) ON DELETE CASCADE,
    product_key TEXT NOT NULL REFERENCES products (key),
    roles       TEXT[]      NOT NULL DEFAULT '{}',
    granted_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    revoked_at  TIMESTAMPTZ,
    PRIMARY KEY (org_id, product_key)
);

CREATE INDEX IF NOT EXISTS org_products_product_idx
    ON org_products (product_key) WHERE revoked_at IS NULL;

CREATE TABLE IF NOT EXISTS domains (
    org_id          UUID NOT NULL REFERENCES organizations (id) ON DELETE CASCADE,
    domain          TEXT NOT NULL,
    state           TEXT NOT NULL DEFAULT 'pending'
                    CHECK (state IN ('pending', 'verified', 'failed')),
    challenge_type  TEXT,
    challenge_value TEXT,
    last_checked_at TIMESTAMPTZ,
    verified_at     TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (org_id, domain)
);

-- A domain resolves to at most one organization, or discovery is ambiguous.
CREATE UNIQUE INDEX IF NOT EXISTS domains_verified_unique
    ON domains (domain) WHERE state = 'verified';

-- No secrets here, ever. The IdP client secret is passed through to Zitadel's
-- encrypted eventstore; a copy, where one is genuinely needed, goes to OpenBao.
CREATE TABLE IF NOT EXISTS idps (
    org_id         UUID NOT NULL REFERENCES organizations (id) ON DELETE CASCADE,
    zitadel_idp_id TEXT NOT NULL,
    type           TEXT NOT NULL
                   CHECK (type IN ('okta', 'entra', 'google', 'github', 'oidc', 'saml', 'ldap')),
    display_name   TEXT        NOT NULL,
    auto_register  BOOLEAN     NOT NULL DEFAULT false,
    state          TEXT        NOT NULL DEFAULT 'active'
                   CHECK (state IN ('active', 'pending', 'inactive')),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (org_id, zitadel_idp_id)
);

-- Scoped to the actor so one caller cannot replay another caller's response.
CREATE TABLE IF NOT EXISTS idempotency_keys (
    actor         TEXT        NOT NULL,
    key           TEXT        NOT NULL,
    request_hash  TEXT        NOT NULL,
    status        INTEGER     NOT NULL,
    response_body BYTEA       NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at    TIMESTAMPTZ NOT NULL,
    PRIMARY KEY (actor, key)
);

CREATE INDEX IF NOT EXISTS idempotency_keys_expiry_idx ON idempotency_keys (expires_at);

-- Self-service Agent Registry workspaces. The internal UUID remains the
-- platform tenant id while zitadel_org_id is the signed org claim presented to
-- Registry. project_grant_id is required to grant publisher service users the
-- Registry project's roles without trusting caller-supplied identity ids.
CREATE TABLE IF NOT EXISTS registry_tenants (
    tenant_id         UUID PRIMARY KEY REFERENCES organizations (id) ON DELETE CASCADE,
    zitadel_org_id    TEXT        NOT NULL UNIQUE,
    owner_subject     TEXT        NOT NULL UNIQUE,
    slug              TEXT        NOT NULL UNIQUE,
    namespace         TEXT        NOT NULL UNIQUE,
    project_grant_id  TEXT        NOT NULL,
    state             TEXT        NOT NULL DEFAULT 'pending'
                      CHECK (state IN ('pending', 'ready', 'failed', 'needs_support')),
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Projection only: the OAuth verifier and one-time client secret live in
-- Zitadel. In particular, no secret, hash, or verifier may be added here.
CREATE TABLE IF NOT EXISTS registry_credentials (
    id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id         UUID        NOT NULL REFERENCES registry_tenants (tenant_id) ON DELETE CASCADE,
    zitadel_user_id   TEXT        NOT NULL UNIQUE,
    client_id         TEXT        NOT NULL UNIQUE,
    name              TEXT        NOT NULL,
    scopes            TEXT[]      NOT NULL,
    namespaces        TEXT[]      NOT NULL,
    kinds             TEXT[]      NOT NULL,
    created_by        TEXT        NOT NULL,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at        TIMESTAMPTZ NOT NULL,
    status            TEXT        NOT NULL DEFAULT 'active'
                      CHECK (status IN ('active', 'rotating', 'expired', 'revoked')),
    rotated_from      UUID REFERENCES registry_credentials (id),
    cutover_at        TIMESTAMPTZ,
    revoked_at        TIMESTAMPTZ,
    last_used_at      TIMESTAMPTZ,
    CHECK (cardinality(scopes) BETWEEN 1 AND 3),
    CHECK (cardinality(namespaces) BETWEEN 1 AND 20),
    CHECK (cardinality(kinds) BETWEEN 1 AND 9),
    CHECK (expires_at > created_at)
);

CREATE INDEX IF NOT EXISTS registry_credentials_tenant_idx
    ON registry_credentials (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS registry_credentials_reap_idx
    ON registry_credentials (expires_at, cutover_at)
    WHERE status IN ('active', 'rotating');

-- Append-only and hash-chained. hash covers the row's own fields plus
-- prev_hash, so an edit or deletion breaks the chain even for someone holding
-- the application's own credential.
CREATE TABLE IF NOT EXISTS audit_events (
    seq         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    actor_type  TEXT NOT NULL CHECK (actor_type IN ('platform', 'product', 'org_admin', 'system')),
    actor_id    TEXT NOT NULL,
    product_key TEXT,
    org_id      UUID,
    action      TEXT NOT NULL,
    target      TEXT,
    outcome     TEXT NOT NULL CHECK (outcome IN ('success', 'denied', 'error')),
    request_id  TEXT NOT NULL,
    -- TEXT, not JSONB: the hash is taken over these exact bytes, and jsonb
    -- re-renders what it is given (key order, whitespace), so a jsonb column
    -- returns a different string than the one that was hashed.
    detail      TEXT NOT NULL DEFAULT '{}' CHECK (detail::jsonb IS NOT NULL),
    prev_hash   TEXT NOT NULL,
    hash        TEXT NOT NULL UNIQUE
);

CREATE INDEX IF NOT EXISTS audit_events_org_idx ON audit_events (org_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS audit_events_actor_idx ON audit_events (actor_id, occurred_at DESC);

-- Submitted signup commands are private intake, not native or business masters.
CREATE TABLE IF NOT EXISTS customer_signups (
    id UUID PRIMARY KEY,
    product_key TEXT NOT NULL REFERENCES products(key) CHECK (product_key = 'helivanta'),
    tenant_id UUID NOT NULL UNIQUE,
    resource_id UUID NOT NULL UNIQUE,
    owner_subject TEXT NOT NULL UNIQUE,
    receipt_hash BYTEA NOT NULL CHECK (octet_length(receipt_hash) = 32),
    receipt_expires_at TIMESTAMPTZ NOT NULL DEFAULT now() + interval '7 days',
    receipt_verified BOOLEAN NOT NULL DEFAULT false,
    primary_credential_configured BOOLEAN NOT NULL DEFAULT false,
    proof_attempts INTEGER NOT NULL DEFAULT 0 CHECK (proof_attempts BETWEEN 0 AND 5),
    proof_window_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    mail_attempts INTEGER NOT NULL DEFAULT 0 CHECK (mail_attempts BETWEEN 0 AND 3),
    mail_window_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    intent_hash BYTEA NOT NULL CHECK (octet_length(intent_hash) = 32),
    owner_email_hash BYTEA NOT NULL CHECK (octet_length(owner_email_hash) = 32),
    input JSONB NOT NULL CHECK (jsonb_typeof(input) = 'object' AND octet_length(input::text) <= 8192),
    state TEXT NOT NULL DEFAULT 'recorded'
        CHECK (state IN ('recorded','identity_requested','existing_account','needs_support','ready')),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 20),
    retry_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    lease_until TIMESTAMPTZ,
    lease_id UUID,
    CHECK ((lease_id IS NULL) = (lease_until IS NULL)),
    error_code TEXT NOT NULL DEFAULT '' CHECK (length(error_code) <= 80),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE customer_signups ADD COLUMN IF NOT EXISTS primary_credential_configured BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE customer_signups ADD COLUMN IF NOT EXISTS existing_owner_subject TEXT NOT NULL DEFAULT ''
    CHECK (existing_owner_subject = '' OR existing_owner_subject ~ '^[A-Za-z0-9_-]{1,200}$');
ALTER TABLE customer_signups ADD COLUMN IF NOT EXISTS existing_owner_auth_time TIMESTAMPTZ;
ALTER TABLE customer_signups ADD COLUMN IF NOT EXISTS email_accepted_at TIMESTAMPTZ;
ALTER TABLE customer_signups ADD COLUMN IF NOT EXISTS email_provider_id TEXT NOT NULL DEFAULT '';
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='customer_signups'::regclass AND conname='customer_signup_email_acceptance_evidence') THEN
        ALTER TABLE customer_signups ADD CONSTRAINT customer_signup_email_acceptance_evidence
            CHECK ((email_accepted_at IS NULL) = (email_provider_id = '') AND
                (email_provider_id = '' OR email_provider_id ~ '^[A-Za-z0-9_-]{1,200}$'));
    END IF;
END $$;
CREATE OR REPLACE FUNCTION preserve_customer_signup_email_acceptance() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.email_accepted_at IS NOT NULL AND
        (NEW.email_accepted_at, NEW.email_provider_id) IS DISTINCT FROM (OLD.email_accepted_at, OLD.email_provider_id) THEN
        RAISE EXCEPTION 'Initial email acceptance evidence is immutable';
    END IF;
    RETURN NEW;
END $$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='customer_signups'::regclass AND tgname='customer_signup_email_acceptance_immutable') THEN
        CREATE TRIGGER customer_signup_email_acceptance_immutable BEFORE UPDATE ON customer_signups
            FOR EACH ROW EXECUTE FUNCTION preserve_customer_signup_email_acceptance();
    END IF;
END $$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='customer_signups'::regclass AND conname='customer_signup_existing_owner_evidence') THEN
        ALTER TABLE customer_signups ADD CONSTRAINT customer_signup_existing_owner_evidence
            CHECK ((existing_owner_subject = '') = (existing_owner_auth_time IS NULL));
    END IF;
END $$;
CREATE INDEX IF NOT EXISTS customer_signups_created_at ON customer_signups(created_at);
-- Email is a delivery address; each tenant owns an independent native user.
DROP INDEX IF EXISTS customer_signups_new_owner_email_reservation;
DROP INDEX IF EXISTS customer_signups_email_reservation;
-- Non-unique delivery-abuse lookup; never an identity or account-reuse key.
CREATE INDEX CONCURRENTLY IF NOT EXISTS customer_signups_recipient_mail_budget
    ON customer_signups(owner_email_hash,tenant_id);
CREATE INDEX IF NOT EXISTS customer_signups_retry
    ON customer_signups(retry_at,id) WHERE state IN ('recorded','identity_requested');
CREATE INDEX IF NOT EXISTS customer_signups_unbound_legacy_retry
    ON customer_signups(retry_at,id) WHERE state='existing_account' AND existing_owner_subject='';
CREATE OR REPLACE FUNCTION preserve_customer_signup_intent() RETURNS trigger
LANGUAGE plpgsql AS $$ BEGIN
    IF ROW(NEW.id,NEW.product_key,NEW.tenant_id,NEW.resource_id,NEW.owner_subject,NEW.intent_hash,NEW.owner_email_hash,NEW.input,NEW.created_at)
        IS DISTINCT FROM ROW(OLD.id,OLD.product_key,OLD.tenant_id,OLD.resource_id,OLD.owner_subject,OLD.intent_hash,OLD.owner_email_hash,OLD.input,OLD.created_at) THEN
        RAISE EXCEPTION 'customer signup intent is immutable' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END $$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'customer_signups'::regclass AND tgname = 'customer_signup_intent_immutable') THEN
        CREATE TRIGGER customer_signup_intent_immutable BEFORE UPDATE ON customer_signups
            FOR EACH ROW EXECUTE FUNCTION preserve_customer_signup_intent();
    END IF;
END $$;

CREATE OR REPLACE FUNCTION guard_customer_signup_existing_owner() RETURNS trigger
LANGUAGE plpgsql AS $$ BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.existing_owner_subject <> '' OR NEW.existing_owner_auth_time IS NOT NULL THEN
            RAISE EXCEPTION 'existing signup owner requires authenticated continuation' USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;
    IF ROW(NEW.existing_owner_subject,NEW.existing_owner_auth_time)
        IS DISTINCT FROM ROW(OLD.existing_owner_subject,OLD.existing_owner_auth_time) THEN
        IF OLD.existing_owner_subject <> '' OR NEW.existing_owner_subject = ''
            OR OLD.state <> 'existing_account' OR NEW.state <> 'recorded'
            OR NEW.existing_owner_auth_time IS NULL
            OR NEW.existing_owner_auth_time < clock_timestamp() - interval '5 minutes'
            OR NEW.existing_owner_auth_time > clock_timestamp() + interval '30 seconds'
            OR NOT NEW.receipt_verified OR NOT NEW.primary_credential_configured
            OR NEW.receipt_hash = OLD.receipt_hash OR NEW.lease_id IS NOT NULL
            OR NEW.error_code <> ''
            OR current_setting('app.customer_signup_existing_owner', true) IS DISTINCT FROM NEW.existing_owner_subject THEN
            RAISE EXCEPTION 'existing signup owner binding is immutable or unverified' USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NEW;
END $$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='customer_signups'::regclass AND tgname='customer_signup_existing_owner_guard') THEN
        CREATE TRIGGER customer_signup_existing_owner_guard BEFORE INSERT OR UPDATE ON customer_signups
            FOR EACH ROW EXECUTE FUNCTION guard_customer_signup_existing_owner();
    END IF;
END $$;

-- Mailbox discovery is separate from signup receipts and native authentication.
CREATE TABLE IF NOT EXISTS account_discovery_challenges (
    id UUID PRIMARY KEY CHECK (substring(id::text,15,1) = '7'),
    browser_hash BYTEA NOT NULL CHECK (octet_length(browser_hash) = 32),
    source_hash BYTEA NOT NULL CHECK (octet_length(source_hash) = 32),
    email TEXT NOT NULL CHECK (length(email) BETWEEN 3 AND 200),
    code_hash BYTEA NOT NULL CHECK (octet_length(code_hash) = 32),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 5),
    verified_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at TIMESTAMPTZ NOT NULL,
    CHECK (expires_at > created_at AND expires_at <= created_at + INTERVAL '10 minutes'),
    CHECK (verified_at IS NULL OR (verified_at >= created_at AND verified_at < expires_at))
);
CREATE INDEX IF NOT EXISTS account_discovery_recipient_budget ON account_discovery_challenges(email,created_at);
CREATE INDEX IF NOT EXISTS account_discovery_source_budget ON account_discovery_challenges(source_hash,created_at);
CREATE INDEX IF NOT EXISTS account_discovery_expiry ON account_discovery_challenges(created_at);
-- A password_recovery proof may later be adopted into one tenant-bound recovery
-- challenge (helivanta#1939); an accounts proof never authorizes a reset.
ALTER TABLE account_discovery_challenges ADD COLUMN IF NOT EXISTS purpose TEXT NOT NULL DEFAULT 'accounts'
    CHECK (purpose IN ('accounts','password_recovery'));

GRANT USAGE ON SCHEMA public TO onboarding;

GRANT SELECT, INSERT, UPDATE, DELETE ON
    products, organizations, org_products, domains, idps, idempotency_keys,
    registry_tenants, registry_credentials, customer_signups, account_discovery_challenges
    TO onboarding;

-- The whole point: the application may append to the ledger and read it back,
-- and can do nothing else to it.
GRANT SELECT, INSERT ON audit_events TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON audit_events FROM onboarding;

-- Durable Staff creation input outlives the expiring request cache. Retain the
-- tenant/product references on offboarding; deleting an identity is no reason
-- to discard whether its creation was already dispatched.
CREATE TABLE IF NOT EXISTS staff_identity_commands (
    id                  UUID PRIMARY KEY CHECK (substring(id::text, 15, 1) = '7'),
    org_id              UUID NOT NULL REFERENCES organizations (id) ON DELETE RESTRICT,
    product_key         TEXT NOT NULL REFERENCES products (key) ON DELETE RESTRICT,
    machine_subject     TEXT NOT NULL CHECK (machine_subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    actor_subject       TEXT NOT NULL CHECK (actor_subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    provider_org_id     TEXT NOT NULL CHECK (provider_org_id ~ '^[A-Za-z0-9_-]{1,200}$'),
    provider_project_id TEXT NOT NULL CHECK (provider_project_id ~ '^[A-Za-z0-9_-]{1,200}$'),
    provider_user_id    TEXT NOT NULL UNIQUE CHECK (provider_user_id ~ '^[A-Za-z0-9_-]{1,200}$'),
    binding_nonce       TEXT NOT NULL UNIQUE CHECK (binding_nonce ~ '^[A-Za-z0-9_-]{16,200}$'),
    email               TEXT NOT NULL CHECK (length(email) BETWEEN 3 AND 200
                            AND email = btrim(email) AND email !~ '[[:cntrl:]]'),
    given_name          TEXT NOT NULL CHECK (length(given_name) BETWEEN 1 AND 200
                            AND given_name = btrim(given_name) AND given_name !~ '[[:cntrl:]]'),
    family_name         TEXT NOT NULL CHECK (length(family_name) BETWEEN 1 AND 200
                            AND family_name = btrim(family_name) AND family_name !~ '[[:cntrl:]]'),
    reason              TEXT NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 2000),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (id, provider_user_id)
);

CREATE INDEX IF NOT EXISTS staff_identity_commands_org_idx
    ON staff_identity_commands (org_id, product_key, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS staff_identity_commands_product_idx
    ON staff_identity_commands (product_key, created_at DESC, id DESC);

GRANT SELECT, INSERT ON staff_identity_commands TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_commands FROM onboarding;

-- Never expire or delete dispatch claims: an uncertain response may conceal a
-- successful provider creation, including one subsequently deleted upstream.
CREATE TABLE IF NOT EXISTS staff_identity_dispatches (
    command_id UUID PRIMARY KEY REFERENCES staff_identity_commands (id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT ON staff_identity_dispatches TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_dispatches FROM onboarding;

CREATE TABLE IF NOT EXISTS staff_identity_creations (
    command_id          UUID PRIMARY KEY REFERENCES staff_identity_dispatches (command_id) ON DELETE RESTRICT,
    provider_user_id    TEXT NOT NULL,
    -- Preserve the provider timestamp's exact nanoseconds; PostgreSQL native
    -- timestamps round to microseconds and cannot replay this source fact.
    source_creation_time TEXT NOT NULL CHECK (
        length(source_creation_time) BETWEEN 20 AND 30
        AND source_creation_time ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?Z$'
        AND source_creation_time::timestamptz > '0001-01-01T00:00:00Z'::timestamptz
    ),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    FOREIGN KEY (command_id, provider_user_id)
        REFERENCES staff_identity_commands (id, provider_user_id) ON DELETE RESTRICT
);

GRANT SELECT, INSERT ON staff_identity_creations TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_creations FROM onboarding;

-- A new command cannot bypass an unresolved create by changing its command ID.
-- The root is permanent; reviewed replacements must retain explicit lineage.
CREATE UNIQUE INDEX IF NOT EXISTS staff_identity_commands_contact_idx
    ON staff_identity_commands (id, provider_org_id, email);

CREATE TABLE IF NOT EXISTS staff_identity_contact_claims (
    root_command_id UUID PRIMARY KEY,
    provider_org_id TEXT NOT NULL,
    email           TEXT NOT NULL,
    -- Computed by the owner with Go strings.ToLower, as in Zitadel v4.15.3
    -- username constraints. Never use address-provider-specific rewriting.
    email_key       TEXT NOT NULL CHECK (length(email_key) BETWEEN 3 AND 200
                         AND email_key = btrim(email_key) AND email_key !~ '[[:cntrl:]]'),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (provider_org_id, email_key),
    FOREIGN KEY (root_command_id, provider_org_id, email)
        REFERENCES staff_identity_commands (id, provider_org_id, email) ON DELETE RESTRICT
);

GRANT SELECT, INSERT ON staff_identity_contact_claims TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_contact_claims FROM onboarding;

CREATE INDEX IF NOT EXISTS audit_events_staff_command_idx
    ON audit_events (org_id, product_key, actor_id, target, seq DESC)
    WHERE actor_type = 'product' AND action LIKE 'staff.identity.%';

-- Ephemeral pagination positions, not authority or immutable business facts.
CREATE TABLE IF NOT EXISTS staff_identity_history_cursors (
    token_hash  TEXT PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
    command_id  UUID NOT NULL REFERENCES staff_identity_commands(id) ON DELETE CASCADE,
    scope_hash  TEXT NOT NULL CHECK (scope_hash ~ '^[0-9a-f]{64}$'),
    before_seq  BIGINT NOT NULL CHECK (before_seq > 0),
    expires_at  TIMESTAMPTZ NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (expires_at > created_at)
);
CREATE INDEX IF NOT EXISTS staff_identity_history_cursors_expiry_idx
    ON staff_identity_history_cursors (expires_at, token_hash);
CREATE INDEX IF NOT EXISTS staff_identity_history_cursors_command_idx
    ON staff_identity_history_cursors (command_id);
GRANT SELECT, INSERT, DELETE ON staff_identity_history_cursors TO onboarding;
REVOKE UPDATE, TRUNCATE ON staff_identity_history_cursors FROM onboarding;
-- PostgreSQL row locking needs an UPDATE privilege; RLS below rejects every
-- actual update while allowing continuation/collector locks.
GRANT UPDATE (token_hash) ON staff_identity_history_cursors TO onboarding;
ALTER TABLE staff_identity_history_cursors ENABLE ROW LEVEL SECURITY;
ALTER TABLE staff_identity_history_cursors FORCE ROW LEVEL SECURITY;
DO $$ BEGIN
    IF NOT EXISTS (SELECT FROM pg_policies WHERE schemaname='public'
                   AND tablename='staff_identity_history_cursors' AND policyname='staff_history_cursor_select') THEN
        CREATE POLICY staff_history_cursor_select ON staff_identity_history_cursors
            FOR SELECT TO onboarding USING (true);
    END IF;
    IF NOT EXISTS (SELECT FROM pg_policies WHERE schemaname='public'
                   AND tablename='staff_identity_history_cursors' AND policyname='staff_history_cursor_insert') THEN
        CREATE POLICY staff_history_cursor_insert ON staff_identity_history_cursors
            FOR INSERT TO onboarding WITH CHECK (true);
    END IF;
    IF NOT EXISTS (SELECT FROM pg_policies WHERE schemaname='public'
                   AND tablename='staff_identity_history_cursors' AND policyname='staff_history_cursor_delete_expired') THEN
        CREATE POLICY staff_history_cursor_delete_expired ON staff_identity_history_cursors
            FOR DELETE TO onboarding USING (expires_at<=now());
    END IF;
    IF NOT EXISTS (SELECT FROM pg_policies WHERE schemaname='public'
                   AND tablename='staff_identity_history_cursors' AND policyname='staff_history_cursor_lock_only') THEN
        CREATE POLICY staff_history_cursor_lock_only ON staff_identity_history_cursors
            FOR UPDATE TO onboarding USING (true) WITH CHECK (false);
    END IF;
END $$;

-- Recovery retains the original initiator and separate maker/reviewer facts.
CREATE UNIQUE INDEX IF NOT EXISTS staff_identity_commands_recovery_actor_idx
    ON staff_identity_commands (id, actor_subject, provider_user_id);

CREATE TABLE IF NOT EXISTS staff_identity_recovery_requests (
    id                        UUID PRIMARY KEY CHECK (substring(id::text, 15, 1) = '7'),
    command_id                UUID NOT NULL REFERENCES staff_identity_dispatches(command_id) ON DELETE RESTRICT,
    original_actor_subject    TEXT NOT NULL,
    original_user_id          TEXT NOT NULL,
    requested_by              TEXT NOT NULL CHECK (requested_by ~ '^[A-Za-z0-9_-]{1,200}$'),
    requested_action          TEXT NOT NULL CHECK (requested_action IN ('close_unresolved', 'replace')),
    replacement_actor_subject TEXT NOT NULL DEFAULT '',
    reason                    TEXT NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 2000
                                  AND reason !~ '[[:cntrl:]]'),
    evidence_reference        TEXT NOT NULL CHECK (evidence_reference ~ '^[A-Za-z0-9][A-Za-z0-9._:/-]{0,199}$'),
    created_at                TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK ((requested_action = 'close_unresolved' AND replacement_actor_subject = '')
        OR (requested_action = 'replace' AND replacement_actor_subject ~ '^[A-Za-z0-9_-]{1,200}$')),
    FOREIGN KEY (command_id, original_actor_subject, original_user_id)
        REFERENCES staff_identity_commands (id, actor_subject, provider_user_id) ON DELETE RESTRICT,
    UNIQUE (id, command_id, requested_by, original_actor_subject, original_user_id, requested_action, replacement_actor_subject)
);
CREATE INDEX IF NOT EXISTS staff_identity_recovery_requests_command_idx
    ON staff_identity_recovery_requests(command_id, created_at DESC, id DESC);
GRANT SELECT, INSERT ON staff_identity_recovery_requests TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_recovery_requests FROM onboarding;

CREATE TABLE IF NOT EXISTS staff_identity_recovery_decisions (
    request_id                UUID PRIMARY KEY,
    command_id                UUID NOT NULL,
    requested_by              TEXT NOT NULL,
    original_actor_subject    TEXT NOT NULL,
    original_user_id          TEXT NOT NULL,
    requested_action          TEXT NOT NULL,
    replacement_actor_subject TEXT NOT NULL DEFAULT '',
    reviewed_by               TEXT NOT NULL CHECK (reviewed_by ~ '^[A-Za-z0-9_-]{1,200}$'),
    decision                  TEXT NOT NULL CHECK (decision IN ('approved', 'rejected')),
    reason                    TEXT NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 2000
                                  AND reason !~ '[[:cntrl:]]'),
    created_at                TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (reviewed_by <> requested_by AND reviewed_by <> original_actor_subject
        AND reviewed_by <> replacement_actor_subject AND reviewed_by <> original_user_id),
    FOREIGN KEY (request_id, command_id, requested_by, original_actor_subject, original_user_id, requested_action, replacement_actor_subject)
        REFERENCES staff_identity_recovery_requests
            (id, command_id, requested_by, original_actor_subject, original_user_id, requested_action, replacement_actor_subject)
        ON DELETE RESTRICT
);
CREATE UNIQUE INDEX IF NOT EXISTS staff_identity_recovery_decisions_replacement_idx
    ON staff_identity_recovery_decisions(command_id)
    WHERE decision = 'approved' AND requested_action = 'replace';
CREATE INDEX IF NOT EXISTS staff_identity_recovery_decisions_command_idx
    ON staff_identity_recovery_decisions(command_id, created_at DESC, request_id DESC);
GRANT SELECT, INSERT ON staff_identity_recovery_decisions TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_recovery_decisions FROM onboarding;

CREATE INDEX CONCURRENTLY IF NOT EXISTS staff_identity_recovery_decisions_active_idx
    ON staff_identity_recovery_decisions(command_id) WHERE decision = 'approved';

-- Successors retain exact approval, source scope and a non-branching permanent root.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS staff_identity_commands_lineage_scope_idx
    ON staff_identity_commands (id, org_id, product_key, provider_org_id, provider_project_id, email);
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS staff_identity_recovery_decisions_lineage_idx
    ON staff_identity_recovery_decisions
        (request_id, command_id, replacement_actor_subject, requested_action, decision);

CREATE TABLE IF NOT EXISTS staff_identity_replacements (
    parent_command_id          UUID PRIMARY KEY,
    successor_command_id       UUID NOT NULL UNIQUE,
    root_command_id            UUID NOT NULL REFERENCES staff_identity_contact_claims(root_command_id) ON DELETE RESTRICT,
    request_id                 UUID NOT NULL UNIQUE,
    org_id                     UUID NOT NULL,
    product_key                TEXT NOT NULL,
    provider_org_id            TEXT NOT NULL,
    provider_project_id        TEXT NOT NULL,
    email                      TEXT NOT NULL,
    replacement_actor_subject  TEXT NOT NULL,
    successor_user_id          TEXT NOT NULL,
    generation                 INTEGER NOT NULL CHECK (generation > 0),
    parent_generation          INTEGER GENERATED ALWAYS AS (generation - 1) STORED,
    previous_successor_id      UUID GENERATED ALWAYS AS
        (CASE WHEN generation > 1 THEN parent_command_id ELSE NULL END) STORED,
    requested_action           TEXT GENERATED ALWAYS AS ('replace'::text) STORED,
    decision                   TEXT GENERATED ALWAYS AS ('approved'::text) STORED,
    created_at                 TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (successor_command_id <> parent_command_id AND successor_command_id <> root_command_id),
    CHECK ((generation = 1 AND parent_command_id = root_command_id)
        OR (generation > 1 AND parent_command_id <> root_command_id)),
    FOREIGN KEY (parent_command_id, org_id, product_key, provider_org_id, provider_project_id, email)
        REFERENCES staff_identity_commands
            (id, org_id, product_key, provider_org_id, provider_project_id, email) ON DELETE RESTRICT,
    FOREIGN KEY (successor_command_id, org_id, product_key, provider_org_id, provider_project_id, email)
        REFERENCES staff_identity_commands
            (id, org_id, product_key, provider_org_id, provider_project_id, email) ON DELETE RESTRICT,
    FOREIGN KEY (root_command_id, org_id, product_key, provider_org_id, provider_project_id, email)
        REFERENCES staff_identity_commands
            (id, org_id, product_key, provider_org_id, provider_project_id, email) ON DELETE RESTRICT,
    FOREIGN KEY (successor_command_id, replacement_actor_subject, successor_user_id)
        REFERENCES staff_identity_commands (id, actor_subject, provider_user_id) ON DELETE RESTRICT,
    FOREIGN KEY (request_id, parent_command_id, replacement_actor_subject, requested_action, decision)
        REFERENCES staff_identity_recovery_decisions
            (request_id, command_id, replacement_actor_subject, requested_action, decision) ON DELETE RESTRICT,
    UNIQUE (successor_command_id, root_command_id, generation),
    FOREIGN KEY (previous_successor_id, root_command_id, parent_generation)
        REFERENCES staff_identity_replacements
            (successor_command_id, root_command_id, generation) ON DELETE RESTRICT
);
CREATE INDEX IF NOT EXISTS staff_identity_replacements_root_idx
    ON staff_identity_replacements(root_command_id, generation);
GRANT SELECT, INSERT ON staff_identity_replacements TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_replacements FROM onboarding;

-- Historical identity creators/accounts remain interested parties in later generations.
CREATE INDEX CONCURRENTLY IF NOT EXISTS staff_identity_replacements_actor_idx
    ON staff_identity_replacements(root_command_id, replacement_actor_subject);
CREATE INDEX CONCURRENTLY IF NOT EXISTS staff_identity_replacements_user_idx
    ON staff_identity_replacements(root_command_id, successor_user_id);

-- Recipient proof is separate from immutable account creation and business access.
CREATE TABLE IF NOT EXISTS staff_identity_setups (
    command_id UUID PRIMARY KEY REFERENCES staff_identity_creations(command_id) ON DELETE RESTRICT,
    email_confirmed_at TIMESTAMPTZ,
    password_configured_at TIMESTAMPTZ,
    lease_id UUID,
    lease_until TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK ((lease_id IS NULL) = (lease_until IS NULL))
);
GRANT SELECT, INSERT ON staff_identity_setups TO onboarding;
GRANT UPDATE (email_confirmed_at, password_configured_at, lease_id, lease_until, updated_at) ON staff_identity_setups TO onboarding;
REVOKE DELETE, TRUNCATE ON staff_identity_setups FROM onboarding;

CREATE TABLE IF NOT EXISTS staff_identity_invitation_attempts (
    id UUID PRIMARY KEY CHECK (substring(id::text, 15, 1) = '7'),
    command_id UUID NOT NULL REFERENCES staff_identity_setups(command_id) ON DELETE RESTRICT,
    sequence BIGINT GENERATED ALWAYS AS IDENTITY,
    token_hash BYTEA NOT NULL UNIQUE CHECK (octet_length(token_hash) = 32),
    phase TEXT NOT NULL CHECK (phase IN ('email', 'password')),
    expires_at TIMESTAMPTZ NOT NULL,
    accepted_at TIMESTAMPTZ,
    provider_id TEXT CHECK (provider_id ~ '^[A-Za-z0-9_-]{1,200}$'),
    consumed_at TIMESTAMPTZ,
    proof_attempts INTEGER NOT NULL DEFAULT 0 CHECK (proof_attempts BETWEEN 0 AND 10),
    proof_uncertain BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (expires_at = created_at + interval '30 minutes'),
    CHECK ((accepted_at IS NULL) = (provider_id IS NULL))
);
CREATE INDEX IF NOT EXISTS staff_identity_invitation_command_idx
    ON staff_identity_invitation_attempts(command_id, created_at DESC, sequence DESC);
GRANT SELECT, INSERT ON staff_identity_invitation_attempts TO onboarding;
GRANT UPDATE (accepted_at, provider_id, consumed_at, proof_attempts, proof_uncertain) ON staff_identity_invitation_attempts TO onboarding;
REVOKE DELETE, TRUNCATE ON staff_identity_invitation_attempts FROM onboarding;
-- helivanta#1948: the current product-authorised human who requested a product
-- delivery. NULL marks a recipient-initiated resend (or a row from before #1948).
-- Not in the UPDATE grant above, so it is immutable once inserted.
ALTER TABLE staff_identity_invitation_attempts ADD COLUMN IF NOT EXISTS requested_by TEXT
    CHECK (requested_by ~ '^[A-Za-z0-9_-]{1,200}$');

-- helivanta#1948: a product revocation supersedes every delivery up to and
-- including through_sequence and suspends recipient resend until a later product
-- delivery (requested_by IS NOT NULL). Append-only; the ID is the product's
-- idempotency key, so a late retry never revokes a newer delivery.
CREATE TABLE IF NOT EXISTS staff_identity_invitation_revocations (
    id UUID PRIMARY KEY CHECK (substring(id::text, 15, 1) = '7'),
    command_id UUID NOT NULL REFERENCES staff_identity_setups(command_id) ON DELETE RESTRICT,
    through_sequence BIGINT NOT NULL CHECK (through_sequence >= 0),
    requested_by TEXT NOT NULL CHECK (requested_by ~ '^[A-Za-z0-9_-]{1,200}$'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS staff_identity_invitation_revocation_command_idx
    ON staff_identity_invitation_revocations(command_id, through_sequence DESC);
GRANT SELECT, INSERT ON staff_identity_invitation_revocations TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_invitation_revocations FROM onboarding;

-- Returning-account mailbox proof is never a signup or account-discovery capability.
CREATE TABLE IF NOT EXISTS password_recovery_delivery_ids (
    id UUID PRIMARY KEY CHECK (substring(id::text,15,1) = '7'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
GRANT SELECT, INSERT ON password_recovery_delivery_ids TO onboarding;
REVOKE UPDATE, DELETE, TRUNCATE ON password_recovery_delivery_ids FROM onboarding;

CREATE TABLE IF NOT EXISTS password_recovery_challenges (
    id UUID PRIMARY KEY REFERENCES password_recovery_delivery_ids(id) ON DELETE RESTRICT CHECK (substring(id::text,15,1) = '7'),
    tenant_id UUID NOT NULL CHECK (tenant_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    browser_hash BYTEA NOT NULL CHECK (octet_length(browser_hash) = 32),
    source_hash BYTEA NOT NULL CHECK (octet_length(source_hash) = 32),
    email TEXT NOT NULL CHECK (length(email) BETWEEN 3 AND 200 AND email = lower(email)),
    code_hash BYTEA NOT NULL CHECK (octet_length(code_hash) = 32),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 5),
    delivery_outcome TEXT NOT NULL DEFAULT 'reserved' CHECK (delivery_outcome IN ('reserved','accepted','unavailable')),
    verified_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at TIMESTAMPTZ NOT NULL,
    CHECK (expires_at > created_at AND expires_at <= created_at + INTERVAL '10 minutes'),
    CHECK (verified_at IS NULL OR (verified_at >= created_at AND verified_at < expires_at AND attempts > 0))
);
CREATE INDEX IF NOT EXISTS password_recovery_recipient_budget ON password_recovery_challenges(email,created_at);
CREATE INDEX IF NOT EXISTS password_recovery_source_budget ON password_recovery_challenges(source_hash,created_at);
CREATE INDEX IF NOT EXISTS password_recovery_expiry ON password_recovery_challenges(created_at);
CREATE INDEX IF NOT EXISTS password_recovery_browser_proof ON password_recovery_challenges(tenant_id,browser_hash,email,expires_at) WHERE verified_at IS NOT NULL;
-- helivanta#1939: a verified password_recovery discovery proof is adopted, once,
-- into one tenant-bound challenge. The copied proof is already verified, its mail
-- was accepted (verification proves it arrived) and no second code is sent.
ALTER TABLE password_recovery_challenges ADD COLUMN IF NOT EXISTS origin TEXT NOT NULL DEFAULT 'mail'
    CHECK (origin IN ('mail','discovery'));
ALTER TABLE password_recovery_challenges ADD COLUMN IF NOT EXISTS discovery_id UUID
    CHECK (discovery_id IS NULL OR substring(discovery_id::text,15,1) = '7');
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='password_recovery_challenges'::regclass AND conname='password_recovery_challenge_origin') THEN
        ALTER TABLE password_recovery_challenges ADD CONSTRAINT password_recovery_challenge_origin
            CHECK ((origin = 'mail' AND discovery_id IS NULL)
                OR (origin = 'discovery' AND discovery_id IS NOT NULL AND verified_at IS NOT NULL AND delivery_outcome = 'accepted'));
    END IF;
END $$;
-- One proof resets at most one account.
CREATE UNIQUE INDEX IF NOT EXISTS password_recovery_discovery_adoption ON password_recovery_challenges(discovery_id) WHERE discovery_id IS NOT NULL;

CREATE OR REPLACE FUNCTION guard_password_recovery_challenge() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF (NEW.id,NEW.tenant_id,NEW.browser_hash,NEW.source_hash,NEW.email,NEW.code_hash,NEW.created_at,NEW.expires_at,NEW.origin,NEW.discovery_id)
        IS DISTINCT FROM (OLD.id,OLD.tenant_id,OLD.browser_hash,OLD.source_hash,OLD.email,OLD.code_hash,OLD.created_at,OLD.expires_at,OLD.origin,OLD.discovery_id)
       OR NEW.updated_at < OLD.updated_at
       OR NEW.attempts < OLD.attempts OR NEW.attempts > OLD.attempts + 1
       OR (OLD.verified_at IS NOT NULL AND (NEW.verified_at IS DISTINCT FROM OLD.verified_at OR NEW.attempts <> OLD.attempts))
       OR (NEW.verified_at IS DISTINCT FROM OLD.verified_at AND NEW.attempts <> OLD.attempts + 1)
       OR (OLD.delivery_outcome <> 'reserved' AND NEW.delivery_outcome <> OLD.delivery_outcome) THEN
        RAISE EXCEPTION 'password recovery challenge transition refused' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='password_recovery_challenges'::regclass AND tgname='password_recovery_challenge_guard') THEN
        CREATE TRIGGER password_recovery_challenge_guard BEFORE UPDATE ON password_recovery_challenges
            FOR EACH ROW EXECUTE FUNCTION guard_password_recovery_challenge();
    END IF;
END $$;
GRANT SELECT, INSERT, DELETE ON password_recovery_challenges TO onboarding;
GRANT UPDATE (attempts, verified_at, delivery_outcome, updated_at) ON password_recovery_challenges TO onboarding;
REVOKE TRUNCATE ON password_recovery_challenges FROM onboarding;

CREATE TABLE IF NOT EXISTS password_recovery_commands (
    id UUID PRIMARY KEY CHECK (substring(id::text,15,1) = '7'),
    challenge_id UUID NOT NULL REFERENCES password_recovery_delivery_ids(id) ON DELETE RESTRICT,
    tenant_id UUID NOT NULL CHECK (tenant_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    subject TEXT NOT NULL CHECK (subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    baseline_changed_at TIMESTAMPTZ,
    state TEXT NOT NULL DEFAULT 'prepared' CHECK (state IN ('prepared','processing','applied','completed','refused','unconfirmed','cancelled')),
    native_sequence TEXT,
    native_changed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CHECK (baseline_changed_at IS NULL OR baseline_changed_at > '1970-01-01'::timestamptz),
    CHECK ((state IN ('applied','completed') AND native_sequence IS NOT NULL AND native_sequence ~ '^[1-9][0-9]{0,19}$' AND native_sequence::numeric <= 18446744073709551615 AND native_changed_at IS NOT NULL AND native_changed_at > '1970-01-01'::timestamptz AND (baseline_changed_at IS NULL OR native_changed_at > baseline_changed_at))
        OR (state NOT IN ('applied','completed') AND native_sequence IS NULL AND native_changed_at IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS password_recovery_account_fence ON password_recovery_commands(tenant_id,subject) WHERE state IN ('prepared','processing','applied','unconfirmed');
CREATE INDEX IF NOT EXISTS password_recovery_command_attempts ON password_recovery_commands(challenge_id,created_at);
CREATE INDEX IF NOT EXISTS password_recovery_command_cutoff ON password_recovery_commands(tenant_id,subject,native_changed_at) WHERE state='completed';

CREATE OR REPLACE FUNCTION guard_password_recovery_command() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF (NEW.id,NEW.challenge_id,NEW.tenant_id,NEW.subject,NEW.baseline_changed_at,NEW.created_at)
        IS DISTINCT FROM (OLD.id,OLD.challenge_id,OLD.tenant_id,OLD.subject,OLD.baseline_changed_at,OLD.created_at)
       OR NEW.updated_at < OLD.updated_at
       OR NOT ((OLD.state='prepared' AND NEW.state IN ('processing','cancelled'))
           OR (OLD.state='processing' AND NEW.state IN ('applied','refused','unconfirmed'))
           OR (OLD.state='applied' AND NEW.state='completed'))
       OR (OLD.state='applied' AND (NEW.native_sequence,NEW.native_changed_at) IS DISTINCT FROM (OLD.native_sequence,OLD.native_changed_at)) THEN
        RAISE EXCEPTION 'password recovery command transition refused' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='password_recovery_commands'::regclass AND tgname='password_recovery_command_guard') THEN
        CREATE TRIGGER password_recovery_command_guard BEFORE UPDATE ON password_recovery_commands
            FOR EACH ROW EXECUTE FUNCTION guard_password_recovery_command();
    END IF;
END $$;
GRANT SELECT, INSERT ON password_recovery_commands TO onboarding;
GRANT UPDATE (state,native_sequence,native_changed_at,updated_at) ON password_recovery_commands TO onboarding;
REVOKE DELETE, TRUNCATE ON password_recovery_commands FROM onboarding;

-- Staff authenticator recovery: immutable reviewed source, one native dispatch,
-- and an admission generation that survives enrollment. Native times remain
-- exact text because PostgreSQL timestamptz would truncate provider nanoseconds.
CREATE TABLE IF NOT EXISTS staff_mfa_recovery_commands (
    id UUID PRIMARY KEY CHECK (substring(id::text,15,1) = '7'),
    generation BIGINT GENERATED ALWAYS AS IDENTITY UNIQUE,
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE RESTRICT,
    product_key TEXT NOT NULL REFERENCES products(key) ON DELETE RESTRICT CHECK (product_key='helivanta'),
    machine_subject TEXT NOT NULL CHECK (machine_subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    actor_subject TEXT NOT NULL CHECK (actor_subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    target_subject TEXT NOT NULL CHECK (target_subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    provider_org_id TEXT NOT NULL CHECK (provider_org_id='helivanta-' || org_id::text),
    provider_project_id TEXT NOT NULL CHECK (provider_project_id ~ '^[A-Za-z0-9_-]{1,200}$'),
    employer_kind TEXT NOT NULL CHECK (employer_kind IN ('hospital','pharmacy','supplier')),
    employer_id UUID NOT NULL CHECK (employer_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    staff_id UUID NOT NULL CHECK (staff_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    staff_version BIGINT NOT NULL CHECK (staff_version BETWEEN 1 AND 9007199254740991),
    link_id UUID NOT NULL CHECK (substring(link_id::text,15,1) = '7'),
    link_version BIGINT NOT NULL CHECK (link_version BETWEEN 1 AND 9007199254740991),
    reason TEXT NOT NULL CHECK (char_length(reason) BETWEEN 1 AND 500 AND reason=btrim(reason) AND reason !~ '[[:cntrl:]]'),
    state TEXT NOT NULL DEFAULT 'prepared' CHECK (state IN ('prepared','processing','awaiting_enrollment','unconfirmed','cancelled','completed')),
    application_fence_id UUID,
    dispatched_at TIMESTAMPTZ,
    native_sequence TEXT,
    native_changed_at TEXT,
    enrollment_sequence TEXT,
    enrollment_verified_at TEXT,
    completed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CHECK (actor_subject <> target_subject),
    CHECK ((state IN ('prepared','cancelled') AND application_fence_id IS NULL AND dispatched_at IS NULL)
        OR (state NOT IN ('prepared','cancelled') AND application_fence_id IS NOT NULL AND application_fence_id = id AND dispatched_at IS NOT NULL)),
    CHECK ((state IN ('awaiting_enrollment','completed') AND native_sequence IS NOT NULL AND native_sequence ~ '^[1-9][0-9]{0,19}$'
            AND native_sequence::numeric <= 18446744073709551615 AND native_changed_at IS NOT NULL
            AND native_changed_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?Z$'
            AND native_changed_at::timestamptz > '1970-01-01'::timestamptz)
        OR (state NOT IN ('awaiting_enrollment','completed') AND native_sequence IS NULL AND native_changed_at IS NULL)),
    CHECK ((state='completed' AND enrollment_sequence IS NOT NULL AND enrollment_sequence ~ '^[1-9][0-9]{0,19}$'
            AND enrollment_sequence::numeric <= 18446744073709551615 AND enrollment_sequence::numeric > native_sequence::numeric
            AND enrollment_verified_at IS NOT NULL AND enrollment_verified_at ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?Z$'
            AND enrollment_verified_at::timestamptz >= native_changed_at::timestamptz AND completed_at IS NOT NULL)
        OR (state<>'completed' AND enrollment_sequence IS NULL AND enrollment_verified_at IS NULL AND completed_at IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS staff_mfa_recovery_account_fence ON staff_mfa_recovery_commands(org_id,target_subject)
    WHERE state IN ('prepared','processing','awaiting_enrollment','unconfirmed');
CREATE INDEX IF NOT EXISTS staff_mfa_recovery_latest_generation ON staff_mfa_recovery_commands(org_id,target_subject,generation DESC)
    WHERE state<>'cancelled';
CREATE UNIQUE INDEX IF NOT EXISTS staff_mfa_recovery_subject_fence ON staff_mfa_recovery_commands(target_subject)
    WHERE state IN ('prepared','processing','awaiting_enrollment','unconfirmed');
CREATE INDEX IF NOT EXISTS staff_mfa_recovery_subject_generation ON staff_mfa_recovery_commands(target_subject,generation DESC)
    WHERE state<>'cancelled';
CREATE INDEX IF NOT EXISTS staff_mfa_recovery_product_scope ON staff_mfa_recovery_commands(product_key,org_id);

CREATE OR REPLACE FUNCTION guard_staff_mfa_recovery_command() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF (NEW.id,NEW.generation,NEW.org_id,NEW.product_key,NEW.machine_subject,NEW.actor_subject,NEW.target_subject,
            NEW.provider_org_id,NEW.provider_project_id,NEW.employer_kind,NEW.employer_id,NEW.staff_id,NEW.staff_version,
            NEW.link_id,NEW.link_version,NEW.reason,NEW.created_at)
        IS DISTINCT FROM (OLD.id,OLD.generation,OLD.org_id,OLD.product_key,OLD.machine_subject,OLD.actor_subject,OLD.target_subject,
            OLD.provider_org_id,OLD.provider_project_id,OLD.employer_kind,OLD.employer_id,OLD.staff_id,OLD.staff_version,
            OLD.link_id,OLD.link_version,OLD.reason,OLD.created_at)
       OR NEW.updated_at < OLD.updated_at
       OR NOT ((OLD.state='prepared' AND NEW.state IN ('processing','cancelled'))
           OR (OLD.state='processing' AND NEW.state IN ('awaiting_enrollment','unconfirmed'))
           OR (OLD.state='awaiting_enrollment' AND NEW.state='completed'))
       OR (OLD.state IN ('processing','awaiting_enrollment') AND
           (NEW.application_fence_id,NEW.dispatched_at) IS DISTINCT FROM (OLD.application_fence_id,OLD.dispatched_at))
       OR (OLD.state='awaiting_enrollment' AND
           (NEW.native_sequence,NEW.native_changed_at) IS DISTINCT FROM (OLD.native_sequence,OLD.native_changed_at)) THEN
        RAISE EXCEPTION 'staff MFA recovery command transition refused' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='staff_mfa_recovery_commands'::regclass AND tgname='staff_mfa_recovery_command_guard') THEN
        CREATE TRIGGER staff_mfa_recovery_command_guard BEFORE UPDATE ON staff_mfa_recovery_commands
            FOR EACH ROW EXECUTE FUNCTION guard_staff_mfa_recovery_command();
    END IF;
END $$;
GRANT SELECT ON staff_mfa_recovery_commands TO onboarding;
GRANT INSERT (id,org_id,product_key,machine_subject,actor_subject,target_subject,provider_org_id,provider_project_id,
    employer_kind,employer_id,staff_id,staff_version,link_id,link_version,reason,state) ON staff_mfa_recovery_commands TO onboarding;
GRANT UPDATE (state,application_fence_id,dispatched_at,native_sequence,native_changed_at,enrollment_sequence,enrollment_verified_at,completed_at,updated_at)
    ON staff_mfa_recovery_commands TO onboarding;
GRANT USAGE ON SEQUENCE staff_mfa_recovery_commands_generation_seq TO onboarding;
REVOKE DELETE, TRUNCATE ON staff_mfa_recovery_commands FROM onboarding;

-- Administrator unlock of a locked Helivanta staff account (helivanta#855). The
-- reason is retained here and never in audit detail or logs. A row is written
-- once the owner has read the account; processing/unavailable rows may have sent the
-- native unlock, so they are retried under the same id and never reset.
CREATE TABLE IF NOT EXISTS staff_account_unlock_commands (
    id UUID PRIMARY KEY CHECK (substring(id::text,15,1) = '7'),
    org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE RESTRICT,
    product_key TEXT NOT NULL REFERENCES products(key) ON DELETE RESTRICT CHECK (product_key='helivanta'),
    machine_subject TEXT NOT NULL CHECK (machine_subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    actor_subject TEXT NOT NULL CHECK (actor_subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    target_subject TEXT NOT NULL CHECK (target_subject ~ '^[A-Za-z0-9_-]{1,200}$'),
    provider_org_id TEXT NOT NULL CHECK (provider_org_id='helivanta-' || org_id::text),
    provider_project_id TEXT NOT NULL CHECK (provider_project_id ~ '^[A-Za-z0-9_-]{1,200}$'),
    staff_id UUID NOT NULL CHECK (staff_id <> '00000000-0000-0000-0000-000000000000'::uuid),
    staff_version BIGINT NOT NULL CHECK (staff_version BETWEEN 1 AND 9007199254740991),
    reason TEXT NOT NULL CHECK (char_length(reason) BETWEEN 1 AND 500 AND reason=btrim(reason) AND reason !~ '[[:cntrl:]]'),
    state TEXT NOT NULL DEFAULT 'processing' CHECK (state IN ('processing','unavailable','completed','not_locked','rejected')),
    native_sequence TEXT,
    -- Committed immediately before the native unlock request: without it,
    -- nothing was sent and a later active readback is not this command's unlock.
    native_unlock_sent_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CHECK (actor_subject <> target_subject),
    CHECK (state<>'completed' OR native_unlock_sent_at IS NOT NULL),
    CHECK ((state='completed' AND native_sequence IS NOT NULL AND native_sequence ~ '^[1-9][0-9]{0,19}$'
            AND native_sequence::numeric <= 18446744073709551615)
        OR (state<>'completed' AND native_sequence IS NULL))
);
CREATE INDEX IF NOT EXISTS staff_account_unlock_org ON staff_account_unlock_commands(org_id,target_subject);

CREATE OR REPLACE FUNCTION guard_staff_account_unlock_command() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF (NEW.id,NEW.org_id,NEW.product_key,NEW.machine_subject,NEW.actor_subject,NEW.target_subject,NEW.provider_org_id,
            NEW.provider_project_id,NEW.staff_id,NEW.staff_version,NEW.reason,NEW.created_at)
        IS DISTINCT FROM (OLD.id,OLD.org_id,OLD.product_key,OLD.machine_subject,OLD.actor_subject,OLD.target_subject,OLD.provider_org_id,
            OLD.provider_project_id,OLD.staff_id,OLD.staff_version,OLD.reason,OLD.created_at)
       OR NEW.updated_at < OLD.updated_at
       OR NOT ((OLD.state='processing' AND NEW.state IN ('processing','unavailable','completed','not_locked','rejected'))
           OR (OLD.state='unavailable' AND NEW.state='processing'))
       OR (NEW.native_unlock_sent_at IS DISTINCT FROM OLD.native_unlock_sent_at
           AND NOT (OLD.native_unlock_sent_at IS NULL AND OLD.state='processing' AND NEW.state='processing')) THEN
        RAISE EXCEPTION 'staff account unlock command transition refused' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='staff_account_unlock_commands'::regclass AND tgname='staff_account_unlock_command_guard') THEN
        CREATE TRIGGER staff_account_unlock_command_guard BEFORE UPDATE ON staff_account_unlock_commands
            FOR EACH ROW EXECUTE FUNCTION guard_staff_account_unlock_command();
    END IF;
END $$;
GRANT SELECT ON staff_account_unlock_commands TO onboarding;
GRANT INSERT (id,org_id,product_key,machine_subject,actor_subject,target_subject,provider_org_id,provider_project_id,
    staff_id,staff_version,reason,state) ON staff_account_unlock_commands TO onboarding;
GRANT UPDATE (state,native_sequence,native_unlock_sent_at,updated_at) ON staff_account_unlock_commands TO onboarding;
REVOKE DELETE, TRUNCATE ON staff_account_unlock_commands FROM onboarding;
