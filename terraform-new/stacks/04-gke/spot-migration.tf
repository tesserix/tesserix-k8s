locals {
  managed_worker_pools = merge(google_container_node_pool.pools, {
    optimized-spot = google_container_node_pool.optimized_spot
  })
}

resource "google_container_node_pool" "optimized_spot" {
  name               = "optimized-spot"
  project            = var.project_id
  location           = var.region
  cluster            = google_container_cluster.primary.name
  node_locations     = ["${var.region}-a", "${var.region}-b", "${var.region}-c"]
  initial_node_count = 1
  max_pods_per_node  = 110

  autoscaling {
    total_min_node_count = 3
    total_max_node_count = 6
    location_policy      = "BALANCED"
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  upgrade_settings {
    max_surge       = 0
    max_unavailable = 1
  }

  node_config {
    machine_type      = "e2-standard-8"
    disk_size_gb      = 80
    disk_type         = "pd-standard"
    image_type        = "COS_CONTAINERD"
    spot              = true
    service_account   = var.node_service_account
    oauth_scopes      = var.node_oauth_scopes
    boot_disk_kms_key = var.boot_disk_kms_key
    labels = merge(var.node_labels, {
      workload     = "infrastructure"
      optimized    = "true"
      provisioning = "spot"
    })
    tags = ["prod", "tesseract", "optimized", "spot"]

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [initial_node_count, version]
  }
}
