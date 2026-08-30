require "rails_helper"

RSpec.describe Enrichment::Claim do
  def repo(id, seen:, due: Time.current)
    Repository.create!(id: id, full_name: "o/r#{id}", seen_count: seen,
                       enrichment_due_at: due, first_seen_at: Time.current,
                       last_seen_at: Time.current)
  end

  it "prioritises by seen_count -- the scarce request goes to the most-referenced entity" do
    repo(1, seen: 1); repo(2, seen: 99); repo(3, seen: 50)
    expect(described_class.call(Repository, 2).map(&:id)).to eq([ 2, 3 ])
  end

  it "respects the budget limit" do
    3.times { |i| repo(i + 1, seen: i) }
    expect(described_class.call(Repository, 1).size).to eq(1)
  end

  it "claims nothing when the budget is zero" do
    repo(1, seen: 1)
    expect(described_class.call(Repository, 0)).to be_empty
  end

  # The lease IS the in-flight guard, and because it expires there is no
  # orphan-cleanup job and no "stuck in processing" state.
  it "leases claimed rows so an immediate second claim returns nothing" do
    repo(1, seen: 1)
    expect(described_class.call(Repository, 5).size).to eq(1)
    expect(described_class.call(Repository, 5)).to be_empty
  end

  it "sets a bounded lease rather than an in-flight flag" do
    repo(1, seen: 1)
    claimed = described_class.call(Repository, 5).sole
    expect(claimed.reload.enrichment_due_at)
      .to be_within(1.minute).of(described_class::LEASE.from_now)
  end

  it "makes a crashed worker's rows claimable again once the lease expires" do
    r = repo(1, seen: 1)
    described_class.call(Repository, 5)
    expect(described_class.call(Repository, 5)).to be_empty

    # Simulate the lease elapsing. No orphan-cleanup job is involved: expiry
    # alone is what recovers work from a killed worker.
    r.update!(enrichment_due_at: 1.minute.ago)
    expect(described_class.call(Repository, 5).size).to eq(1)
  end

  it "never claims an abandoned entity (due_at IS NULL)" do
    repo(1, seen: 1, due: nil)
    expect(described_class.call(Repository, 5)).to be_empty
  end

  it "does not claim an entity whose TTL has not elapsed" do
    repo(1, seen: 1, due: 3.hours.from_now)
    expect(described_class.call(Repository, 5)).to be_empty
  end
end
