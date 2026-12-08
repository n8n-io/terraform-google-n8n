# ── Worker pools ──────────────────────────────────────────────────────────────
# EARLY ALPHA, SUBJECT TO CHANGE WITHOUT NOTICE. This tracks two upstream
# features that are themselves alpha: n8n's own worker pools, and the chart
# support for them (queueMode.workerGroups, n8n-io/n8n-hosting#189), merged to
# the chart's preview/worker-pools branch but not released to a numbered chart
# version. This file's shape, defaults and guards may change to match either
# upstream, without the usual deprecation path. Ported from
# terraform-aws-n8n's worker-pools.tf, kept as close to 1:1 as this module's
# own Redis/KEDA wiring (locals.tf, n8n.tf) allows.
#
# Maps var.n8n_worker_pools onto the chart's queueMode.workerGroups, which
# renders one worker Deployment per pool plus a KEDA ScaledObject watching that
# pool's own `jobs-<name>` queue.
#
# The module keeps its own input shape rather than passing the chart's through
# verbatim: pool names are validated at plan time (see variables.tf), the
# per-pool sizing knobs fall back to the module-wide worker defaults instead of
# the chart's, and a pool here is always a pool, whereas a chart worker group
# without a poolName is just an extra unlabelled worker deployment.
#
# preview/worker-pools predates chart 2.0's env.shared/env.worker/envFrom
# model (decisions/0012-env-as-per-component-maps.md) and has not been
# rebased onto it: there is no chart build anywhere that both renders
# queueMode.workerGroups and understands the env values this module always
# sends, so this example cannot currently be deployed (see
# examples/worker-pools/README.md). Kept, rather than removed, so the shape
# is ready the moment upstream rebases that branch.
#
# Requires a chart version whose queueMode.workerGroups exists. n8n-hosting's
# own release-please cuts numbered releases from main independently of the
# preview/worker-pools branch that carries the feature, so no numbered
# version can be trusted as a floor: one that predates the feature ships
# under the same versioning scheme as one that would carry it, and a
# release cut from main can never prove the feature is present.
# Until n8n-io/n8n-hosting#189 merges to main and a numbered release
# actually carries it, only a worker-pools preview build (a prerelease whose
# identifier names the feature, e.g. 2.0.0-preview.workerpools.1, once one
# exists) passes automatically, or a build the caller attests with
# n8n_worker_pools_chart_verified (see that variable and
# locals.n8n_chart_renders_worker_pools below). Either way it must also be
# chart major 2 or higher: the module's own n8n_chart_version validation
# (variables.tf) requires that for every deployment, since a chart 1.x
# silently ignores the env.shared/env.worker values this module sends and
# n8n would start unconfigured. n8n-io/n8n-hosting#191 registered a
# `Preview chart` GitHub Action on that repo's main branch that packages
# preview/worker-pools and publishes an official prerelease build to
# oci://ghcr.io/n8n-io/n8n-helm-chart (this module's default
# n8n_chart_repository) once someone with write access to that repo
# dispatches it against preview/worker-pools -- but every build it can
# publish today still predates chart 2.0's env model and fails the module's
# own chart-major-2 validation before this feature's own guard is even
# reached. See n8n_chart_version and the two checks at the bottom of this
# file, and examples/worker-pools/README.md for the exact command and a
# private-mirror fallback.

