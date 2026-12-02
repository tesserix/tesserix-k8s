mock_provider "google" {}
mock_provider "google-beta" {}
override_data {
  target = data.terraform_remote_state.foundation
  values = { outputs = {} }
}
run "retired_prefixes_expire_without_weakening_other_backups" {
  command = plan
  variables {
    project_id         = "synthetic-project"
    create_kms_keyring = false
    enable_cmek        = false
    secrets            = []
    buckets = [
      { name = "tesseract-prod-backups-in", lifecycle_rules = [{ action = { type = "Delete" }, condition = { age = 37 } }] },
      { name = "synthetic-other-backups", storage_class = "ARCHIVE", lifecycle_rules = [{ action = { type = "Delete" }, condition = { age = 90 } }] }
    ]
  }
  assert {
    condition     = google_storage_bucket.buckets["tesseract-prod-backups-in"].retention_policy[0].retention_period == 2592000
    error_message = "Keep the shared bucket's existing 30-day retention floor."
  }
  assert {
    condition     = length([for r in google_storage_bucket.buckets["tesseract-prod-backups-in"].lifecycle_rule : r if one(r.action).type == "Delete" && one(r.condition).age == 0 && toset(one(r.condition).matches_prefix) == toset(["devai-postgres/", "planning-poker-postgres/", "stockpilot-postgres/", "dwellm8-postgres/", "dwellm8-temporal-postgres/"])]) == 1
    error_message = "Delete exactly the retired backup prefixes as soon as existing retention permits."
  }
  assert {
    condition     = google_storage_bucket.buckets["synthetic-other-backups"].storage_class == "ARCHIVE" && length(google_storage_bucket.buckets["synthetic-other-backups"].lifecycle_rule) == 1 && one(google_storage_bucket.buckets["synthetic-other-backups"].lifecycle_rule[0].condition).age == 90 && length(google_storage_bucket.buckets["synthetic-other-backups"].retention_policy) == 0
    error_message = "Unrelated backup buckets must retain their existing policies."
  }
}
