class FeedCursor < ApplicationRecord
  PUBLIC_EVENTS = "github_public_events".freeze

  def self.for_public_events
    find_or_create_by!(source: PUBLIC_EVENTS)
  end

  def due? = next_poll_at.nil? || next_poll_at <= Time.current
  def seconds_until_due = next_poll_at ? [ (next_poll_at - Time.current).ceil, 0 ].max : 0
end
