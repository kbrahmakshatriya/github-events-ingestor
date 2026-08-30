require "rails_helper"

RSpec.describe "enrichment" do
  let(:client) { Github::FixtureClient.new }

  def repo(id, name, seen: 1)
    Repository.create!(id: id, full_name: name, seen_count: seen,
                       enrichment_due_at: Time.current,
                       first_seen_at: Time.current, last_seen_at: Time.current)
  end

  describe Enrichment::RepositoryBatch do
    it "enriches a whole batch from ONE search request" do
      repos = (1..5).map { |i| repo(i, "acme/repo#{i}") }
      expect(described_class.new(client: client).call(repos)).to eq(5)

      enriched = Repository.find(1)
      expect(enriched.enrichment_status).to eq("fetched")
      expect(enriched.language).to be_present
      expect(enriched.enrichment_due_at).to be > Time.current   # TTL, not immediate
    end

    it "spends the SEARCH bucket, leaving core untouched for polling" do
      before_core = RateLimitState.for!(RateLimitState::CORE).remaining
      described_class.new(client: client).call([ repo(1, "acme/one") ])

      expect(RateLimitState.for!(RateLimitState::CORE).remaining).to eq(before_core)
      expect(RateLimitState.for!(RateLimitState::SEARCH).remaining).to be < 10
    end

    it "leaves an entity missing from the response pending, not falsely enriched" do
      # An id the fixture corpus cannot match -- validation is by immutable id.
      r = repo(1, "acme/one")
      allow(client).to receive(:search).and_return(
        Github::Response.new(status: 200, body: { "items" => [] },
                             rate_limit: Github::RateLimitSnapshot.new(
                               headers: rate_limit_headers(resource: "search", limit: 10, remaining: 5))))
      described_class.new(client: client).call([ r ])
      expect(r.reload.enrichment_status).to eq("pending")
    end

    context "when a repository is absent from Search (deleted, renamed, private)" do
      def empty_search
        allow(client).to receive(:search).and_return(
          Github::Response.new(status: 200, body: { "items" => [] },
                               rate_limit: Github::RateLimitSnapshot.new(
                                 headers: rate_limit_headers(resource: "search", limit: 10, remaining: 5))))
      end

      # Regression: a 0-second retry made the row immediately re-claimable, and
      # `seen_count DESC` ordering put the busiest dead repo at the head of the
      # queue on every sweep -- an unbounded drain on the search budget.
      it "backs off instead of becoming instantly re-claimable" do
        r = repo(1, "acme/one")
        empty_search
        described_class.new(client: client).call([ r ])

        expect(r.reload.enrichment_due_at).to be > Time.current
      end

      it "gives up once attempts are exhausted, so it stops consuming a batch slot" do
        r = repo(1, "acme/one")
        r.update!(fetch_attempts: Enrichable::MAX_FETCH_ATTEMPTS)
        empty_search
        described_class.new(client: client).call([ r ])

        expect(r.reload.enrichment_status).to eq("abandoned")
        expect(r.enrichment_due_at).to be_nil          # falls out of the partial index
        expect(Repository.pending_enrichment).to be_empty
      end
    end

    it "defers without burning the entity's retry budget when throttled" do
      RateLimitState.for!(RateLimitState::SEARCH).update!(remaining: 0, reset_at: 1.minute.from_now)
      r = repo(1, "acme/one")
      described_class.new(client: client).call([ r ])
      expect(r.reload.fetch_attempts).to eq(0)
    end
  end

  describe Enrichment::ActorDetail do
    def actor(id, seen: 1)
      Actor.create!(id: id, login: "u#{id}", seen_count: seen, enrichment_due_at: Time.current,
                    first_seen_at: Time.current, last_seen_at: Time.current)
    end

    it "enriches from the core budget with fields Search cannot provide" do
      a = actor(4242)
      described_class.new(client: client).call([ a ])
      expect(a.reload).to have_attributes(enrichment_status: "fetched")
      expect(a.followers).not_to be_nil     # absent from /search/users
    end

    it "marks a 404 not_found and does not retry it soon" do
      a = actor(Github::FixtureClient::MISSING_USER_ID)
      described_class.new(client: client).call([ a ])
      expect(a.reload.enrichment_status).to eq("not_found")
      expect(a.enrichment_due_at).to be > 20.days.from_now
    end

    it "stops claiming once the core budget floor is reached" do
      RateLimitState.for!(RateLimitState::CORE).update!(remaining: 1)
      a = actor(1)
      described_class.new(client: client).call([ a ])
      expect(a.reload.enrichment_status).to eq("pending")
    end
  end
end
