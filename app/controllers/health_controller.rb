# Liveness + readiness. Doubles as the compose healthcheck for `web`.
# Deliberately has no path to the GitHub client: a health probe must never
# be able to spend rate-limit budget.
class HealthController < ApplicationController
  def show
    checks = { database: database_ok? }
    ok = checks.values.all?
    render json: {
      status: ok ? "ok" : "degraded",
      checks: checks,
      source_mode: ENV.fetch("GITHUB_SOURCE_MODE", "live"),
      time: Time.current.iso8601
    }, status: ok ? :ok : :service_unavailable
  end

  private

  def database_ok?
    ActiveRecord::Base.connection.select_value("SELECT 1") == 1
  rescue StandardError
    false
  end
end
