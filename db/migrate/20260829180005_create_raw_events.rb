class CreateRawEvents < ActiveRecord::Migration[8.1]
  def change
    # Separate table, not a jsonb column on push_events. Payloads average ~635
    # bytes -- under Postgres' ~2KB TOAST threshold, so they would sit inline and
    # bloat scans of the table analysts query. Separating it also allows pruning
    # raw on its own clock, and doubles as a replay log for parser fixes.
    create_table :raw_events do |t|
      t.bigint   :github_event_id, null: false
      t.string   :event_type,      null: false
      t.jsonb    :payload,         null: false  # the ENTIRE event object, verbatim
      t.integer  :payload_bytes,   null: false
      t.string   :status,          null: false, default: "accepted" # accepted | rejected
      t.string   :rejection_reason
      t.integer  :ingest_schema_version, null: false, default: 1
      t.datetime :received_at,     null: false
      t.bigint   :ingestion_run_id

      t.timestamps
    end

    add_index :raw_events, :github_event_id, unique: true
    add_index :raw_events, :received_at, order: { received_at: :desc } # retention pruning
    add_index :raw_events, :status
    # NO GIN index on payload: it is accessed by github_event_id for audit and
    # replay. A GIN index costs 30-50% of table size and slows the highest-volume
    # insert path to serve queries nobody has written. One migration away if needed.
    #
    # NO foreign key to push_events: a FK would block pruning raw rows while
    # structured rows remain -- which is precisely the capability being built.
    # The absence is intentional, not an oversight.
  end
end
