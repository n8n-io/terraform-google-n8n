# Plan-time tests for gke_release_channel validation and the GKE
# maintenance_policy inputs (gke_maintenance_recurring_window,
# gke_maintenance_exclusions). See tests/defaults.tftest.hcl for the shared
# mock-provider setup notes.

mock_provider "google" {
  mock_data "google_container_cluster" {
    defaults = {
      endpoint        = "10.0.0.2"
      networking_mode = "VPC_NATIVE"
      master_auth = [{
        client_certificate        = ""
        client_certificate_config = []
        client_key                = ""
        cluster_ca_certificate    = "ZmFrZS1jYQ=="
      }]
      workload_identity_config = [{ workload_pool = "test-project.svc.id.goog" }]
    }
  }
}
mock_provider "google-beta" {}
mock_provider "kubernetes" {}
mock_provider "kubectl" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "time" {}

variables {
  project_id           = "test-project"
  gcp_region           = "us-east4"
  friendly_name_prefix = "test"
  n8n_fqdn             = "n8n.test.example.com"
  n8n_license_key      = "test-license-key-not-real"
}

# ── Unset maintenance inputs render no maintenance_policy block ─────────────

run "unset_maintenance_inputs_render_no_block" {
  command = plan

  assert {
    condition     = length(google_container_cluster.n8n[0].maintenance_policy) == 0
    error_message = "with both maintenance inputs at their defaults, no maintenance_policy block should render"
  }
}

# ── Recurring window renders ────────────────────────────────────────────────

run "recurring_window_renders" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
  }

  assert {
    condition     = length(google_container_cluster.n8n[0].maintenance_policy) == 1
    error_message = "a recurring window should render a maintenance_policy block"
  }

  assert {
    condition     = google_container_cluster.n8n[0].maintenance_policy[0].recurring_window[0].recurrence == "FREQ=WEEKLY;BYDAY=SA"
    error_message = "recurring_window.recurrence should pass through"
  }

  assert {
    condition     = length(google_container_cluster.n8n[0].maintenance_policy[0].maintenance_exclusion) == 0
    error_message = "no exclusions were set, so maintenance_exclusion should be empty"
  }
}

# ── Exclusion renders with scope ────────────────────────────────────────────

run "exclusion_renders_with_scope" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    gke_maintenance_exclusions = [
      {
        name       = "freeze"
        start_time = "2026-12-20T00:00:00Z"
        end_time   = "2027-01-05T00:00:00Z"
        scope      = "NO_MINOR_OR_NODE_UPGRADES"
      },
    ]
  }

  assert {
    condition     = length(google_container_cluster.n8n[0].maintenance_policy) == 1
    error_message = "an exclusion should render a maintenance_policy block"
  }

  assert {
    condition = anytrue([
      for e in google_container_cluster.n8n[0].maintenance_policy[0].maintenance_exclusion :
      e.exclusion_name == "freeze" && e.exclusion_options[0].scope == "NO_MINOR_OR_NODE_UPGRADES"
    ])
    error_message = "the exclusion's name and scope should pass through"
  }
}

# ── Invalid scope is rejected ────────────────────────────────────────────────

run "invalid_exclusion_scope_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    gke_maintenance_exclusions = [
      {
        name       = "bad"
        start_time = "2026-12-20T00:00:00Z"
        end_time   = "2027-01-05T00:00:00Z"
        scope      = "NO_UPGRADES_TYPO"
      },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

# ── Exclusion without a recurring window is rejected ────────────────────────

run "exclusion_without_window_rejected" {
  command = plan

  variables {
    gke_maintenance_exclusions = [
      {
        name       = "freeze"
        start_time = "2026-12-20T00:00:00Z"
        end_time   = "2027-01-05T00:00:00Z"
        scope      = "NO_UPGRADES"
      },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

# ── Malformed recurring_window timestamps are rejected ──────────────────────

run "recurring_window_bad_start_time_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "not-a-timestamp"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
  }

  expect_failures = [
    var.gke_maintenance_recurring_window,
  ]
}

run "recurring_window_bad_end_time_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "not-a-timestamp"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
  }

  expect_failures = [
    var.gke_maintenance_recurring_window,
  ]
}

# ── Recurrence without a FREQ= prefix is rejected ───────────────────────────

