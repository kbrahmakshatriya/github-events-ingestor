class CreateIngestionRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :ingestion_runs do |t|
      t.datetime :started_at,  null: false
      t.datetime :finished_at
      t.string   :source,  null: false, default: "live"    # live | fixture
      t.string   :trigger, null: false, default: "scheduled" # scheduled | manual
      t.string   :status,  null: false, default: "running"
      # running | succeeded | not_modified | rate_limited | failed | skipped_locked
      t.integer  :http_status
      t.string   :request_etag
      t.string   :response_etag

      # A 304 fetches zero pages but still SPENDS one request (unauthenticated
      # conditional requests are not free). Keeping these distinct is what makes
      # the budget accounting auditable.
      t.integer :pages_fetched,      null: false, default: 0
      t.integer :http_requests_made, null: false, default: 0

      t.integer :events_seen,           null: false, default: 0
      t.integer :push_events_seen,      null: false, default: 0
      t.integer :push_events_persisted, null: false, default: 0
      t.integer :duplicates_skipped,    null: false, default: 0
      t.integer :malformed_skipped,     null: false, default: 0
      t.integer :other_types_skipped,   null: false, default: 0
      t.integer :actors_upserted,       null: false, default: 0
      t.integer :repositories_upserted, null: false, default: 0

      t.integer  :rate_limit_remaining
      t.datetime :rate_limit_reset_at
      t.integer  :duration_ms
      t.string   :error_class
      t.text     :error_message
      t.jsonb    :metadata, null: false, default: {}   # human-read; no GIN index

      t.timestamps
    end

    add_index :ingestion_runs, :started_at, order: { started_at: :desc }
    add_index :ingestion_runs, [ :status, :started_at ]
  end
end
