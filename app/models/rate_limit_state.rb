class RateLimitState < ApplicationRecord
  CORE   = "core".freeze     # 60 per HOUR   -- polling + actor detail enrichment
  SEARCH = "search".freeze   # 10 per MINUTE -- batched repository enrichment
  RESOURCES = [ CORE, SEARCH ].freeze

  validates :resource, inclusion: { in: RESOURCES }, uniqueness: true

  DEFAULTS = {
    CORE   => { limit_value: 60, reserve: 5, window: 1.hour },
    SEARCH => { limit_value: 10, reserve: 2, window: 1.minute }
  }.freeze

  def self.for!(resource)
    d = DEFAULTS.fetch(resource)
    find_or_create_by!(resource: resource) do |s|
      s.limit_value = d[:limit_value]
      s.remaining   = d[:limit_value]
      s.used        = 0
      s.reserve     = d[:reserve]
      s.reset_at    = Time.current + d[:window]
      s.observed_at = Time.current
    end
  end

  def window = DEFAULTS.fetch(resource)[:window]
  def blocked? = blocked_until.present? && blocked_until.future?
  def window_expired? = reset_at.nil? || reset_at <= Time.current

  # When GitHub's window rolls, budget is restored. in_flight can leak if a
  # process was hard-killed mid-request; rolling the window zeroes it, which
  # bounds the blast radius of that known, disclosed leak.
  def roll_window!
    update!(remaining: limit_value, used: 0, in_flight: 0,
            reset_at: Time.current + window, observed_at: Time.current)
  end
end
