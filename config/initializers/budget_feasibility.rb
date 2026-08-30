# The budget config is only meaningful if polling alone fits inside the core
# limit minus its reserve. Misconfiguring GITHUB_MIN_POLL_INTERVAL_SECONDS (say,
# back to 60s) makes that false, and the symptom would otherwise be a 403 an hour
# later. Warn at boot instead -- a warning, not a raise, so a reviewer who is
# experimenting still gets a running system.
Rails.application.config.after_initialize do
  next if Rails.env.test?

  unless RateLimit::BudgetPolicy.core_config_feasible?
    Ingestion::Log.error(
      "budget.infeasible",
      poll_headroom: RateLimit::BudgetPolicy.poll_headroom,
      core_limit: RateLimitState::DEFAULTS[RateLimitState::CORE][:limit_value],
      min_poll_interval_seconds: Github.config.min_poll_interval_seconds,
      hint: "polling alone exceeds the core budget; raise GITHUB_MIN_POLL_INTERVAL_SECONDS"
    )
  end
end
