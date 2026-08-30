module Github
  # Live transport. No Faraday retry middleware on purpose: internal retries
  # would spend budget the governor never sees. Retries live in ActiveJob.
  class HttpClient
    TIMEOUT = 10
    OPEN_TIMEOUT = 5

    def public_events(etag: nil, per_page: nil, page: 1)
      get("#{Github.config.api_root}/events",
          params: { per_page: per_page || Github.config.events_per_page, page: page },
          etag: etag)
    end

    def user(id_or_url)
      url = id_or_url.to_s.start_with?("http") ? id_or_url : "#{Github.config.api_root}/user/#{id_or_url}"
      get(url)
    end

    # Batched enrichment on the SEPARATE `search` bucket. Qualifiers are joined
    # by SPACES, never by "OR" -- an OR-joined qualifier query answers HTTP 422
    # ("Logical operators only apply to text, not to qualifiers").
    def search(entity_type, identifiers)
      qualifier = entity_type == :repository ? "repo" : "user"
      path      = entity_type == :repository ? "/search/repositories" : "/search/users"
      q         = identifiers.map { |i| "#{qualifier}:#{i}" }.join(" ")
      get("#{Github.config.api_root}#{path}", params: { q: q, per_page: identifiers.size })
    end

    # Free: verified that /rate_limit does not increment `used`, so budget can be
    # resynced at zero cost. Available for an operator resync; the governor
    # normally self-heals from the headers on every ordinary response.
    def rate_limit = get("#{Github.config.api_root}/rate_limit")

    private

    def get(url, params: {}, etag: nil)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      headers = { "If-None-Match" => etag }.compact
      resp = connection.get(url, params, headers)
      build(resp, url, started)
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed => e
      raise TransientError, "#{e.class}: #{e.message}"
    end

    def build(resp, url, started)
      Response.new(
        status:        resp.status,
        body:          parse(resp),
        etag:          resp.headers["etag"],
        last_modified: resp.headers["last-modified"],
        poll_interval: resp.headers["x-poll-interval"]&.to_i,
        link:          resp.headers["link"],
        rate_limit:    RateLimitSnapshot.new(headers: resp.headers, status: resp.status),
        url:           url,
        duration_ms:   ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      )
    end

    # A body that is not valid JSON must not raise here -- the caller decides
    # whether that is a failed run or a rejected event.
    def parse(resp)
      return nil if resp.body.blank?
      JSON.parse(resp.body)
    rescue JSON::ParserError
      nil
    end

    def connection
      @connection ||= Faraday.new do |f|
        f.headers["User-Agent"]           = Github.config.user_agent
        f.headers["Accept"]               = "application/vnd.github+json"
        f.headers["X-GitHub-Api-Version"] = "2022-11-28"
        f.options.timeout      = TIMEOUT
        f.options.open_timeout = OPEN_TIMEOUT
      end
    end
  end
end
