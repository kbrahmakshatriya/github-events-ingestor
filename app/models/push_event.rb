class PushEvent < ApplicationRecord
  belongs_to :actor
  belongs_to :repository
  belongs_to :ingestion_run, optional: true

  # No FK: raw_events is pruned on its own retention clock while these rows are
  # kept, so the association is by shared natural key.
  has_one :raw_event, primary_key: :github_event_id, foreign_key: :github_event_id,
          inverse_of: :push_event, dependent: nil

  scope :recent, -> { order(event_created_at: :desc) }
end
