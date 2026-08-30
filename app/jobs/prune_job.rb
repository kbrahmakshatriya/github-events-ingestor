# Bounded growth. Raw payloads are pruned on their own clock; structured rows
# are kept. Batched so a day's deletion doesn't hold locks or spike dead tuples.
class PruneJob < ApplicationJob
  queue_as :maintenance

  RAW_RETENTION_DAYS = ENV.fetch("RAW_EVENT_RETENTION_DAYS", "7").to_i
  RUN_RETENTION_DAYS = ENV.fetch("INGESTION_RUN_RETENTION_DAYS", "30").to_i

  def perform
    raw = RawEvent.where(received_at: ...RAW_RETENTION_DAYS.days.ago)
                  .in_batches(of: 1_000).sum(&:delete_all)
    runs = IngestionRun.where(started_at: ...RUN_RETENTION_DAYS.days.ago).delete_all
    Ingestion::Log.info("prune.completed", raw_events: raw, ingestion_runs: runs)
  end
end
