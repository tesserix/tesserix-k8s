import pathlib
import unittest

SCHEMA = pathlib.Path(__file__).resolve().parents[1] / "charts/apps/db-schema-bootstrap/schemas/global/global/onboarding_db.sql"


class StaffAccountUnlockSchema(unittest.TestCase):
    def table(self):
        text = SCHEMA.read_text()
        start = text.find("CREATE TABLE IF NOT EXISTS staff_account_unlock_commands (")
        self.assertGreaterEqual(start, 0)
        return text, text[start:text.index("\n);", start)]

    def test_unlock_retains_reason_and_bounded_native_evidence(self):
        _, table = self.table()
        for clause in [
            "org_id UUID NOT NULL REFERENCES organizations(id) ON DELETE RESTRICT",
            "staff_version BIGINT NOT NULL", "actor_subject <> target_subject",
            "char_length(reason) BETWEEN 1 AND 500",
            "'processing','unavailable','completed','not_locked','rejected'",
            "state='completed' AND native_sequence IS NOT NULL",
            "native_unlock_sent_at TIMESTAMPTZ",
            "CHECK (state<>'completed' OR native_unlock_sent_at IS NOT NULL)",
        ]:
            self.assertIn(clause, table)
        for secret in ["password", "totp", "session", "expires_at"]:
            self.assertNotIn(secret, table)

    def test_decided_unlocks_are_final_and_never_deleted(self):
        text, _ = self.table()
        self.assertIn("guard_staff_account_unlock_command", text)
        self.assertIn("OLD.state='processing' AND NEW.state IN ('processing','unavailable','completed','not_locked','rejected')", text)
        self.assertIn("OLD.state='unavailable' AND NEW.state='processing'", text)
        self.assertIn("REVOKE DELETE, TRUNCATE ON staff_account_unlock_commands FROM onboarding", text)
        self.assertIn("GRANT UPDATE (state,native_sequence,native_unlock_sent_at,updated_at) ON staff_account_unlock_commands TO onboarding", text)
        self.assertNotIn("native_unlock_sent_at) ON staff_account_unlock_commands TO onboarding;\nGRANT INSERT", text)

    def test_sent_marker_is_set_once_while_processing(self):
        text, _ = self.table()
        self.assertIn("NEW.native_unlock_sent_at IS DISTINCT FROM OLD.native_unlock_sent_at", text)
        self.assertIn("AND NOT (OLD.native_unlock_sent_at IS NULL AND OLD.state='processing' AND NEW.state='processing')", text)
        insert = text[text.index("GRANT INSERT (id,org_id,product_key,machine_subject,actor_subject,target_subject,provider_org_id,provider_project_id,\n    staff_id"):]
        self.assertNotIn("native_unlock_sent_at", insert[:insert.index(";")])


if __name__ == "__main__":
    unittest.main()
