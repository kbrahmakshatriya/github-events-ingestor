module Enrichment
  # Pull, not push: ingestion only records sightings, and this sweep claims work
  # under the governor's allowance. Budget enforcement becomes a property of the
  # claim query rather than a discipline every producer must remember.
  class Sweep
    def initialize(client: nil) = @client = client || Github.client

    def call
      repos_done  = sweep_repositories
      actors_done = sweep_actors
      Ingestion::Log.info("enrich.sweep", repositories: repos_done, actors: actors_done,
                          backlog: backlog)
      { repositories: repos_done, actors: actors_done }
    end

    def backlog
      { repositories: Repository.pending_enrichment.count, actors: Actor.pending_enrichment.count }
    end

    private

    def sweep_repositories
      search = RateLimit::Governor.new(RateLimitState::SEARCH)
      allowance = RateLimit::BudgetPolicy.available_for(:enrich, search.state)
      return 0 if allowance <= 0

      batch_size = Github.config.search_batch_size
      done = 0
      # Cap per sweep: the sweep runs every minute, so draining the whole
      # window in one pass buys nothing and starves the next tick.
      [ allowance, Github.config.max_enrich_per_sweep ].min.times do
        repos = Claim.call(Repository, batch_size)
        break if repos.empty?
        done += RepositoryBatch.new(client: @client).call(repos)
      end
      done
    end

    def sweep_actors
      core = RateLimit::Governor.new(RateLimitState::CORE)
      allowance = RateLimit::BudgetPolicy.available_for(:enrich, core.state)
      return 0 if allowance <= 0

      actors = Claim.call(Actor, [ allowance, Github.config.max_enrich_per_sweep ].min)
      return 0 if actors.empty?
      ActorDetail.new(client: @client).call(actors)
    end
  end
end
