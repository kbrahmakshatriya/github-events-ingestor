class AllowUnidentifiableRawEvents < ActiveRecord::Migration[8.1]
  # An event rejected before its id could be parsed (`event_not_a_hash`,
  # `missing_or_non_numeric_event_id`) is exactly the payload audit cares about
  # most -- and it has no id to key on. Make the id optional and scope
  # uniqueness to the rows that actually have one, so those payloads survive.
  def up
    change_column_null :raw_events, :github_event_id, true

    remove_index :raw_events, name: "index_raw_events_on_github_event_id"
    add_index :raw_events, :github_event_id, unique: true,
              where: "github_event_id IS NOT NULL",
              name: "index_raw_events_on_github_event_id"
  end

  def down
    # Unidentifiable rows cannot satisfy the NOT NULL constraint; drop them.
    execute "DELETE FROM raw_events WHERE github_event_id IS NULL"

    remove_index :raw_events, name: "index_raw_events_on_github_event_id"
    add_index :raw_events, :github_event_id, unique: true,
              name: "index_raw_events_on_github_event_id"

    change_column_null :raw_events, :github_event_id, false
  end
end
