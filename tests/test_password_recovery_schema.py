import pathlib
import unittest

SCHEMA = pathlib.Path(__file__).resolve().parents[1] / 'charts/apps/db-schema-bootstrap/schemas/global/global/onboarding_db.sql'

class PasswordRecoverySchema(unittest.TestCase):
    def test_dedicated_tenant_and_browser_bound_mailbox_proof(self):
        text = SCHEMA.read_text()
        start = text.index('CREATE TABLE IF NOT EXISTS password_recovery_challenges (')
        table = text[start:text.index('\n);', start)]
        for clause in ['tenant_id UUID NOT NULL', 'octet_length(browser_hash) = 32', 'octet_length(source_hash) = 32', 'octet_length(code_hash) = 32', 'attempts BETWEEN 0 AND 5', "INTERVAL '10 minutes'", "delivery_outcome IN ('reserved','accepted','unavailable')"]:
            self.assertIn(clause, table)
        for secret in ['password TEXT', 'native_code', 'session_token']:
            self.assertNotIn(secret, table)
        for index in ['password_recovery_recipient_budget', 'password_recovery_source_budget', 'password_recovery_expiry', 'password_recovery_browser_proof']:
            self.assertIn(index, text)
        self.assertIn('guard_password_recovery_challenge', text)
        self.assertIn('GRANT UPDATE (attempts, verified_at, delivery_outcome, updated_at) ON password_recovery_challenges TO onboarding', text)
        self.assertNotIn('customer_signups, account_discovery_challenges, password_recovery_challenges', text)

    def test_cleanup_retains_non_reusable_command_tombstones(self):
        text = SCHEMA.read_text()
        self.assertIn('CREATE TABLE IF NOT EXISTS password_recovery_delivery_ids', text)
        self.assertIn('REFERENCES password_recovery_delivery_ids(id) ON DELETE RESTRICT', text)
        self.assertIn('REVOKE UPDATE, DELETE, TRUNCATE ON password_recovery_delivery_ids FROM onboarding', text)

    def test_native_commands_have_immutable_scope_and_an_uncertainty_fence(self):
        text = SCHEMA.read_text()
        start = text.find('CREATE TABLE IF NOT EXISTS password_recovery_commands (')
        self.assertGreaterEqual(start, 0)
        table = text[start:text.index('\n);', start)]
        for clause in ['challenge_id UUID NOT NULL', 'tenant_id UUID NOT NULL', 'subject TEXT NOT NULL', 'native_changed_at TIMESTAMPTZ', "'prepared','processing','applied','completed','refused','unconfirmed','cancelled'", 'password_recovery_delivery_ids(id) ON DELETE RESTRICT']:
            self.assertIn(clause, table)
        self.assertIn('password_recovery_account_fence', text)
        self.assertIn("WHERE state IN ('prepared','processing','applied','unconfirmed')", text)
        self.assertIn('guard_password_recovery_command', text)
        self.assertIn('REVOKE DELETE, TRUNCATE ON password_recovery_commands FROM onboarding', text)

    def test_preparation_and_cancellation_fence_late_password_requests(self):
        text = SCHEMA.read_text()
        self.assertIn("DEFAULT 'prepared'", text)
        self.assertIn("WHERE state IN ('prepared','processing','applied','unconfirmed')", text)
        self.assertIn("OLD.state='prepared' AND NEW.state IN ('processing','cancelled')", text)
        self.assertIn("'prepared','processing','applied','completed','refused','unconfirmed','cancelled'", text)

    def test_discovery_adoption_is_one_use_and_immutable(self):
        text = SCHEMA.read_text()
        self.assertIn("ADD COLUMN IF NOT EXISTS purpose TEXT NOT NULL DEFAULT 'accounts'", text)
        self.assertIn("CHECK (purpose IN ('accounts','password_recovery'))", text)
        self.assertIn("ADD COLUMN IF NOT EXISTS origin TEXT NOT NULL DEFAULT 'mail'", text)
        self.assertIn("origin = 'discovery' AND discovery_id IS NOT NULL AND verified_at IS NOT NULL AND delivery_outcome = 'accepted'", text)
        self.assertIn('CREATE UNIQUE INDEX IF NOT EXISTS password_recovery_discovery_adoption ON password_recovery_challenges(discovery_id)', text)
        guard = text[text.index('CREATE OR REPLACE FUNCTION guard_password_recovery_challenge()'):]
        guard = guard[:guard.index('END $$;')]
        self.assertIn('NEW.origin,NEW.discovery_id', guard)
        self.assertIn('OLD.origin,OLD.discovery_id', guard)
        # Columns exist before the guard trigger is attached on a fresh install.
        self.assertLess(text.index('ADD COLUMN IF NOT EXISTS discovery_id'), text.index('CREATE TRIGGER password_recovery_challenge_guard'))
