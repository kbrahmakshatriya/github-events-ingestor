require "rails_helper"

RSpec.describe RateLimit::Governor do
  subject(:governor) { described_class.new(RateLimitState::CORE) }
  let(:state) { RateLimitState.for!(RateLimitState::CORE) }

  it "grants while budget remains and reserves in flight" do
    state.update!(remaining: 60)
    expect(governor.acquire(purpose: :poll)).to be_granted
    expect(state.reload.in_flight).to eq(1)
  end

  it "denies with a retry_at instead of raising when the floor is hit" do
    state.update!(remaining: 2, reset_at: 30.minutes.from_now)
    decision = governor.acquire(purpose: :poll)
    expect(decision).not_to be_granted
    expect(decision.reason).to eq(:budget_floor)
    expect(decision.retry_at).to be_present
  end

  it "denies while backing off" do
    state.update!(remaining: 60, blocked_until: 10.minutes.from_now)
    expect(governor.acquire(purpose: :poll).reason).to eq(:backing_off)
  end

  it "rolls the window and clears leaked in_flight once reset passes" do
    state.update!(remaining: 0, in_flight: 3, reset_at: 1.second.ago)
    governor.acquire(purpose: :poll)
    expect(state.reload.remaining).to eq(60)
  end

  describe "#observe!" do
    it "takes GitHub's headers as authoritative" do
      governor.acquire(purpose: :poll)
      governor.observe!(Github::RateLimitSnapshot.new(headers: rate_limit_headers(remaining: 17), status: 200))
      expect(state.reload).to have_attributes(remaining: 17, in_flight: 0)
    end

    # The documented "304s are free" carve-out applies only to AUTHORIZED
    # requests. Unauthenticated 304s cost a request -- measured. Do not
    # "optimize" this away.
    it "debits a 304 exactly like a 200" do
      governor.acquire(purpose: :poll)
      governor.observe!(Github::RateLimitSnapshot.new(headers: rate_limit_headers(remaining: 41), status: 304))
      expect(state.reload.remaining).to eq(41)
    end

    it "sets blocked_until from Retry-After on a throttle" do
      governor.acquire(purpose: :poll)
      governor.observe!(Github::RateLimitSnapshot.new(
        headers: rate_limit_headers(remaining: 0, extra: { "retry-after" => "120" }), status: 403))
      expect(state.reload.blocked_until).to be_within(5.seconds).of(120.seconds.from_now)
      expect(state.consecutive_throttles).to eq(1)
    end
  end

  it "releases the reservation when a request dies without headers" do
    governor.acquire(purpose: :poll)
    expect { governor.release! }.to change { state.reload.in_flight }.from(1).to(0)
  end
end