locals {
  # First n8n release that reads N8N_WORKER_POOLS_ENABLED and
  # N8N_WORKER_POOL_NAME (packages/@n8n/config, scaling-mode.config.ts, first
  # tagged in n8n@2.39.0). Older images accept both variables and ignore them:
  # mains never route to a pool and pool workers consume the default queue.
  n8n_worker_pools_min_n8n_minor = 39

  # No numbered n8n-hosting release carries queueMode.workerGroups: the
  # feature is merged only to the preview/worker-pools branch, and main's own
  # release-please cuts ship independently of it. There is no real floor to
  # compare against yet, so a numbered version only passes if the caller
  # explicitly attests it with n8n_worker_pools_chart_verified -- for example
  # a private mirror serving a numbered build of the feature branch. Only a
  # prerelease whose SemVer 2 "-" identifier names the feature (contains
  # "workerpools", the naming n8n-hosting's Preview chart action publishes,
  # e.g. 2.0.0-preview.workerpools.1) passes automatically. A generic
  # prerelease ("2.1.0-rc.1", cut from main) ships under the same scheme as
  # a numbered release and proves nothing about the feature, so it needs the
  # same attestation. n8n_chart_version's own validation also allows an
  # optional "+buildmetadata" suffix (e.g. "2.0.0+build.5"); Helm ignores
  # build metadata when resolving a chart from an HTTPS/OCI repository, so
  # that string can resolve to plain "2.0.0" -- the exact silent no-render
  # case this guard exists to stop, which is why the match is anchored on the
  # "-" separator and not on "fails a strict X.Y.Z match". This local, and the
  # separate chart-major-2 validation on n8n_chart_version (variables.tf), are
  # both required: neither alone proves the chart renders this feature on the
  # chart 2.0 env model. Replace this whole local with a real floor and a
  # numeric compare once n8n-io/n8n-hosting#189 merges to main and a numbered
  # release carries the feature; n8n_worker_pools_chart_verified can retire
  # at the same time.
  n8n_chart_renders_worker_pools = (
    can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+-[0-9A-Za-z.-]*workerpools", var.n8n_chart_version)) ||
    var.n8n_worker_pools_chart_verified
  )

  # Redis auth for a pool's ScaledObject, mirroring the default worker's
  # triggers in n8n.tf exactly. The chart builds a pool's ScaledObject itself
  # from queueMode.workerGroups[].keda; verified against
  # 1.11.0-preview.workerpools.1 (templates/scaledobject-worker-group.yaml),
  # that block accepts both `triggerMetadata` (merged into each redis
  # trigger's metadata) and `authenticationRef.name`, so a pool can share the
  # n8n-redis-auth TriggerAuthentication (keda.tf) the default worker uses:
  #
  # - manage_redis_trigger_auth (a Redis password Secret exists, or a
  #   module-managed Memorystore instance has redis_transit_encryption_enabled
  #   = true): attach the TriggerAuthentication, which carries the password,
  #   the username Secret when one is managed, and on the managed-TLS path
  #   Memorystore's private CA via its `tls`/`ca` parameters.
  # - enableTLS: always rendered as "true"/"false" except on the managed-CA
  #   path, where KEDA rejects TLS set in both trigger metadata and the
  #   TriggerAuthentication. Same rule as n8n.tf so the two trigger sets agree
  #   by construction; tests/scripts/verify-worker-pools.sh compares them.
  n8n_worker_pool_keda_metadata = local.manage_redis_tls_ca ? {} : {
    enableTLS = tostring(local.effective_redis_tls_enabled)
  }
  n8n_worker_pool_keda_auth = local.manage_redis_trigger_auth ? {
    authenticationRef = { name = "n8n-redis-auth" }
  } : {}

  n8n_worker_groups = [
    for p in var.n8n_worker_pools : {
      # One group per pool, and the group is the pool: the chart allows a group
      # with no poolName (extra workers on the default queue), but this module
      # has n8n_worker_keda_{min,max}_replicas for sizing the default workers
      # and does not need a second way to do it.
      name     = p.name
      poolName = p.name

      # queueMode.workerGroups lives only on the chart's separate
      # preview/worker-pools branch (n8n-io/n8n-hosting#189), which predates
      # chart 2.0's env.shared/env.worker/envFrom model
      # (decisions/0012-env-as-per-component-maps.md) and has not been
      # rebased onto it; the module's own n8n_chart_version validation
      # (variables.tf) requires chart major 2 or higher for every
      # deployment, so no chart that actually renders this key exists today
      # (see worker-pools.tf's file header and examples/worker-pools/README.md).
      # Verified directly against the published pre-2.0 preview build
      # (oci://ghcr.io/n8n-io/n8n-helm-chart/n8n:1.11.0-preview.workerpools.1):
      # templates/_worker.tpl renders `with $group.extraEnv { toYaml . }`, a
      # raw Kubernetes env list, not a chart-2.0-style env map. p.extra_env
      # is already list(object({name, value})), that exact shape, so it is
      # left unconverted rather than guessed at (unlike n8n_worker_extra_env's
      # env.worker, which chart 2.0 does define). Re-verify once
      # preview/worker-pools merges onto the 2.0 line and a chart 2.x build
      # can actually be rendered against.
      extraEnv = p.extra_env

      resources = {
        requests = {
          cpu    = coalesce(p.cpu_request, var.n8n_worker_cpu_request)
          memory = coalesce(p.memory_request, var.n8n_worker_memory_request)
        }
        limits = {
          cpu    = coalesce(p.cpu_limit, var.n8n_worker_cpu_limit)
          memory = coalesce(p.memory_limit, var.n8n_worker_memory_limit)
        }
      }

      # Rendered only while the release-wide keda.enabled (n8n.tf, from
      # n8n_worker_keda_enabled) is true; n8n_worker_pools' own validation
      # requires that, because the chart otherwise renders no pool
      # ScaledObject and runs the pool Deployment at 1 replica regardless of
      # these bounds.
      keda = merge(
        {
          minReplicaCount = p.min_replicas
          maxReplicaCount = p.max_replicas
          # Same threshold the module gives the default worker's scaler, so a
          # pool's queue depth is read on the same scale as the default queue's.
          jobsPerReplica  = var.n8n_worker_keda_jobs_per_replica
          triggerMetadata = local.n8n_worker_pool_keda_metadata
        },
        local.n8n_worker_pool_keda_auth,
      )
    }
  ]
}

