# Keep this stack's reviewed version independent of shared application inputs.
control_plane_version = "1.37.2-gke.1042000"

# Replace a worker before adding its replacement to stay within six nodes.
node_pool_upgrade_settings_overrides = {
  optimized-spot = { max_surge = 0, max_unavailable = 1 }
}
