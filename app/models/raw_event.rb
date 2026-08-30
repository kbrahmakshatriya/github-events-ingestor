class RawEvent < ApplicationRecord
  belongs_to :ingestion_run, optional: true
  has_one :push_event, primary_key: :github_event_id, foreign_key: :github_event_id,
          inverse_of: :raw_event, dependent: nil

  scope :accepted, -> { where(status: "accepted") }
  scope :rejected, -> { where(status: "rejected") }
end