run "recurring_window_bad_recurrence_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "WEEKLY"
    }
  }

  expect_failures = [
    var.gke_maintenance_recurring_window,
  ]
}

# ── Malformed exclusion timestamps are rejected ──────────────────────────────

run "exclusion_bad_start_time_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    gke_maintenance_exclusions = [
      {
        name       = "freeze"
        start_time = "not-a-timestamp"
        end_time   = "2027-01-05T00:00:00Z"
        scope      = "NO_UPGRADES"
      },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

run "exclusion_bad_end_time_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    gke_maintenance_exclusions = [
      {
        name       = "freeze"
        start_time = "2026-12-20T00:00:00Z"
        end_time   = "not-a-timestamp"
        scope      = "NO_UPGRADES"
      },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

# ── gke_release_channel validation ──────────────────────────────────────────

run "unspecified_channel_rejected" {
  command = plan

  variables {
    gke_release_channel = "UNSPECIFIED"
  }

  expect_failures = [
    var.gke_release_channel,
  ]
}

run "typo_channel_rejected" {
  command = plan

  variables {
    gke_release_channel = "STEBLE"
  }

  expect_failures = [
    var.gke_release_channel,
  ]
}

run "extended_channel_accepted" {
  command = plan

  variables {
    gke_release_channel = "EXTENDED"
  }

  assert {
    condition     = google_container_cluster.n8n[0].release_channel[0].channel == "EXTENDED"
    error_message = "EXTENDED should be an accepted gke_release_channel value"
  }
}

# ── gke_min_master_version validation ───────────────────────────────────────

run "bad_min_master_version_rejected" {
  command = plan

  variables {
    gke_min_master_version = "not-a-version"
  }

  expect_failures = [
    var.gke_min_master_version,
  ]
}

run "min_master_version_minor_only_accepted" {
  command = plan

  variables {
    gke_min_master_version = "1.34"
  }

  assert {
    condition     = google_container_cluster.n8n[0].min_master_version == "1.34"
    error_message = "a minor-only version like 1.34 should be accepted"
  }
}

run "min_master_version_patch_with_gke_suffix_accepted" {
  command = plan

  variables {
    gke_min_master_version = "1.34.5-gke.1234"
  }

  assert {
    condition     = google_container_cluster.n8n[0].min_master_version == "1.34.5-gke.1234"
    error_message = "a full version with a -gke.N suffix should be accepted"
  }
}

# ── create_gke = false: new maintenance inputs trip the existing check ─────

run "maintenance_inputs_ignored_when_existing" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "existing-cluster"
    existing_gke_prerequisites_attestation = true
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
  }

  expect_failures = [
    check.gke_tuning_ignored_when_existing,
  ]
}

# ── create_gke = false: invalid managed-cluster tuning values are ignored,
# only the existing check warns ─────────────────────────────────────────────

run "invalid_channel_ignored_when_existing" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "existing-cluster"
    existing_gke_prerequisites_attestation = true
    gke_release_channel                    = "UNSPECIFIED"
  }

  expect_failures = [
    check.gke_tuning_ignored_when_existing,
  ]
}

run "bad_min_master_version_ignored_when_existing" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "existing-cluster"
    existing_gke_prerequisites_attestation = true
    gke_min_master_version                 = "not-a-version"
  }

  expect_failures = [
    check.gke_tuning_ignored_when_existing,
  ]
}

run "exclusions_without_window_ignored_when_existing" {
  command = plan

  variables {
    create_gke                             = false
    existing_gke_cluster_name              = "existing-cluster"
    existing_gke_prerequisites_attestation = true
    gke_maintenance_exclusions = [
      {
        name       = "freeze"
        start_time = "2026-12-20T00:00:00Z"
        end_time   = "2027-01-05T00:00:00Z"
        scope      = "NO_UPGRADES"
      },
    ]
  }

  expect_failures = [
    check.gke_tuning_ignored_when_existing,
  ]
}

# ── create_gke = true (default): the same values are still rejected by
# variable validation. See unspecified_channel_rejected,
# bad_min_master_version_rejected, and exclusion_without_window_rejected
# above, which already cover this with create_gke left at its default of
# true. ───────────────────────────────────────────────────────────────────
