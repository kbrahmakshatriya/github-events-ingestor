require "rails_helper"

RSpec.describe Ingestion::Persister do
  let(:run) { IngestionRun.create!(started_at: Time.current, status: "running") }
  subject(:persister) { described_class.new(run) }

  def payloads(n, repo_name: "acme/widget", actor_id: 1, repo_id: 2)
    (1..n).map { |i| build_push_event_payload(id: 1000 + i, repo_name: repo_name,
                                              actor_id: actor_id, repo_id: repo_id) }
  end

  it "persists events with their entities" do
    result = persister.call(normalize_all(payloads(3)))
    expect(result.inserted).to eq(3)
    expect(PushEvent.count).to eq(3)
    expect(Repository.find(2).full_name).to eq("acme/widget")
  end

  describe "idempotency" do
    it "skips duplicates on replay and reports the count exactly" do
      batch = normalize_all(payloads(5))
      persister.call(batch)
      second = described_class.new(run).call(batch)

      expect(second.inserted).to eq(0)
      expect(second.duplicates).to eq(5)
      expect(PushEvent.count).to eq(5)
    end

    it "preserves first-observation provenance on replay" do
      batch = normalize_all(payloads(1))
      persister.call(batch)
      original = PushEvent.sole.ingested_at
      travel_to(1.hour.from_now) { described_class.new(run).call(batch) }
      expect(PushEvent.sole.ingested_at).to eq(original)
    end

    # This is the subtle one: a naive `seen_count + 1` inside the entity upsert
    # double-counts on replay and silently corrupts enrichment priority.
    it "bumps seen_count ONLY for newly inserted events" do
      batch = normalize_all(payloads(4))
      persister.call(batch)
      expect(Repository.find(2).seen_count).to eq(4)

      described_class.new(run).call(batch)
      expect(Repository.find(2).seen_count).to eq(4)
    end

    it "tolerates the same event id twice within one batch" do
      dup = normalize_all([ build_push_event_payload(id: 7), build_push_event_payload(id: 7) ])
      expect { persister.call(dup) }.not_to raise_error
      expect(PushEvent.count).to eq(1)
    end
  end

  # Postgres ON CONFLICT DO UPDATE cannot affect the same row twice
  # (SQLSTATE 21000). A 100-event page holds ~98 distinct repos, so collisions
  # happen on routine pages. The guard is the `uniq` in the persister.
  it "does not raise a cardinality violation when many events share one repo" do
    many = normalize_all(payloads(30))
    expect { persister.call(many) }.not_to raise_error
    expect(Repository.find(2).seen_count).to eq(30)
  end

  it "does not let a sighting clobber enriched fields" do
    persister.call(normalize_all(payloads(1)))
    Repository.find(2).record_enrichment!(status: "fetched", due_in: 6.hours,
                                          language: "Ruby", stargazers_count: 10)
    described_class.new(run).call(normalize_all(payloads(2)))

    repo = Repository.find(2)
    expect(repo.language).to eq("Ruby")
    expect(repo.enrichment_status).to eq("fetched")
  end

  it "does not resurrect an abandoned entity when it is seen again" do
    persister.call(normalize_all(payloads(1)))
    Repository.find(2).record_enrichment!(status: "abandoned", due_in: nil)
    described_class.new(run).call(normalize_all(payloads(2)))
    expect(Repository.find(2).enrichment_due_at).to be_nil
  end
end
