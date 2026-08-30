require "rails_helper"

# Drives a full cycle through a scripted transport. The point of every example
# below is the same: NO exception escapes, and the run is always recorded.
RSpec.describe Ingestion::PollRunner do
  # ScriptedClient lives in spec/support/scripted_client.rb.

  def response(status:, body: nil, headers: {}, etag: nil, poll_interval: 60)
    Github::Response.new(status: status, body: body, etag: etag, poll_interval: poll_interval,
                         rate_limit: Github::RateLimitSnapshot.new(headers: headers, status: status))
  end

  def events(n, start: 5000) = (0...n).map { |i| build_push_event_payload(id: start + i, repo_id: 100 + i, actor_id: 200 + i) }

  def run_with(*responses)
    described_class.new(client: ScriptedClient.new(responses), trigger: "manual").call
  end

  before { FeedCursor.for_public_events.update!(next_poll_at: 1.minute.ago) }

  it "ingests a page, keeping only PushEvents" do
    body = events(3) + [ build_push_event_payload(id: 9001, type: "WatchEvent") ]
    run = run_with(response(status: 200, body: body, headers: rate_limit_headers, etag: 'W/"abc"'))

    expect(run.status).to eq("succeeded")
    expect(run).to have_attributes(events_seen: 4, push_events_seen: 3,
                                   push_events_persisted: 3, other_types_skipped: 1)
    expect(PushEvent.count).to eq(3)
  end

  it "stores raw payloads alongside the structured row" do
    run_with(response(status: 200, body: events(1), headers: rate_limit_headers))
    raw = RawEvent.sole
    expect(raw.payload["type"]).to eq("PushEvent")
    expect(PushEvent.sole.raw_event).to eq(raw)
  end

  it "persists the ETag so the next request is conditional" do
    run_with(response(status: 200, body: events(1), headers: rate_limit_headers, etag: 'W/"tag1"'))
    # Weak validators must round-trip verbatim -- stripping W/ breaks revalidation.
    expect(FeedCursor.for_public_events.etag).to eq('W/"tag1"')
  end

  it "records duplicates instead of inserting on replay" do
    body = events(3)
    run_with(response(status: 200, body: body, headers: rate_limit_headers))
    FeedCursor.for_public_events.update!(next_poll_at: 1.minute.ago)
    second = run_with(response(status: 200, body: body, headers: rate_limit_headers))

    expect(second).to have_attributes(push_events_persisted: 0, duplicates_skipped: 3)
    expect(PushEvent.count).to eq(3)
  end

  it "handles 304 without writing events -- and still counts the request" do
    run = run_with(response(status: 304, headers: rate_limit_headers(remaining: 49)))
    expect(run.status).to eq("not_modified")
    expect(run.http_requests_made).to eq(1)
    expect(PushEvent.count).to eq(0)
  end

  describe "rate limiting" do
    it "defers instead of retrying, and makes ZERO further requests" do
      client = ScriptedClient.new([ response(status: 403,
        headers: rate_limit_headers(remaining: 0, extra: { "retry-after" => "60" })) ])
      run = described_class.new(client: client, trigger: "manual").call

      expect(run.status).to eq("rate_limited")
      expect(client.calls).to eq(1)
      expect(FeedCursor.for_public_events.next_poll_at).to be > Time.current
    end

    it "short-circuits the next poll with no HTTP call at all" do
      RateLimitState.for!(RateLimitState::CORE).update!(blocked_until: 10.minutes.from_now)
      client = ScriptedClient.new([])
      described_class.new(client: client, trigger: "manual").call
      expect(client.calls).to eq(0)   # the proof there is no crash-loop
    end
  end

  it "skips one malformed event and persists the rest of the page" do
    body = events(3) + [ build_push_event_payload(id: 8001).merge("payload" => "not-a-hash") ]
    run = run_with(response(status: 200, body: body, headers: rate_limit_headers))

    expect(run.status).to eq("succeeded")
    expect(run).to have_attributes(push_events_persisted: 3, malformed_skipped: 1)
    # Audit matters most exactly when parsing failed.
    expect(RawEvent.rejected.sole.rejection_reason).to eq("payload_not_a_hash")
  end

  # Regression: these were keyed by a parsed id, so the events whose ids failed
  # to parse -- precisely the ones audit needs -- were silently dropped.
  it "retains malformed events even when their id could not be parsed" do
    body = events(1) +
           [ build_push_event_payload(id: 1).merge("id" => "not-a-number"), "total garbage" ]
    run = run_with(response(status: 200, body: body, headers: rate_limit_headers))

    expect(run).to have_attributes(push_events_persisted: 1, malformed_skipped: 2)

    anonymous = RawEvent.where(github_event_id: nil)
    expect(anonymous.count).to eq(2)
    expect(anonymous.pluck(:rejection_reason))
      .to contain_exactly("missing_or_non_numeric_event_id", "event_not_a_hash")
    expect(anonymous.map(&:payload)).to include("total garbage")
  end

  it "keeps every id-less event rather than collapsing them into one row" do
    body = [ "garbage one", "garbage two", "garbage three" ]
    run_with(response(status: 200, body: body, headers: rate_limit_headers))

    expect(RawEvent.where(github_event_id: nil).count).to eq(3)
  end

  it "still de-duplicates the events that DO have ids" do
    body = events(1) + events(1)   # the same event twice on one page
    run_with(response(status: 200, body: body, headers: rate_limit_headers))

    expect(RawEvent.count).to eq(1)
  end

  it "records a failure without raising when the body is not an array" do
    run = run_with(response(status: 200, body: { "message" => "Not Found" }, headers: rate_limit_headers))
    expect(run.status).to eq("failed")
    expect(FeedCursor.for_public_events.consecutive_failures).to eq(1)
  end

  it "does not poll before the interval has elapsed, and makes no request" do
    FeedCursor.for_public_events.update!(next_poll_at: 10.minutes.from_now)
    client = ScriptedClient.new([])
    expect(described_class.new(client: client, trigger: "manual").call).to be_nil
    expect(client.calls).to eq(0)
  end

  it "backs off progressively on a transient error rather than crash-looping" do
    client = Class.new(ScriptedClient) do
      def public_events(**) = raise(Github::TransientError, "timeout")
    end.new([])
    run = described_class.new(client: client, trigger: "manual").call

    expect(run.status).to eq("failed")
    expect(FeedCursor.for_public_events.next_poll_at).to be > Time.current
  end
end
