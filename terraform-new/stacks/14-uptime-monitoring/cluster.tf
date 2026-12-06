# =============================================================================
# Cluster health alerts
# =============================================================================
# Prometheus and Alertmanager are parked (docs/monitoring-cost-park-2026-10-04.md),
# so its rules evaluate nothing. In Dec 2026 two OpenBao audit volumes sat at
# 100% full and nothing said so. These read the free GKE system metrics that
# 04-gke always enables, and post to the same Slack channel as the uptime checks.

locals {
  cluster_filter = "resource.label.cluster_name=\"${var.cluster_name}\""
}

resource "google_monitoring_alert_policy" "volume_filling" {
  project      = var.project_id
  display_name = "Pod volume over 85% full"
  combiner     = "OR"

  conditions {
    display_name = "volume utilization > 85% for 10 minutes"
    condition_threshold {
      filter = join(" AND ", [
        "metric.type=\"kubernetes.io/pod/volume/utilization\"",
        "resource.type=\"k8s_pod\"",
        local.cluster_filter,
      ])
      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_MAX"
      }
      comparison      = "COMPARISON_GT"
      threshold_value = 0.85
      duration        = "600s"
      trigger {
        count = 1
      }
    }
  }

  notification_channels = var.alert_notification_channels
  alert_strategy {
    auto_close = "86400s"
  }
  documentation {
    subject   = "A pod volume in ${var.cluster_name} is over 85% full"
    content   = <<-EOT
      The incident names the namespace, pod and volume. A full volume makes
      databases refuse writes and made OpenBao fail every request in Dec 2026.

        kubectl exec -n <ns> <pod> -- df -h
        kubectl get pvc -n <ns>

      Grow the claim (storage classes allow expansion) or remove what is
      filling it. Do not delete the PVC.
    EOT
    mime_type = "text/markdown"
  }
  user_labels = local.common_labels
}

resource "google_monitoring_alert_policy" "container_restarting" {
  project      = var.project_id
  display_name = "Container restarting repeatedly"
  combiner     = "OR"

  conditions {
    display_name = "more than 3 restarts in 30 minutes"
    condition_threshold {
      filter = join(" AND ", [
        "metric.type=\"kubernetes.io/container/restart_count\"",
        "resource.type=\"k8s_container\"",
        local.cluster_filter,
      ])
      # restart_count is cumulative; DELTA gives restarts within the window.
      aggregations {
        alignment_period   = "1800s"
        per_series_aligner = "ALIGN_DELTA"
      }
      comparison      = "COMPARISON_GT"
      threshold_value = 3
      duration        = "0s"
      trigger {
        count = 1
      }
    }
  }

  notification_channels = var.alert_notification_channels
  alert_strategy {
    auto_close = "3600s"
  }
  documentation {
    subject   = "A container in ${var.cluster_name} is crash-looping"
    content   = <<-EOT
      The incident names the namespace, pod and container.

        kubectl describe pod -n <ns> <pod>
        kubectl logs -n <ns> <pod> -c <container> --previous

      Spot reclaims recreate pods rather than restart containers, so they do
      not trigger this.
    EOT
    mime_type = "text/markdown"
  }
  user_labels = local.common_labels
}

resource "google_monitoring_alert_policy" "nodes_missing" {
  project      = var.project_id
  display_name = "GKE cluster below 3 nodes"
  combiner     = "OR"

  # The pool runs one Spot node per zone. A reclaim is normally replaced
  # within minutes, so only a 15-minute shortfall alerts.
  conditions {
    display_name = "fewer than 3 nodes reporting for 15 minutes"
    condition_threshold {
      filter = join(" AND ", [
        "metric.type=\"kubernetes.io/node/cpu/allocatable_utilization\"",
        "resource.type=\"k8s_node\"",
        local.cluster_filter,
      ])
      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_MEAN"
        cross_series_reducer = "REDUCE_COUNT"
        group_by_fields      = ["resource.label.cluster_name"]
      }
      comparison      = "COMPARISON_LT"
      threshold_value = 3
      duration        = "900s"
      trigger {
        count = 1
      }
    }
  }

  # The count above cannot drop below 1: with no nodes, or with system
  # metrics switched off, there is no series at all.
  conditions {
    display_name = "no node metrics for 15 minutes"
    condition_absent {
      filter = join(" AND ", [
        "metric.type=\"kubernetes.io/node/cpu/allocatable_utilization\"",
        "resource.type=\"k8s_node\"",
        local.cluster_filter,
      ])
      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_MEAN"
        cross_series_reducer = "REDUCE_COUNT"
        group_by_fields      = ["resource.label.cluster_name"]
      }
      duration = "900s"
      trigger {
        count = 1
      }
    }
  }

  notification_channels = var.alert_notification_channels
  alert_strategy {
    auto_close = "3600s"
  }
  documentation {
    subject   = "${var.cluster_name} has fewer than 3 nodes"
    content   = <<-EOT
        kubectl get nodes
        kubectl get pods -A --field-selector=status.phase=Pending

      Check the node pool's autoscaler events and Spot capacity in the zone.
      Zonal disks pin their pods to a zone, so a missing zone leaves those
      pods Pending until a node returns there.
    EOT
    mime_type = "text/markdown"
  }
  user_labels = local.common_labels
}
