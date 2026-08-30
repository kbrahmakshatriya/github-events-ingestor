class CreateFeedCursors < ActiveRecord::Migration[8.1]
  def change
    # Poll scheduling + conditional-request state.
    #
    # No high-water-mark cursor on purpose: /events is unordered by BOTH id and
    # created_at (one page spanned ids 14.0e9..19.4e9 and 37 hours, scrambled)
    # and has no `since` param, so `WHERE id > last_seen` would silently drop
    # events. The unique index on push_events.github_event_id is the cursor.
    create_table :feed_cursors do |t|
      t.string   :source, null: false            # e.g. "github_public_events"
      t.string   :etag
      t.string   :last_modified
      t.integer  :poll_interval_seconds          # from the x-poll-interval header
      t.datetime :next_poll_at
      t.datetime :last_polled_at
      t.datetime :last_success_at
      t.integer  :last_status
      t.integer  :consecutive_failures, null: false, default: 0

      t.timestamps
    end

    add_index :feed_cursors, :source, unique: true
  end
end
