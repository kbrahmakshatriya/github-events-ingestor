module Enrichment
  # Actors are the RATIONED lane: /search/users returns only 9 fields (id, login,
  # node_id, type, site_admin...) -- nothing worth having -- so anything
  # meaningful costs one CORE request each. Hence seen_count prioritisation
  # matters here and barely matters for repos.
  class ActorDetail
    def initialize(client:) = @client = client
    def governor = @governor ||= RateLimit::Governor.new(RateLimitState::CORE)

    def call(actors)
      applied = 0
      actors.each do |actor|
        decision = governor.acquire(purpose: :enrich)
        unless decision.granted?
          actor.update!(enrichment_due_at: decision.retry_at || 1.hour.from_now,
                        fetch_attempts: [ actor.fetch_attempts - 1, 0 ].max)
          Ingestion::Log.info("enrich.deferred", lane: "actor", reason: decision.reason)
          break
        end
        applied += 1 if fetch_one(actor)
      end
      applied
    end

    private

    def fetch_one(actor)
      response = @client.user(actor.id)
      governor.observe!(response.rate_limit)

      if response.not_found?
        actor.record_enrichment!(status: "not_found", due_in: 30.days)
        Ingestion::Log.info("enrich.not_found", lane: "actor", id: actor.id)
        return false
      end
      unless response.ok?
        mark_failed(actor, "http_#{response.status}")
        return false
      end

      item = response.body
      actor.record_enrichment!(status: "fetched", due_in: Actor::TTL, etag: response.etag, **{
        node_id: item["node_id"], actor_type: item["type"], site_admin: item["site_admin"],
        name: item["name"].presence, company: item["company"].presence,
        blog: item["blog"].presence, location: item["location"].presence,
        bio: item["bio"].presence, twitter_username: item["twitter_username"].presence,
        public_repos: item["public_repos"], public_gists: item["public_gists"],
        followers: item["followers"], following: item["following"],
        html_url: item["html_url"], github_created_at: item["created_at"],
        github_updated_at: item["updated_at"]
      }.compact)
      Ingestion::Log.info("enrich.fetched", lane: "actor", id: actor.id)
      true
    rescue Github::TransientError => e
      mark_failed(actor, e.message)
      false
    end

    def mark_failed(actor, error)
      if actor.exhausted_attempts?
        actor.record_enrichment!(status: "abandoned", due_in: nil, error: error)
      else
        actor.record_enrichment!(status: "failed", due_in: actor.failure_backoff, error: error)
      end
    end
  end
end
