require "rails_helper"

# The sweep owns the per-sweep caps and the two-lane allowance arithmetic --
# i.e. the actual budget-spending policy. Both its collaborators are tested
# elsewhere; this covers the coordinator that decides how much they may spend.
RSpec.describe Enrichment::Sweep do
  subject(:sweep) { described_class.new(client: client) }

  let(:client) { Github::FixtureClient.new }

  def repo(id, seen: 1, due: Time.current)
    Repository.create!(id: id, full_name: "acme/repo#{id}", seen_count: seen,
                       enrichment_due_at: due,
                       first_seen_at: Time.current, last_seen_at: Time.current)
  end

  def actor(id, seen: 1, due: Time.current)
    Actor.create!(id: id, login: "u#{id}", seen_count: seen, enrichment_due_at: due,
                  first_seen_at: Time.current, last_seen_at: Time.current)
  end

  it "reports both lanes and the remaining backlog" do
    repo(1)
    actor(1)

    result = sweep.call

    expect(result.keys).to contain_exactly(:repositories, :actors)
    expect(sweep.backlog.keys).to contain_exactly(:repositories, :actors)
  end

  it "does nothing at all when there is no backlog" do
    expect(sweep.call).to eq(repositories: 0, actors: 0)
  end

  describe "the repository lane" do
    it "batches many repositories into few search requests" do
      15.times { |i| repo(i + 1) }

      expect(sweep.call[:repositories]).to eq(15)
      # 15 repos at a batch size of 10 is 2 requests, not 15.
      expect(RateLimitState.for!(RateLimitState::SEARCH).used).to be <= 2
    end

    it "stops at max_enrich_per_sweep rather than draining the window in one pass" do
      allow(Github.config).to receive(:max_enrich_per_sweep).and_return(1)
      allow(Github.config).to receive(:search_batch_size).and_return(2)
      5.times { |i| repo(i + 1) }

      # One batch of two, then the cap stops the loop.
      expect(sweep.call[:repositories]).to eq(2)
    end

    it "spends nothing when the search budget is exhausted" do
      RateLimitState.for!(RateLimitState::SEARCH).update!(remaining: 0, reset_at: 1.minute.from_now)
      repo(1)

      expect(sweep.call[:repositories]).to eq(0)
      expect(Repository.find(1).enrichment_status).to eq("pending")
    end
  end

  describe "the actor lane" do
    it "enriches from the core budget" do
      actor(4242)

      expect(sweep.call[:actors]).to eq(1)
      expect(Actor.find(4242).enrichment_status).to eq("fetched")
    end

    it "spends nothing when core is down to its poll reserve" do
      # Enrichment must leave reserve + poll_headroom untouched.
      floor = RateLimit::BudgetPolicy.floor_for(:enrich, RateLimitState.for!(RateLimitState::CORE))
      RateLimitState.for!(RateLimitState::CORE).update!(remaining: floor)
      actor(1)

      expect(sweep.call[:actors]).to eq(0)
      expect(Actor.find(1).enrichment_status).to eq("pending")
    end

    it "never starves the poller: enrichment stops well above zero remaining" do
      RateLimitState.for!(RateLimitState::CORE).update!(remaining: 20)
      30.times { |i| actor(i + 1) }

      sweep.call

      # poll_headroom (12) + reserve (5) must survive the sweep.
      expect(RateLimitState.for!(RateLimitState::CORE).remaining).to be >= 12
    end
  end

  it "prioritises the most-referenced entities when budget is scarce" do
    allow(Github.config).to receive(:max_enrich_per_sweep).and_return(1)
    quiet = actor(1, seen: 1)
    busy  = actor(2, seen: 500)

    sweep.call

    expect(busy.reload.enrichment_status).to eq("fetched")
    expect(quiet.reload.enrichment_status).to eq("pending")
  end
end
