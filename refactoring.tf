# ── Address changes ───────────────────────────────────────────────────────────
# create_kubernetes_resources gives these three resources a `count`, so their
# addresses gain an [0] index. Terraform would infer the same moves on its own
# for a resource that only gains a count; the blocks make them explicit and
# keep the guarantee when that inference does not apply. Every other resource
# the switch gates already had a count.

moved {
  from = helm_release.n8n
  to   = helm_release.n8n[0]
}

moved {
  from = random_password.task_runner_token
  to   = random_password.task_runner_token[0]
}

moved {
  from = kubernetes_secret_v1.n8n_task_runner_token
  to   = kubernetes_secret_v1.n8n_task_runner_token[0]
}
