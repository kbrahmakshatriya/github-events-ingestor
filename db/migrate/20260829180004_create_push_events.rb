class CreatePushEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :push_events do |t|
      # THE idempotency key. GitHub types event `id` as a string, but every
      # observed value is numeric (~11 digits, max ~1.9e10 vs bigint's 9.2e18).
      # Non-numeric ids route to the malformed path and are logged; the original
      # string always survives in raw_events.payload.
      t.bigint :github_event_id, null: false

      t.bigint   :push_id                       # payload.push_id
      t.string   :ref,       null: false        # payload.ref
      t.string   :head_sha,  null: false        # payload.head
      t.string   :before_sha                    # payload.before
      # payload.size / distinct_size were REMOVED from the public feed on
      # 2025-10-07, so these are nullable and NULL against live data.
      t.integer  :commit_count
      t.integer  :distinct_commit_count

      t.bigint   :actor_id,      null: false
      t.bigint   :repository_id, null: false
      t.bigint   :org_id                        # event.org.id -- present on ~5%
      t.boolean  :public, null: false, default: true

      t.datetime :event_created_at, null: false # GitHub's clock (lags, non-monotonic)
      t.datetime :ingested_at,      null: false # our clock, first observation
      t.bigint   :ingestion_run_id

      t.timestamps
    end

    add_index :push_events, :github_event_id, unique: true,
              name: "index_push_events_on_github_event_id"
    add_index :push_events, [ :repository_id, :event_created_at ],
              order: { event_created_at: :desc }
    add_index :push_events, [ :actor_id, :event_created_at ],
              order: { event_created_at: :desc }
    add_index :push_events, :event_created_at, order: { event_created_at: :desc }
    # NON-unique: GitHub does not document push_id as a global identifier, and a
    # unique index GitHub can violate turns a duplicate into a 500. Indexed only
    # to satisfy "push identifier queryable without JSON parsing".
    add_index :push_events, :push_id
    add_index :push_events, :ingestion_run_id

    add_foreign_key :push_events, :actors,         column: :actor_id
    add_foreign_key :push_events, :repositories,   column: :repository_id
    add_foreign_key :push_events, :ingestion_runs, column: :ingestion_run_id,
                    on_delete: :nullify
  end
end
