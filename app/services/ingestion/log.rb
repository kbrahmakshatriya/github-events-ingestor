module Ingestion
  # Structured events on a dedicated, UNTAGGED sink.
  #
  # Rails' logger is wrapped in TaggedLogging, which stringifies a Hash message
  # before any custom formatter sees it -- so routing structured events through
  # Rails.logger yields `[ActiveJob] {event: ...}`, not JSON. Owning the sink
  # keeps `docker compose logs -f | jq` working regardless of what Rails and
  # Solid Queue do with their own output.
  #
  # Vocabulary: poll.tick, poll.skipped, poll.request, poll.not_modified,
  # poll.failed, poll.unexpected_response, ingest.batch, ingest.rejected,
  # enrich.batch, enrich.fetched, enrich.deferred, enrich.not_found,
  # enrich.abandoned, enrich.search_failed, enrich.sweep, budget.denied,
  # github.rate_limited, prune.completed.
  module Log
    module_function

    def logger
      @logger ||= ActiveSupport::Logger.new($stdout).tap do |l|
        l.formatter = JsonLogFormatter.new
        l.level = ENV.fetch("RAILS_LOG_LEVEL", "info")
      end
    end

    def info(event, **fields)  = emit(:info, event, fields)
    def warn(event, **fields)  = emit(:warn, event, fields)
    def error(event, **fields) = emit(:error, event, fields)

    def emit(level, event, fields)
      logger.public_send(level, { event: event.to_s }.merge(fields))
    end
  end
end
