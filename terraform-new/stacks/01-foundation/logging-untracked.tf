# These two are in this stack's state but in no configuration on main, so
# every plan proposes destroying them (seen on #1771, 2026-12-04):
#
# - disable-optional-cloud-logging: a project exclusion with filter
#   `logName:*`, the deliberate switch that keeps optional log ingestion off.
#   Destroying it would turn full Cloud Logging ingestion (and its bill) back on.
# - _Default sink: Google-managed; its filter keeps audit logs out of the
#   _Default bucket.
#
# `removed` with destroy = false drops them from state and leaves both exactly
# as they are in GCP. Manage them from configuration again by adding an
# `import` block, not by deleting this file.

removed {
  from = google_logging_project_exclusion.disable_optional_logging
  lifecycle {
    destroy = false
  }
}

removed {
  from = google_logging_project_sink.default
  lifecycle {
    destroy = false
  }
}
