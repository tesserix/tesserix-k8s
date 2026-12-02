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
}

run "add_spot_capacity_without_replacing_serving_pools" {
  command = plan

  assert {
    condition = (
      google_container_node_pool.optimized_spot.node_config[0].spot &&
      google_container_node_pool.optimized_spot.autoscaling[0].total_min_node_count == 3 &&
      google_container_node_pool.optimized_spot.autoscaling[0].total_max_node_count == 6 &&
      google_container_node_pool.optimized_spot.node_config[0].labels["workload"] == "infrastructure"
    )
    error_message = "Spot migration capacity must support existing workloads with regional 3–6 limits."
  }

  assert {
    condition     = alltrue([for c in local.e2_commitments : !c.auto_renew])
    error_message = "Terraform must not re-enable CUD renewals while cancellation is under review."
  }
}
