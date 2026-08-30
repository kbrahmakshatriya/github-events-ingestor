class EnrichmentSweepJob < ApplicationJob
  queue_as :github_api
  limits_concurrency to: 1, key: "github_enrich", on_conflict: :discard

  def perform = Enrichment::Sweep.new.call
end
