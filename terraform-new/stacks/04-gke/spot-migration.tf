locals {
  managed_worker_pools = google_container_node_pool.pools
}

moved {
  from = google_container_node_pool.optimized_spot
  to   = google_container_node_pool.pools["optimized-spot"]
}

removed {
  from = google_container_node_pool.general
  lifecycle {
    destroy = true
  }
}

removed {
  from = google_container_node_pool.gpu_l4_spot
  lifecycle {
    destroy = true
  }
}

removed {
  from = google_container_node_pool.sandbox_gvisor
  lifecycle {
    destroy = true
  }
}
