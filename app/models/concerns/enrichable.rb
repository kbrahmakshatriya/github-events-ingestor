# Shared enrichment state machine for Actor and Repository.
#
# Two fields express scheduling, and they answer different questions:
#   enrichment_due_at -- the scheduler's SINGLE SOURCE OF TRUTH (NULL = never again)
#   enrichment_status -- for humans and for /stats
# They are only ever written together, by #record_enrichment!, so they cannot rot apart.
module Enrichable
  extend ActiveSupport::Concern

  STATUSES = %w[pending fetched failed not_found abandoned].freeze
  MAX_FETCH_ATTEMPTS = 8

  included do
    validates :enrichment_status, inclusion: { in: STATUSES }

    scope :pending_enrichment, -> { where.not(enrichment_due_at: nil).where(enrichment_due_at: ..Time.current) }
    scope :enriched,           -> { where(enrichment_status: "fetched") }
  end

  # `due_in: nil` means "never enqueue again" -- the row then falls out of the
  # partial index `WHERE enrichment_due_at IS NOT NULL` for free.
  def record_enrichment!(status:, due_in:, error: nil, **attrs)
    update!(attrs.merge(
      enrichment_status: status,
      enrichment_due_at: due_in && Time.current + due_in,
      enriched_at:       status == "fetched" ? Time.current : enriched_at,
      last_fetch_at:     Time.current,
      last_error:        error
    ))
  end

  # Jittered exponential backoff: 1m, 5m, 25m, 2h, 10h, capped at 24h.
  # Jitter prevents a thundering herd when a GitHub outage clears.
  def failure_backoff
    base = [ 60 * (5**[ fetch_attempts - 1, 0 ].max), 24.hours.to_i ].min
    (base * (0.8 + (0.4 * Kernel.rand))).round.seconds
  end

  def exhausted_attempts? = fetch_attempts >= MAX_FETCH_ATTEMPTS
end
