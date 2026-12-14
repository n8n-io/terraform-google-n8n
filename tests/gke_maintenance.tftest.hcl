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

# ── Timestamps must be UTC (Z) ──────────────────────────────────────────────
# GKE returns UTC, so an offset would cause a permanent diff (provider docs).

run "recurring_window_offset_timestamp_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00+02:00"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
  }

  expect_failures = [
    var.gke_maintenance_recurring_window,
  ]
}

run "exclusion_offset_timestamp_rejected" {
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
        end_time   = "2027-01-05T00:00:00-05:00"
        scope      = "NO_UPGRADES"
      },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

# ── end_time must be after start_time ───────────────────────────────────────

run "recurring_window_end_not_after_start_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T04:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
  }

  expect_failures = [
    var.gke_maintenance_recurring_window,
  ]
}

run "exclusion_end_before_start_rejected" {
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
        start_time = "2027-01-05T00:00:00Z"
        end_time   = "2026-12-20T00:00:00Z"
        scope      = "NO_MINOR_UPGRADES"
      },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

# ── GKE exclusion limits and unique names ───────────────────────────────────

run "duplicate_exclusion_names_rejected" {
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
        end_time   = "2026-12-27T00:00:00Z"
      },
      {
        name       = "freeze"
        start_time = "2027-03-01T00:00:00Z"
        end_time   = "2027-03-08T00:00:00Z"
      },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

run "more_than_three_no_upgrades_exclusions_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    # scope omitted: every entry defaults to NO_UPGRADES.
    gke_maintenance_exclusions = [
      { name = "q1", start_time = "2027-01-04T00:00:00Z", end_time = "2027-01-06T00:00:00Z" },
      { name = "q2", start_time = "2027-04-05T00:00:00Z", end_time = "2027-04-07T00:00:00Z" },
      { name = "q3", start_time = "2027-07-05T00:00:00Z", end_time = "2027-07-07T00:00:00Z" },
      { name = "q4", start_time = "2027-10-04T00:00:00Z", end_time = "2027-10-06T00:00:00Z" },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

run "three_no_upgrades_exclusions_accepted" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    gke_maintenance_exclusions = [
      { name = "q1", start_time = "2027-01-04T00:00:00Z", end_time = "2027-01-06T00:00:00Z" },
      { name = "q2", start_time = "2027-04-05T00:00:00Z", end_time = "2027-04-07T00:00:00Z" },
      { name = "q3", start_time = "2027-07-05T00:00:00Z", end_time = "2027-07-07T00:00:00Z" },
      { name = "minor-hold", start_time = "2027-01-04T00:00:00Z", end_time = "2027-05-01T00:00:00Z", scope = "NO_MINOR_UPGRADES" },
    ]
  }

  assert {
    condition     = length(google_container_cluster.n8n[0].maintenance_policy[0].maintenance_exclusion) == 4
    error_message = "three NO_UPGRADES exclusions plus a NO_MINOR_UPGRADES exclusion should all render"
  }
}

run "no_upgrades_exclusion_longer_than_90_days_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    gke_maintenance_exclusions = [
      {
        name       = "long-freeze"
        start_time = "2027-01-01T00:00:00Z"
        end_time   = "2027-04-01T00:00:01Z"
        scope      = "NO_UPGRADES"
      },
    ]
  }

  expect_failures = [
    var.gke_maintenance_exclusions,
  ]
}

# Exactly 90 days is allowed, including with fractional seconds (timeadd
# drops them, so the rule must not add to start_time).
run "no_upgrades_exclusion_of_exactly_90_days_accepted" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    gke_maintenance_exclusions = [
      {
        name       = "freeze-90d"
        start_time = "2027-01-01T00:00:00.500Z"
        end_time   = "2027-04-01T00:00:00.500Z"
        scope      = "NO_UPGRADES"
      },
    ]
  }

  assert {
    condition     = length(google_container_cluster.n8n[0].maintenance_policy[0].maintenance_exclusion) == 1
    error_message = "a NO_UPGRADES exclusion of exactly 90 days should be accepted"
  }
}

run "more_than_twenty_exclusions_rejected" {
  command = plan

  variables {
    gke_maintenance_recurring_window = {
      start_time = "2026-01-03T00:00:00Z"
      end_time   = "2026-01-03T04:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA"
    }
    gke_maintenance_exclusions = [
      for i in range(21) : {
        name       = "hold-${i}"
        start_time = "2027-01-04T00:00:00Z"
        end_time   = "2027-01-06T00:00:00Z"
        scope      = "NO_MINOR_UPGRADES"
      }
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

run "min_master_version_null_accepted" {
  command = plan

  variables {
    gke_min_master_version = null
  }

  assert {
    condition     = google_container_cluster.n8n[0].min_master_version == null
    error_message = "an explicit null should still plan and leave min_master_version unset"
  }
}

run "min_master_version_latest_alias_accepted" {
  command = plan

  variables {
    gke_min_master_version = "latest"
  }

  assert {
    condition     = google_container_cluster.n8n[0].min_master_version == "latest"
    error_message = "GKE's \"latest\" alias should pass through"
  }
}

run "min_master_version_default_alias_accepted" {
  command = plan

  variables {
    gke_min_master_version = "-"
  }

  assert {
    condition     = google_container_cluster.n8n[0].min_master_version == "-"
    error_message = "GKE's \"-\" alias should pass through"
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
