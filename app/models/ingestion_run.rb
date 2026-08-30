class IngestionRun < ApplicationRecord
  STATUSES = %w[running succeeded not_modified rate_limited failed skipped_locked].freeze
  validates :status, inclusion: { in: STATUSES }

  has_many :push_events, dependent: :nullify
  scope :recent, -> { order(started_at: :desc) }
end
