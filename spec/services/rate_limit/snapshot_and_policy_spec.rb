require "rails_helper"

RSpec.describe Github::RateLimitSnapshot do
  it "parses the rate-limit headers" do
    s = described_class.new(headers: rate_limit_headers(remaining: 42), status: 200)
    expect([ s.limit, s.remaining, s.used ]).to eq([ 60, 42, 18 ])
    expect(s.reset_at).to be_within(5.seconds).of(1.hour.from_now)
  end

  it "returns nils rather than raising when headers are absent" do
    s = described_class.new(headers: {}, status: 200)
    expect([ s.limit, s.remaining, s.reset_at ]).to all(be_nil)
    expect(s).not_to be_present
  end

  it "treats garbage values as unknown rather than raising" do
    s = described_class.new(headers: { "x-ratelimit-remaining" => "abc", "x-ratelimit-reset" => "!!" })
    expect([ s.remaining, s.reset_at ]).to all(be_nil)
  end

  it "detects throttling on 403 AND 429 with remaining=0" do
    [ 403, 429 ].each do |code|
      s = described_class.new(headers: rate_limit_headers(remaining: 0), status: code)
      expect(s).to be_throttled
    end
  end

  it "honours Retry-After over the reset header" do
    s = described_class.new(headers: rate_limit_headers(extra: { "retry-after" => "60" }), status: 403)
    expect(s).to be_throttled
    expect(s.retry_at).to be_within(5.seconds).of(60.seconds.from_now)
  end

  it "is not throttled on a normal 200" do
    expect(described_class.new(headers: rate_limit_headers, status: 200)).not_to be_throttled
  end
end

RSpec.describe RateLimit::BudgetPolicy do
  let(:core) { RateLimitState.for!(RateLimitState::CORE) }

  it "reserves poll headroom so enrichment can never starve the poller" do
    core.update!(remaining: 60)
    expect(described_class.available_for(:poll, core)).to be > described_class.available_for(:enrich, core)
  end

  it "returns 0, never negative, when the budget is spent" do
    core.update!(remaining: 1)
    expect(described_class.available_for(:enrich, core)).to eq(0)
  end

  it "returns 0 while backing off, regardless of remaining" do
    core.update!(remaining: 60, blocked_until: 5.minutes.from_now)
    expect(described_class.available_for(:poll, core)).to eq(0)
  end

  it "treats an expired window as refreshed" do
    core.update!(remaining: 0, reset_at: 1.minute.ago)
    expect(described_class.available_for(:poll, core)).to eq(60 - core.reserve)
  end

  it "keeps the shipped core configuration feasible" do
    expect(described_class.core_config_feasible?).to be true
  end
end
