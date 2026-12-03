mock_provider "google" {}
mock_provider "google-beta" {}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      vpc_name               = "test-vpc"
      subnet_name            = "test-subnet"
      pods_ip_range_name     = "pods"
      services_ip_range_name = "services"
    }
  }
}

variables {
  project_id            = "test-project"
  region                = "asia-south1"
  control_plane_version = "1.37.2-gke.1042000"
  node_pools            = [{ name = "optimized-spot", machine_type = "e2-standard-8", spot = true, min_count = null, max_count = null, total_min_count = 3, total_max_count = 6, labels = { workload = "infrastructure" } }]
}

run "single_spot_pool_after_retirement" {
  command = plan

  assert {
    condition = (
      length(google_container_node_pool.pools) == 1 &&
      google_container_node_pool.pools["optimized-spot"].node_config[0].spot &&
      google_container_node_pool.pools["optimized-spot"].autoscaling[0].total_min_node_count == 3 &&
      google_container_node_pool.pools["optimized-spot"].autoscaling[0].total_max_node_count == 6 &&
      google_container_node_pool.pools["optimized-spot"].node_config[0].labels["workload"] == "infrastructure"
    )
    error_message = "Spot migration capacity must support existing workloads with regional 3–6 limits."
  }

  assert {
    condition     = alltrue([for c in local.e2_commitments : !c.auto_renew])
    error_message = "Terraform must not re-enable CUD renewals while cancellation is under review."
  }
}
