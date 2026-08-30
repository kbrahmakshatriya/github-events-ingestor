require "rails_helper"

# The four endpoints the README tells a reviewer to check. Untested until now.
RSpec.describe "the operator API" do
  def json = JSON.parse(response.body)

  def create_event(github_event_id:, repo: "acme/widget", login: "octocat")
    r = Repository.create!(id: 100 + github_event_id, full_name: repo, seen_count: 1,
                           first_seen_at: Time.current, last_seen_at: Time.current)
    a = Actor.create!(id: 200 + github_event_id, login: login, seen_count: 1,
                      first_seen_at: Time.current, last_seen_at: Time.current)
    PushEvent.create!(github_event_id: github_event_id, push_id: 900 + github_event_id,
                      ref: "refs/heads/main", head_sha: "a" * 40, before_sha: "b" * 40,
                      repository: r, actor: a,
                      event_created_at: Time.current, ingested_at: Time.current)
  end

  describe "GET /health" do
    it "reports ok when the database answers" do
      get "/health"

      expect(response).to have_http_status(:ok)
      expect(json).to include("status" => "ok", "checks" => { "database" => true })
    end

    # A health probe that could spend rate-limit budget would be a liability:
    # compose hits this every 5 seconds.
    it "never touches the GitHub client" do
      expect(Github).not_to receive(:client)

      get "/health"

      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /stats" do
    it "summarises counts, budget, feed state and recent runs" do
      create_event(github_event_id: 1)

      get "/stats"

      expect(response).to have_http_status(:ok)
      expect(json["push_events"]).to eq(1)
      expect(json["budget"]).to include("core", "search")
      expect(json["feed"]).to include("next_poll_at", "last_status")
      expect(json).to include("recent_runs", "actors", "repositories", "raw_events")
    end

    it "is also the root route" do
      get "/"

      expect(response).to have_http_status(:ok)
      expect(json).to include("push_events")
    end
  end

  describe "GET /push_events" do
    it "lists events with their joined repo and actor" do
      create_event(github_event_id: 1)

      get "/push_events"

      expect(json["count"]).to eq(1)
      expect(json["push_events"].first)
        .to include("github_event_id" => 1, "ref" => "refs/heads/main",
                    "repo_full_name" => "acme/widget", "actor_login" => "octocat")
    end

    it "filters by repository" do
      create_event(github_event_id: 1, repo: "acme/one")
      create_event(github_event_id: 2, repo: "acme/two")

      get "/push_events", params: { repo: "acme/two" }

      expect(json["count"]).to eq(1)
      expect(json["push_events"].first["github_event_id"]).to eq(2)
    end

    it "filters by actor" do
      create_event(github_event_id: 1, login: "alice")
      create_event(github_event_id: 2, login: "bob")

      get "/push_events", params: { actor: "bob" }

      expect(json["count"]).to eq(1)
    end

    it "clamps an absurd limit rather than trying to serve it" do
      create_event(github_event_id: 1)

      get "/push_events", params: { limit: 99_999 }

      expect(response).to have_http_status(:ok)
      expect(json["count"]).to eq(1)
    end

    it "treats a junk limit as the minimum instead of erroring" do
      create_event(github_event_id: 1)

      get "/push_events", params: { limit: "not-a-number" }

      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /push_events/:github_event_id" do
    it "returns structured columns AND the raw payload side by side" do
      event = create_event(github_event_id: 42)
      RawEvent.create!(github_event_id: 42, event_type: "PushEvent",
                       payload: { "id" => "42", "type" => "PushEvent" },
                       payload_bytes: 30, received_at: Time.current)

      get "/push_events/#{event.github_event_id}"

      expect(response).to have_http_status(:ok)
      expect(json["push_event"]).to include("github_event_id" => 42, "before_sha" => "b" * 40)
      expect(json["raw_payload"]).to include("type" => "PushEvent")
    end

    it "404s cleanly for an unknown id" do
      get "/push_events/999999"

      expect(response).to have_http_status(:not_found)
      expect(json).to eq("error" => "not_found")
    end

    it "still returns the structured row when the raw payload has been pruned" do
      event = create_event(github_event_id: 7)

      get "/push_events/#{event.github_event_id}"

      expect(response).to have_http_status(:ok)
      expect(json["raw_payload"]).to be_nil
    end
  end
end
