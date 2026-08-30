module Github
  Config = Struct.new(
    :source_mode, :min_poll_interval_seconds, :events_per_page, :pages_per_poll,
    :search_batch_size, :max_enrich_per_sweep, :user_agent, :api_root, keyword_init: true
  ) do
    def fixture? = source_mode == "fixture"
    def live?    = source_mode == "live"
  end

  def self.config
    @config ||= Config.new(
      source_mode:               ENV.fetch("GITHUB_SOURCE_MODE", "live"),
      # x-poll-interval is a documented FLOOR ("wait at least that many
      # seconds"), so polling more slowly is fully compliant. /events is also
      # served with cache-control: max-age=300, so the edge itself says 5 min.
      # At 60s we would spend the ENTIRE 60/hr budget on polling.
      min_poll_interval_seconds: ENV.fetch("GITHUB_MIN_POLL_INTERVAL_SECONDS", "300").to_i,
      events_per_page:           ENV.fetch("GITHUB_EVENTS_PER_PAGE", "100").to_i,
      pages_per_poll:            ENV.fetch("GITHUB_PAGES_PER_POLL", "1").to_i,
      # Documented search queries cap at 256 chars; a 625-char 25-qualifier
      # query succeeded anyway. 10 stays inside the documented limit and still
      # yields ~6000 entities/hr.
      search_batch_size:         ENV.fetch("GITHUB_SEARCH_BATCH_SIZE", "10").to_i,
      max_enrich_per_sweep:      ENV.fetch("GITHUB_MAX_ENRICH_PER_SWEEP", "5").to_i,
      user_agent:                ENV.fetch("GITHUB_USER_AGENT", "gh-events-ingestor/0.1"),
      api_root:                  "https://api.github.com"
    )
  end

  def self.reset_config! = @config = nil

  def self.client
    config.fixture? ? FixtureClient.new : HttpClient.new
  end

  # Raised for transient conditions that ActiveJob should retry.
  class TransientError < StandardError; end
  class NotFoundError < StandardError; end
end