# ── Guards ───────────────────────────────────────────────────────────────────
# Both of these exist because the failure they catch is silent in every other
# place it could be caught. A chart that predates queueMode.workerGroups has no
# additionalProperties: false on queueMode, so Helm accepts the key, renders
# nothing for it, and the release succeeds: N8N_WORKER_POOLS_ENABLED lands on
# every pod, no pool Deployment or ScaledObject exists, and every project
# pinned to a pool quietly runs on the default queue. Mocked plan-time tests
# cannot see any of that, and neither can a real plan; only counting the
# rendered Deployments after apply can (tests/scripts/verify-worker-pools.sh).
#
# The chart pairing is a hard stop, enforced as a precondition on
# helm_release.n8n (n8n.tf) because it is a property of that resource and
# because letting the apply proceed past a warning is exactly the silent
# outcome described above. A worker-pools preview version is exempt
# automatically, which is how the official preview build (see the top of
# this file and examples/worker-pools/README.md) is installed while no
# release carries the feature; any other version passes only if the caller
# sets n8n_worker_pools_chart_verified, for a private mirror serving a
# build it has already verified. The image pairing stays a warning, not a hard
# stop: n8n_image_tag is usually null (the chart's floating `stable`), which
# the check cannot see, so it cannot be relied on to catch every case. Unlike
# the chart pairing, an old image does not fail loudly -- it silently accepts
# and ignores N8N_WORKER_POOLS_ENABLED and N8N_WORKER_POOL_NAME, so the pods
# come up healthy with the feature doing nothing (measured on AWS; this is
# what the check's own error_message below describes, and what
# tests/scripts/verify-worker-pools.sh exists to catch after apply). A
# missing feat:workerPools licence entitlement is the one pool-related
# failure that *is* loud (the pooled workers exit 1), but that is a separate
# concern from the image tag and Terraform cannot see it at plan either.

locals {
  n8n_worker_pools_chart_error = join("", [
    "n8n_worker_pools declares ${length(var.n8n_worker_pools)} pool(s) but n8n_chart_version = \"${var.n8n_chart_version}\" ",
    "is not a worker-pools preview build and n8n_worker_pools_chart_verified does not attest it, and no numbered ",
    "n8n-hosting release carries queueMode.workerGroups yet: the feature (n8n-io/n8n-hosting#189) is ",
    "merged only to the chart's preview/worker-pools branch, which predates chart 2.0's env.shared/env.worker ",
    "model and has not been rebased onto it, so no chart build renders this key on a chart the module's own ",
    "n8n_chart_version validation (major 2 or higher) accepts. A chart lacking the key accepts it and renders ",
    "nothing for it, so the release would apply cleanly with N8N_WORKER_POOLS_ENABLED switched on and no ",
    "pool Deployment or ScaledObject behind it, and every project pinned to a pool would run on the ",
    "default queue. Pin n8n_chart_version to a chart 2.x preview build that carries the feature (a prerelease ",
    "whose identifier contains \"workerpools\" is taken at your word, e.g. 2.0.0-preview.workerpools.1 once ",
    "one is published via n8n-io/n8n-hosting's Preview chart GitHub Action; see examples/worker-pools/README.md), ",
    "set n8n_worker_pools_chart_verified = true if this version is a private mirror you have already ",
    "confirmed renders queueMode.workerGroups on the chart 2.0 env model, or remove the pools.",
  ])
}

check "worker_pools_require_n8n_2_39" {
  assert {
    condition = length(var.n8n_worker_pools) > 0 && var.n8n_image_tag != null ? (
      can(regex("^[0-9]+\\.[0-9]+(\\.|$)", var.n8n_image_tag)) ? (
        tonumber(split(".", var.n8n_image_tag)[0]) > 2 ? true : (
          tonumber(split(".", var.n8n_image_tag)[0]) == 2
          ? tonumber(split(".", var.n8n_image_tag)[1]) >= local.n8n_worker_pools_min_n8n_minor
          : false
        )
      ) : true
    ) : true
    error_message = join("", [
      "n8n_worker_pools is set but n8n_image_tag is pinned to \"${coalesce(var.n8n_image_tag, "null")}\", ",
      "which predates worker pools (n8n >= 2.${local.n8n_worker_pools_min_n8n_minor}). Older images accept ",
      "N8N_WORKER_POOLS_ENABLED and N8N_WORKER_POOL_NAME and ignore both: mains never route to a pool and ",
      "pool workers consume the default queue, so the pods come up healthy and the feature does nothing. ",
      "Pin n8n_image_tag to 2.${local.n8n_worker_pools_min_n8n_minor}.0 or later. Leaving it null selects ",
      "the chart's floating `stable` tag, which this check cannot see; confirm that tag is new enough ",
      "before relying on it.",
    ])
  }
}
