import pathlib
import unittest

SCHEMA = pathlib.Path(__file__).resolve().parents[1] / 'charts/apps/db-schema-bootstrap/schemas/global/global/onboarding_db.sql'


class StaffInvitationRevocationSchema(unittest.TestCase):
    def test_product_deliveries_record_an_immutable_requester(self):
        text = SCHEMA.read_text()
        self.assertIn("ALTER TABLE staff_identity_invitation_attempts ADD COLUMN IF NOT EXISTS requested_by TEXT", text)
        self.assertIn("CHECK (requested_by ~ '^[A-Za-z0-9_-]{1,200}$')", text)
        grant = 'GRANT UPDATE (accepted_at, provider_id, consumed_at, proof_attempts, proof_uncertain) ON staff_identity_invitation_attempts TO onboarding;'
        self.assertIn(grant, text)
        # The requester is never in the attempts UPDATE grant.
        for line in text.splitlines():
            if line.startswith('GRANT UPDATE') and 'staff_identity_invitation_attempts' in line:
                self.assertNotIn('requested_by', line)

    def test_revocations_are_append_only_and_bound_to_one_setup(self):
        text = SCHEMA.read_text()
        start = text.index('CREATE TABLE IF NOT EXISTS staff_identity_invitation_revocations (')
        table = text[start:text.index('\n);', start)]
        for clause in ["id UUID PRIMARY KEY CHECK (substring(id::text, 15, 1) = '7')",
                       'command_id UUID NOT NULL REFERENCES staff_identity_setups(command_id) ON DELETE RESTRICT',
                       'through_sequence BIGINT NOT NULL CHECK (through_sequence >= 0)',
                       "requested_by TEXT NOT NULL CHECK (requested_by ~ '^[A-Za-z0-9_-]{1,200}$')"]:
            self.assertIn(clause, table)
        self.assertIn('ON staff_identity_invitation_revocations(command_id, through_sequence DESC)', text)
        self.assertIn('GRANT SELECT, INSERT ON staff_identity_invitation_revocations TO onboarding;', text)
        self.assertIn('REVOKE UPDATE, DELETE, TRUNCATE ON staff_identity_invitation_revocations FROM onboarding;', text)
        # The referenced setup table and the altered attempts table exist first on a fresh install.
        self.assertLess(text.index('CREATE TABLE IF NOT EXISTS staff_identity_setups ('), start)
        self.assertLess(text.index('CREATE TABLE IF NOT EXISTS staff_identity_invitation_attempts ('),
                        text.index('ADD COLUMN IF NOT EXISTS requested_by'))


if __name__ == '__main__':
    unittest.main()
