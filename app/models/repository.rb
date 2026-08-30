class Repository < ApplicationRecord
  include Enrichable

  has_many :push_events, dependent: :restrict_with_exception

  # Repositories enrich via BATCHED /search/repositories on the separate
  # `search` bucket (10/min), ~10 per request. A search item carries 40 fields --
  # essentially everything /repos/{owner}/{name} gives except subscribers_count
  # and network_count -- so this lane is near-complete and ~140x cheaper.
  def detail_url = "https://api.github.com/repos/#{full_name}"

  TTL = 6.hours
end
