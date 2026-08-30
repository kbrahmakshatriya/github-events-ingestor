module Ingestion
  # Three phases, and the ordering is load-bearing:
  #   1. upsert entity IDENTITY only (satisfies FKs, never touches counters)
  #   2. insert_all events with `returning:` -> only genuinely NEW rows come back
  #   3. bump seen_count from phase 2's result ONLY
  # Driving phase 3 from `returning:` is what makes the counter idempotent: the
  # naive `seen_count + 1` in phase 1 double-counts on replay and silently
  # corrupts enrichment priority.
  class Persister
    Result = Struct.new(:inserted, :duplicates, :actors_upserted, :repositories_upserted,
                        keyword_init: true)

    def initialize(run) = @run = run

    def call(normalized)
      return Result.new(inserted: 0, duplicates: 0, actors_upserted: 0, repositories_upserted: 0) if normalized.empty?

      now = Time.current
      PushEvent.transaction do
        actors = upsert_actors(normalized, now)
        repos  = upsert_repositories(normalized, now)
        inserted = insert_events(normalized, now)
        bump_activity(inserted, now)
        Result.new(inserted: inserted.size, duplicates: normalized.size - inserted.size,
                   actors_upserted: actors, repositories_upserted: repos)
      end
    end

    private

    # `uniq_by` is REQUIRED: Postgres ON CONFLICT DO UPDATE cannot affect the
    # same row twice (SQLSTATE 21000). A 100-event page holds ~98 distinct repos,
    # so a routine page has collisions.
    def upsert_actors(normalized, now)
      rows = normalized.map { |n| n.attributes[:actor_attributes] }
                       .uniq { |a| a[:id] }
                       .map { |a| a.merge(first_seen_at: now, last_seen_at: now,
                                          enrichment_due_at: now, created_at: now, updated_at: now) }
      return 0 if rows.empty?
      Actor.upsert_all(rows, unique_by: :id,
                       update_only: %i[login display_login avatar_url api_url]).length
    end

    def upsert_repositories(normalized, now)
      rows = normalized.map { |n| n.attributes[:repository_attributes] }
                       .uniq { |r| r[:id] }
                       .map { |r| r.merge(first_seen_at: now, last_seen_at: now,
                                          enrichment_due_at: now, created_at: now, updated_at: now) }
      return 0 if rows.empty?
      Repository.upsert_all(rows, unique_by: :id,
                            update_only: %i[full_name api_url]).length
    end

    # ON CONFLICT DO NOTHING: events are immutable, so a replay must SKIP rather
    # than overwrite -- overwriting would destroy ingested_at/ingestion_run_id,
    # the "when did we first observe this" provenance. Re-deriving after a parser
    # fix is an explicit backfill from raw_events, not a silent side effect.
    def insert_events(normalized, now)
      rows = normalized.map do |n|
        n.attributes.except(:actor_attributes, :repository_attributes)
         .merge(ingested_at: now, ingestion_run_id: @run&.id, created_at: now, updated_at: now)
      end.uniq { |r| r[:github_event_id] }

      PushEvent.insert_all(rows, unique_by: :index_push_events_on_github_event_id,
                           returning: %i[github_event_id actor_id repository_id]).to_a
    end

    def bump_activity(inserted, now)
      return if inserted.empty?
      tally(inserted, "actor_id").each  { |id, n| bump(Actor, id, n, now) }
      tally(inserted, "repository_id").each { |id, n| bump(Repository, id, n, now) }
    end

    def tally(rows, key) = rows.group_by { |r| r[key] }.transform_values(&:size)

    # COALESCE keeps an existing schedule (re-sighting must not reset it), and
    # the status guard stops a sighting resurrecting an abandoned entity.
    def bump(klass, id, count, now)
      klass.where(id: id).where.not(enrichment_status: "abandoned").update_all([ <<~SQL, count, now, now, now ])
        seen_count = seen_count + ?,
        last_seen_at = GREATEST(last_seen_at, ?),
        enrichment_due_at = COALESCE(enrichment_due_at, ?),
        updated_at = ?
      SQL
    end
  end
end
