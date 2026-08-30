# Plain builders instead of factory_bot: natural primary keys make factories
# more ceremony than value here.
module Builders
  def build_push_event_payload(id:, actor_id: 1, repo_id: 2, repo_name: "acme/widget",
                               push_id: 99, ref: "refs/heads/main", head: "a" * 40,
                               before: "b" * 40, type: "PushEvent", extra: {})
    {
      "id" => id.to_s, "type" => type,
      "actor" => { "id" => actor_id, "login" => "user#{actor_id}",
                   "display_login" => "user#{actor_id}",
                   "avatar_url" => "https://avatars.example/#{actor_id}",
                   "url" => "https://api.github.com/users/user#{actor_id}" },
      "repo" => { "id" => repo_id, "name" => repo_name,
                  "url" => "https://api.github.com/repos/#{repo_name}" },
      "payload" => { "repository_id" => repo_id, "push_id" => push_id,
                     "ref" => ref, "head" => head, "before" => before },
      "public" => true, "created_at" => "2026-08-29T12:00:00Z"
    }.deep_merge(extra)
  end

  def normalize_all(raws)
    raws.map { |r| Ingestion::EventNormalizer.call(r) }.select(&:ok?)
  end

  def rate_limit_headers(remaining: 50, limit: 60, resource: "core", reset_in: 3600, extra: {})
    { "x-ratelimit-limit" => limit.to_s, "x-ratelimit-remaining" => remaining.to_s,
      "x-ratelimit-used" => (limit - remaining).to_s,
      "x-ratelimit-reset" => (Time.current + reset_in).to_i.to_s,
      "x-ratelimit-resource" => resource }.merge(extra)
  end
end
