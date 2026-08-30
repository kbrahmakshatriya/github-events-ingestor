# The reviewer's dashboard.
class StatsController < ApplicationController
  def show
    render json: {
      source_mode: Github.config.source_mode,
      push_events: PushEvent.count,
      raw_events: { total: RawEvent.count, rejected: RawEvent.rejected.count },
      actors: entity_stats(Actor),
      repositories: entity_stats(Repository),
      budget: RateLimitState::RESOURCES.index_with { |r| budget(r) },
      feed: feed_state,
      recent_runs: IngestionRun.recent.limit(10).map { |r| run_row(r) }
    }
  end

  private

  def entity_stats(klass)
    klass.group(:enrichment_status).count
         .reverse_merge("pending" => 0, "fetched" => 0)
         .merge("total" => klass.count)
  end

  def budget(resource)
    s = RateLimitState.for!(resource)
    { limit: s.limit_value, remaining: s.remaining, reset_at: s.reset_at,
      reserve: s.reserve, blocked_until: s.blocked_until }
  end

  def feed_state
    c = FeedCursor.for_public_events
    { next_poll_at: c.next_poll_at, last_polled_at: c.last_polled_at,
      last_status: c.last_status, consecutive_failures: c.consecutive_failures,
      etag_present: c.etag.present? }
  end

  def run_row(r)
    r.slice(:id, :started_at, :status, :http_status, :events_seen, :push_events_seen,
            :push_events_persisted, :duplicates_skipped, :malformed_skipped,
            :http_requests_made, :rate_limit_remaining)
  end
end
