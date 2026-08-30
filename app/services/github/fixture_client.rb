module Github
  # Deterministic transport. Returns synthetic rate-limit headers too, so the
  # governor genuinely grants/denies/backs off in fixture mode with zero network.
  class FixtureClient
    ROOT = Rails.root.join("db/fixtures/github")

    def initialize(scenario: nil)
      @scenario = scenario || load_scenario
      @calls = Hash.new(0)
      @budget = { "core" => 60, "search" => 10 }
    end

    def public_events(etag: nil, per_page: nil, page: 1)
      step = next_step("events")
      # Honour conditional requests: if the scenario's etag matches what the
      # caller sent, answer 304 -- and still charge budget, because an
      # unauthenticated 304 is not free.
      if step["etag"].present? && etag.present? && step["etag"] == etag
        return respond(304, nil, "core", etag: step["etag"], poll_interval: 60)
      end
      respond(step.fetch("status", 200), body_for(step), "core",
              etag: step["etag"], poll_interval: 60, retry_after: step["retry_after"])
    end

    # Reserved id that always 404s, so the not_found path stays demonstrable.
    MISSING_USER_ID = 999_999_999

    def user(id_or_url)
      id = id_or_url.to_s.split("/").last
      return respond(404, { "message" => "Not Found" }, "core") if id.to_i == MISSING_USER_ID
      body = read("users/#{id}.json") || synthetic_user(id)
      respond(200, body, "core")
    end

    def repository(full_name)
      body = read("repos/#{full_name.tr('/', '_')}.json") || synthetic_repo(full_name)
      respond(200, body, "core")
    end

    def search(entity_type, identifiers)
      file = entity_type == :repository ? "search_repositories.json" : "search_users.json"
      data = read(file) || { "total_count" => 0, "items" => [] }
      wanted = identifiers.map(&:to_s)
      recorded = data.fetch("items", []).index_by { |i| i["full_name"] || i["login"] }
      # Synthesize anything not in the recorded corpus so fixture mode exercises
      # the happy path at realistic batch sizes, not just the 10 recorded rows.
      items = wanted.map do |w|
        recorded[w] || (entity_type == :repository ? synthetic_repo(w) : synthetic_user(w))
      end
      respond(200, { "total_count" => items.size, "items" => items }, "search")
    end

    def rate_limit
      # Free, exactly as the live endpoint is.
      Response.new(status: 200, url: "fixture:/rate_limit", duration_ms: 0,
                   body: { "resources" => { "core" => { "limit" => 60, "remaining" => @budget["core"] },
                                            "search" => { "limit" => 10, "remaining" => @budget["search"] } } },
                   rate_limit: RateLimitSnapshot.new)
    end

    private

    # Deterministic from the identifier, so runs are reproducible.
    def synthetic_user(id_or_login)
      id = id_or_login.to_s.match?(/\A\d+\z/) ? id_or_login.to_i : Zlib.crc32(id_or_login.to_s)
      { "id" => id, "login" => "user-#{id}", "node_id" => "U_#{id}", "type" => "User",
        "site_admin" => false, "name" => "Fixture User #{id}", "company" => nil,
        "blog" => "", "location" => "Fixtureville", "bio" => nil,
        "public_repos" => id % 50, "public_gists" => id % 7,
        "followers" => id % 500, "following" => id % 20,
        "html_url" => "https://github.com/user-#{id}",
        "created_at" => "2020-01-01T00:00:00Z", "updated_at" => "2026-01-01T00:00:00Z" }
    end

    def synthetic_repo(full_name)
      # Use the REAL id when we know it. Production code validates search
      # results by immutable id, so a fixture inventing one would be correctly
      # rejected -- the fixture must be consistent, not the validation lenient.
      id = (Repository.where(full_name: full_name).pick(:id) rescue nil) || Zlib.crc32(full_name.to_s)
      owner, name = full_name.to_s.split("/", 2)
      { "id" => id, "name" => name, "full_name" => full_name, "node_id" => "R_#{id}",
        "owner" => { "login" => owner, "id" => Zlib.crc32(owner.to_s) },
        "description" => "Fixture repository #{full_name}", "private" => false,
        "fork" => id.even?, "archived" => false, "disabled" => false,
        "language" => %w[Ruby Python JavaScript Go].fetch(id % 4),
        "default_branch" => "main", "visibility" => "public",
        "license" => { "key" => "mit" },
        "stargazers_count" => id % 1000, "watchers_count" => id % 1000,
        "forks_count" => id % 100, "open_issues_count" => id % 30,
        "size" => id % 5000, "topics" => [],
        "html_url" => "https://github.com/#{full_name}",
        "created_at" => "2021-01-01T00:00:00Z", "updated_at" => "2026-01-01T00:00:00Z",
        "pushed_at" => "2026-08-01T00:00:00Z" }
    end

    def load_scenario
      path = ROOT.join("scenario.yml")
      path.exist? ? YAML.load_file(path) : { "events" => [ { "file" => "events_page_1.json" } ] }
    end

    def next_step(key)
      steps = Array(@scenario[key]).presence || [ { "file" => "events_page_1.json" } ]
      step = steps[@calls[key] % steps.length]
      @calls[key] += 1
      step
    end

    def body_for(step) = step["file"] ? read(step["file"]) : nil

    def read(rel)
      path = ROOT.join(rel)
      path.exist? ? JSON.parse(path.read) : nil
    end

    def respond_file(rel, bucket)
      body = read(rel)
      body ? respond(200, body, bucket) : respond(404, { "message" => "Not Found" }, bucket)
    end

    # Every fixture response spends synthetic budget, including 304s and errors.
    def respond(status, body, bucket, etag: nil, poll_interval: nil, retry_after: nil)
      limit = bucket == "search" ? 10 : 60
      @budget[bucket] = [ @budget[bucket] - 1, 0 ].max
      headers = {
        "x-ratelimit-limit" => limit.to_s,
        "x-ratelimit-remaining" => @budget[bucket].to_s,
        "x-ratelimit-used" => (limit - @budget[bucket]).to_s,
        "x-ratelimit-reset" => (Time.current + (bucket == "search" ? 60 : 3600)).to_i.to_s,
        "x-ratelimit-resource" => bucket
      }
      headers["retry-after"] = retry_after.to_s if retry_after
      Response.new(status: status, body: body, etag: etag, poll_interval: poll_interval,
                   url: "fixture://api.github.com", duration_ms: 1,
                   rate_limit: RateLimitSnapshot.new(headers: headers, status: status))
    end
  end
end
