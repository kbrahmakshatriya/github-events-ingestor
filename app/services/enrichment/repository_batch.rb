module Enrichment
  # Repositories enrich via BATCHED /search/repositories on the `search` bucket
  # (10/min, separate from core's 60/hr) -- ~10 repos per request, ~6000/hr.
  # A search item carries 40 fields, everything /repos gives except
  # subscribers_count and network_count.
  class RepositoryBatch
    def initialize(client:) = @client = client
    def governor = @governor ||= RateLimit::Governor.new(RateLimitState::SEARCH)

    def call(repositories)
      return 0 if repositories.empty?

      decision = governor.acquire(purpose: :enrich)
      unless decision.granted?
        release(repositories, decision.retry_at, "search_budget")
        Ingestion::Log.info("enrich.deferred", lane: "repository", reason: decision.reason)
        return 0
      end

      response = @client.search(:repository, repositories.map(&:full_name))
      governor.observe!(response.rate_limit)

      if response.throttled? || !response.ok?
        release(repositories, response.rate_limit&.retry_at, "search_#{response.status}")
        Ingestion::Log.warn("enrich.search_failed", status: response.status)
        return 0
      end

      # Validate by IMMUTABLE id, never by name: 25 requested returned 24
      # (deleted/renamed repos), and a name match could bind the wrong row.
      items = Array(response.body&.dig("items")).index_by { |i| i["id"] }
      applied = 0
      repositories.each do |repo|
        if (item = items[repo.id])
          apply(repo, item)
          applied += 1
        else
          # Absent from Search (deleted, renamed, or private). There is no core
          # detail lane for repositories, so retrying immediately would re-claim
          # the same row every sweep forever -- and `seen_count DESC` ordering
          # puts the busiest dead repo at the head of the queue. Back off, and
          # give up after MAX_FETCH_ATTEMPTS like the actor lane does.
          miss(repo)
        end
      end
      Ingestion::Log.info("enrich.batch", lane: "repository", requested: repositories.size,
                          applied: applied, budget_remaining: response.rate_limit&.remaining)
      applied
    end

    private

    # A repository the Search index will not return. Terminal after enough
    # attempts, so it stops consuming a slot in every batch.
    def miss(repo)
      if repo.exhausted_attempts?
        repo.record_enrichment!(status: "abandoned", due_in: nil,
                                error: "absent_from_search")
        Ingestion::Log.info("enrich.abandoned", lane: "repository", id: repo.id,
                            attempts: repo.fetch_attempts)
      else
        repo.record_enrichment!(status: "pending", due_in: repo.failure_backoff,
                                error: "absent_from_search")
      end
    end

    def apply(repo, item)
      repo.record_enrichment!(status: "fetched", due_in: Repository::TTL, **{
        name: item["name"], owner_login: item.dig("owner", "login"),
        owner_id: item.dig("owner", "id"), node_id: item["node_id"],
        description: item["description"].presence, html_url: item["html_url"],
        private: item["private"], fork: item["fork"], archived: item["archived"],
        disabled: item["disabled"], language: item["language"].presence,
        default_branch: item["default_branch"], visibility: item["visibility"],
        license_key: item.dig("license", "key"),
        stargazers_count: item["stargazers_count"],
        # GitHub's watchers_count is the STAR count; subscribers_count is real
        # watchers and is absent from Search items.
        watchers_count: item["watchers_count"],
        forks_count: item["forks_count"], open_issues_count: item["open_issues_count"],
        size_kb: item["size"], topics: Array(item["topics"]),
        github_created_at: item["created_at"], github_updated_at: item["updated_at"],
        github_pushed_at: item["pushed_at"]
      }.compact)
    end

    def release(repositories, retry_at, reason)
      wait = retry_at ? [ retry_at - Time.current, 5 ].max : 60
      repositories.each do |r|
        # A throttle is not the entity's fault -- don't burn its retry budget.
        r.update!(enrichment_due_at: Time.current + wait.seconds,
                  fetch_attempts: [ r.fetch_attempts - 1, 0 ].max, last_error: reason)
      end
    end
  end
end
