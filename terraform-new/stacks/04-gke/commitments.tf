# Billing case 78249864 owns cancellation. Keep inventory without provisioning contracts.
locals {
  e2_commitments = {
    "commitment-20260925-133025" = { auto_renew = false, resources = { VCPU = 18 } }
    "commitment-20260925-133159" = { auto_renew = false, resources = { VCPU = 8, MEMORY = 65536 } }
    "e2-cud-asia-south1"         = { auto_renew = false, resources = { VCPU = 30, MEMORY = 122880 } }
    "e2-ram-gap-40g-20261024"    = { auto_renew = false, resources = { MEMORY = 40960 } }
  }
}

removed {
  from = google_compute_region_commitment.e2
  lifecycle {
    destroy = false
  }
}
