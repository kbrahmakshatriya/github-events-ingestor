require "rails_helper"

# The only class that touches the network, so it is the only one whose bugs no
# other spec can catch. WebMock is the transport here, not just a net blocker.
RSpec.describe Github::HttpClient do
  subject(:client) { described_class.new }

  let(:api) { "https://api.github.com" }

  def stub_events(status: 200, body: [], headers: {})
    stub_request(:get, "#{api}/events")
      .with(query: hash_including({}))
      .to_return(status: status, body: body.to_json,
                 headers: { "Content-Type" => "application/json" }.merge(headers))
  end

  describe "#public_events" do
    it "parses the body and the rate-limit headers" do
      stub_events(body: [ { "id" => "1" } ], headers: rate_limit_headers(remaining: 42))

      response = client.public_events

      expect(response).to be_ok
      expect(response.body.first["id"]).to eq("1")
      expect(response.rate_limit.remaining).to eq(42)
    end

    it "sends If-None-Match when an ETag is supplied, and handles the 304" do
      stub = stub_request(:get, "#{api}/events")
             .with(query: hash_including({}), headers: { "If-None-Match" => 'W/"abc"' })
             .to_return(status: 304, body: "", headers: rate_limit_headers(remaining: 41))

      response = client.public_events(etag: 'W/"abc"')

      expect(response).to be_not_modified
      # The 304 still reports budget: unauthenticated conditional requests are charged.
      expect(response.rate_limit.remaining).to eq(41)
      expect(stub).to have_been_requested
    end

    it "omits If-None-Match entirely when no ETag is held" do
      stub = stub_request(:get, "#{api}/events")
             .with(query: hash_including({})) { |req| !req.headers.key?("If-None-Match") }
             .to_return(status: 200, body: "[]")

      client.public_events

      expect(stub).to have_been_requested
    end

    it "requests the configured page size -- 100 costs the same as 15" do
      stub = stub_request(:get, "#{api}/events")
             .with(query: hash_including("per_page" => "100"))
             .to_return(status: 200, body: "[]")

      client.public_events

      expect(stub).to have_been_requested
    end
  end

  describe "transient failures" do
    it "maps a timeout to TransientError so ActiveJob, not Faraday, owns the retry" do
      stub_request(:get, "#{api}/events").with(query: hash_including({})).to_timeout

      expect { client.public_events }.to raise_error(Github::TransientError)
    end

    it "maps a connection failure to TransientError" do
      stub_request(:get, "#{api}/events")
        .with(query: hash_including({})).to_raise(Faraday::ConnectionFailed)

      expect { client.public_events }.to raise_error(Github::TransientError)
    end

    it "does NOT retry internally -- a retry would spend budget the governor never sees" do
      stub = stub_request(:get, "#{api}/events").with(query: hash_including({})).to_timeout

      expect { client.public_events }.to raise_error(Github::TransientError)
      expect(stub).to have_been_requested.once
    end
  end

  describe "malformed responses" do
    it "returns a nil body rather than raising on unparseable JSON" do
      stub_request(:get, "#{api}/events").with(query: hash_including({}))
        .to_return(status: 200, body: "<html>nope</html>")

      response = client.public_events

      expect(response).to be_ok
      expect(response.body).to be_nil
    end

    it "returns a nil body on an empty response" do
      stub_request(:get, "#{api}/events").with(query: hash_including({}))
        .to_return(status: 200, body: "")

      expect(client.public_events.body).to be_nil
    end

    it "surfaces a 403 with its throttle headers instead of raising" do
      stub_request(:get, "#{api}/events").with(query: hash_including({}))
        .to_return(status: 403, body: "{}",
                   headers: rate_limit_headers(remaining: 0).merge("retry-after" => "60"))

      response = client.public_events

      expect(response.status).to eq(403)
      expect(response).to be_throttled
    end
  end

  describe "#search" do
    # CLAUDE.md lists this as non-negotiable: OR-joined qualifiers answer 422
    # ("Logical operators only apply to text, not to qualifiers").
    it "joins repo qualifiers with SPACES, never with OR" do
      stub = stub_request(:get, "#{api}/search/repositories")
             .with(query: hash_including("q" => "repo:a/b repo:c/d"))
             .to_return(status: 200, body: { "items" => [] }.to_json)

      client.search(:repository, [ "a/b", "c/d" ])

      expect(stub).to have_been_requested
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.first.uri.to_s)
        .not_to include("OR")
    end

    it "asks for exactly as many results as identifiers sent" do
      stub = stub_request(:get, "#{api}/search/repositories")
             .with(query: hash_including("per_page" => "3"))
             .to_return(status: 200, body: { "items" => [] }.to_json)

      client.search(:repository, %w[a/b c/d e/f])

      expect(stub).to have_been_requested
    end

    it "targets the users endpoint with a user qualifier" do
      stub = stub_request(:get, "#{api}/search/users")
             .with(query: hash_including("q" => "user:octocat"))
             .to_return(status: 200, body: { "items" => [] }.to_json)

      client.search(:user, [ "octocat" ])

      expect(stub).to have_been_requested
    end
  end

  describe "#user" do
    it "fetches by durable numeric id, sidestepping logins like dependabot[bot]" do
      stub = stub_request(:get, "#{api}/user/583231")
             .to_return(status: 200, body: { "id" => 583231 }.to_json)

      expect(client.user(583231).body["id"]).to eq(583231)
      expect(stub).to have_been_requested
    end

    it "accepts a full URL as given" do
      stub = stub_request(:get, "#{api}/user/42").to_return(status: 200, body: "{}")

      client.user("#{api}/user/42")

      expect(stub).to have_been_requested
    end
  end

  it "identifies itself with a User-Agent -- GitHub 403s anonymous clients" do
    stub = stub_request(:get, "#{api}/events")
           .with(query: hash_including({}),
                 headers: { "User-Agent" => Github.config.user_agent })
           .to_return(status: 200, body: "[]")

    client.public_events

    expect(stub).to have_been_requested
  end
end
