# Retired Helivanta resources are intentionally absent. Preserve the shared
# project-wide storage audit setting; deleting it would affect other products.
resource "google_project_iam_audit_config" "helivanta_storage" {
  project = var.project_id
  service = "storage.googleapis.com"
  audit_log_config {
    log_type         = "DATA_READ"
    exempted_members = []
  }
  audit_log_config {
    log_type         = "DATA_WRITE"
    exempted_members = []
  }
}
