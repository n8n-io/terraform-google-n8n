# ── KEDA Redis TriggerAuthentication ──────────────────────────────────────────
# The KEDA Helm release itself is installed by modules/controllers
# (controllers.tf). This file only wires the n8n-namespace TriggerAuthentication
# that hands KEDA the Redis credentials n8n uses whenever a password or an ACL
# username is present (a username without a password sends no AUTH from KEDA,
# see locals.tf), whether the password comes from module-managed Memorystore AUTH
# or an external Redis host (direct value or existing Secret reference), and
# trust the private service CA when module-managed Memorystore TLS is enabled
# (see locals.tf's manage_redis_trigger_auth / effective_redis_password_secret_*).
#
# The ScaledObject the n8n chart creates lives in the n8n namespace, so the
# TriggerAuthentication and its backing Secret(s) must live there too.

# Managed Memorystore AUTH: wraps the generated AUTH string in a Secret so it
# can be referenced the same way as the external-password Secrets below.
#
# Turning AUTH on for an existing instance: the google provider plans
# auth_string as its prior known value "" during the in-place auth_enabled
# update (it has no CustomizeDiff that marks it unknown). A Secret planned from
# that "" fails the apply with "Provider produced inconsistent final plan" once
# Memorystore returns the real string. redis_auth_gate shares the Secret's
# count, so it is created on exactly that apply, and terraform_data plans its
# output as unknown on create. The conditional below then makes the Secret's
# data "known after apply", and it takes the real string in the same apply.
# Once the gate exists its output is known (true), so steady-state plans read
# auth_string directly and stay clean. The gate stores only a boolean. It
# depends on the instance so it is only recorded after the AUTH update
# succeeds: if that update fails, a retry still creates the gate and keeps the
# Secret unknown, instead of finding a gate that already reads true.
resource "terraform_data" "redis_auth_gate" {
  count = var.create_kubernetes_resources && var.create_redis_instance && var.redis_auth_enabled ? 1 : 0

  input = true

  depends_on = [google_redis_instance.n8n]
}

resource "kubernetes_secret" "redis_auth" {
  count = var.create_kubernetes_resources && var.create_redis_instance && var.redis_auth_enabled ? 1 : 0

  metadata {
    name      = local.k8s_secret_names.redis_auth
    namespace = local.effective_namespace
  }

  data = {
    password = terraform_data.redis_auth_gate[0].output ? google_redis_instance.n8n[0].auth_string : ""
  }

  depends_on = [kubernetes_namespace.n8n]
}

locals {
  # The TriggerAuthentication body, shared by the kubectl_manifest below and
  # the n8n_keda_trigger_authentication_manifest output (create_kubernetes_
  # resources = false: the operator applies it). Secret names come from
  # local.k8s_secret_names, not from resources, so it renders without them.
  keda_trigger_authentication_yaml = yamlencode({
    apiVersion = "keda.sh/v1alpha1"
    kind       = "TriggerAuthentication"
    metadata = {
      name      = "n8n-redis-auth"
      namespace = local.effective_namespace
    }
    spec = {
      secretTargetRef = concat(
        local.effective_redis_password_secret_name != null ? [{
          parameter = "password"
          name      = local.effective_redis_password_secret_name
          key       = local.effective_redis_password_secret_key
        }] : [],
        local.manage_redis_username_secret ? [{
          parameter = "username"
          name      = local.k8s_secret_names.redis_username
          key       = "username"
        }] : [],
        local.manage_redis_tls_ca ? [
          {
            parameter = "tls"
            name      = local.k8s_secret_names.redis_tls
            key       = "tls"
          },
          {
            parameter = "ca"
            name      = local.k8s_secret_names.redis_tls
            key       = "ca.crt"
          },
        ] : []
      )
    }
  })
}

resource "kubectl_manifest" "redis_trigger_auth" {
  count = var.create_kubernetes_resources && var.n8n_worker_keda_enabled && local.manage_redis_trigger_auth ? 1 : 0

  yaml_body = local.keda_trigger_authentication_yaml

  depends_on = [
    module.controllers,
    kubernetes_namespace.n8n,
    kubernetes_secret.redis_auth,
    kubernetes_secret.n8n_redis,
    kubernetes_secret.n8n_redis_username,
    kubernetes_secret.n8n_redis_tls,
  ]
}
