module Ingestion
  # Pure function: Hash -> Result. No I/O. Lets one bad event be rejected
  # without touching the other 99 on the page.
  class EventNormalizer
    Result = Struct.new(:ok, :attributes, :reason, :event_type, :github_event_id,
                        keyword_init: true) do
      def ok? = ok
    end

    PUSH = "PushEvent".freeze

    def self.call(raw) = new(raw).call

    def initialize(raw) = @raw = raw

    def call
      return reject(nil, "event_not_a_hash") unless @raw.is_a?(Hash)

      type = @raw["type"]
      id   = numeric_id(@raw["id"])
      return reject(type, "missing_or_non_numeric_event_id") if id.nil?
      return skip(type, id) unless type == PUSH

      payload = @raw["payload"]
      return reject(type, "payload_not_a_hash", id) unless payload.is_a?(Hash)

      actor = @raw["actor"]
      repo  = @raw["repo"]
      return reject(type, "missing_actor", id) unless actor.is_a?(Hash) && actor["id"]
      return reject(type, "missing_repo",  id) unless repo.is_a?(Hash)  && repo["id"]

      ref  = payload["ref"]
      head = payload["head"]
      return reject(type, "missing_ref",  id) if ref.blank?
      return reject(type, "missing_head", id) if head.blank?
      # Don't over-validate third-party data: accept an unexpected head format,
      # but refuse an absurd one that would only ever be corruption.
      return reject(type, "head_too_long", id) if head.to_s.length > 64

      Result.new(ok: true, event_type: type, github_event_id: id, attributes: {
        github_event_id: id,
        push_id:         payload["push_id"],
        ref:             ref,
        head_sha:        head,
        before_sha:      payload["before"],
        # size / distinct_size were removed from the public feed on 2025-10-07,
        # so these are nil against live data and populated only by legacy fixtures.
        commit_count:          payload["size"],
        distinct_commit_count: payload["distinct_size"],
        actor_id:        actor["id"],
        repository_id:   repo["id"],
        org_id:          @raw.dig("org", "id"),
        public:          @raw.fetch("public", true),
        event_created_at: parse_time(@raw["created_at"]),
        actor_attributes: {
          id: actor["id"], login: actor["login"], display_login: actor["display_login"],
          avatar_url: actor["avatar_url"], api_url: actor["url"]
        },
        # event repo.name is the FULL "owner/name", not the short name.
        repository_attributes: {
          id: repo["id"], full_name: repo["name"], api_url: repo["url"]
        }
      })
    end

    private

    def numeric_id(v) = v.to_s.match?(/\A\d+\z/) ? v.to_i : nil
    def parse_time(v) = (Time.zone.parse(v.to_s) rescue nil) || Time.current

    def skip(type, id)   = Result.new(ok: false, reason: "not_a_push_event", event_type: type, github_event_id: id)
    def reject(type, reason, id = nil) = Result.new(ok: false, reason: reason, event_type: type, github_event_id: id)
  end
end
