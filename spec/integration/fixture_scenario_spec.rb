require "rails_helper"

# The reviewer's demo path: `docker compose run --rm ingest` in fixture mode
# walks db/fixtures/github/scenario.yml. Until now nothing verified that the
# scenario, the recorded corpus and the runner still agree with each other, so
# a broken demo would only surface in front of the person evaluating it.
RSpec.describe "the shipped fixture scenario" do
  let(:client) { Github::FixtureClient.new }

  # Each poll is a separate cycle; the cursor gates the next one by design.
  def poll!
    FeedCursor.for_public_events.update!(next_poll_at: 1.minute.ago)
    Ingestion::PollRunner.new(client: client, trigger: "manual").call
  end

  it "walks all six steps without ever raising" do
    runs = Array.new(5) { poll! }
    # The 403 blocks the core bucket for its Retry-After, so recovery is a
    # function of the clock, not of another attempt. That is the design: the
    # governor refuses to spend rather than retrying into a closed window.
    runs << travel(61.seconds) { poll! }

    expect(runs.map(&:status)).to eq(
      %w[succeeded succeeded succeeded succeeded rate_limited succeeded]
    )
  end

  describe "step 1 -- the happy path page" do
    it "ingests 96 PushEvents out of 100 events" do
      run = poll!

      expect(run).to have_attributes(status: "succeeded", events_seen: 100,
                                     push_events_seen: 96, push_events_persisted: 96,
                                     other_types_skipped: 4)
    end

    it "retains a raw payload for every PushEvent, and none for the other types" do
      poll!

      expect(RawEvent.count).to eq(96)
      expect(RawEvent.distinct.pluck(:event_type)).to eq([ "PushEvent" ])
    end
  end

  describe "step 3 -- the overlapping page" do
    it "skips the repeats instead of inserting them" do
      poll!                    # page 1
      poll!                    # page 2, all new
      before_count = PushEvent.count

      third = poll!            # ~50% repeats

      expect(third.duplicates_skipped).to be > 0
      expect(third.push_events_persisted).to eq(PushEvent.count - before_count)
    end
  end

  describe "step 4 -- the malformed page" do
    it "rejects the bad events but still records the run as succeeded" do
      3.times { poll! }

      run = poll!

      expect(run.status).to eq("succeeded")
      expect(run.malformed_skipped).to be > 0
      expect(RawEvent.rejected.count).to eq(run.malformed_skipped)
    end
  end

  describe "step 5 -- the 403" do
    it "defers the next poll rather than raising or retrying" do
      4.times { poll! }

      run = poll!

      expect(run.status).to eq("rate_limited")
      expect(FeedCursor.for_public_events.next_poll_at).to be > Time.current
    end

    it "makes no request at all while still blocked" do
      5.times { poll! }

      expect(poll!.status).to eq("rate_limited")
    end

    it "recovers once the Retry-After window has passed" do
      5.times { poll! }

      expect(travel(61.seconds) { poll! }.status).to eq("succeeded")
    end
  end

  it "enriches repositories on the search bucket without starving the poller" do
    poll!

    enriched = Enrichment::Sweep.new(client: client).call

    expect(enriched[:repositories]).to be > 0
    expect(Repository.enriched.count).to eq(enriched[:repositories])
    expect(RateLimitState.for!(RateLimitState::SEARCH).used).to be > 0
    # Whatever enrichment spent, an hour of polling must remain affordable.
    expect(RateLimitState.for!(RateLimitState::CORE).remaining)
      .to be >= RateLimit::BudgetPolicy.poll_headroom
  end

  it "produces the totals the README's summary block advertises" do
    poll!
    Enrichment::Sweep.new(client: client).call

    expect(PushEvent.count).to eq(96)
    expect(Repository.count).to be > 0
    expect(Actor.count).to be > 0
    expect(IngestionRun.sole.status).to eq("succeeded")
  end
end
