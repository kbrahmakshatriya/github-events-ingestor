module Github
  # The single contract HttpClient and FixtureClient both satisfy, so the
  # governor, poller, persister, enrichers, jobs and logs are byte-identical
  # across live and fixture modes.
  Response = Struct.new(
    :status, :body, :etag, :last_modified, :poll_interval,
    :rate_limit, :link, :url, :duration_ms, keyword_init: true
  ) do
    def ok?           = status == 200
    def not_modified? = status == 304
    def not_found?    = status == 404
    def throttled?    = rate_limit&.throttled?
  end
end
