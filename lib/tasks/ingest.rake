namespace :ingest do
  desc "Run one ingestion cycle inline (bypasses the queue) and print a summary"
  task once: :environment do
    Ingestion::Current.with(run_id: SecureRandom.uuid, source_mode: Github.config.source_mode) do
      force = ENV["FORCE"].present?
      run = Ingestion::PollRunner.new(trigger: "manual", force: force).call
      enriched = Enrichment::Sweep.new.call

      puts "\n" + "=" * 62
      if run.nil?
        cursor = FeedCursor.for_public_events
        puts "  POLL SKIPPED - not due for #{cursor.seconds_until_due}s."
        puts "  This is correct: the interval floor is what protects the 60/hr budget."
        puts "  To poll anyway (spends one request):"
        puts "      docker compose run --rm -e FORCE=1 ingest"
      else
        puts "  INGESTION RUN ##{run.id}  [#{run.status}]  source=#{run.source}"
        puts "-" * 62
        %i[http_status events_seen push_events_seen push_events_persisted
           duplicates_skipped malformed_skipped other_types_skipped
           http_requests_made rate_limit_remaining].each do |f|
          puts format("  %-24s %s", f, run.public_send(f).inspect)
        end
      end
      puts "-" * 62
      puts format("  %-24s %s", "enriched_repositories", enriched[:repositories])
      puts format("  %-24s %s", "enriched_actors", enriched[:actors])
      core = RateLimitState.for!(RateLimitState::CORE)
      srch = RateLimitState.for!(RateLimitState::SEARCH)
      puts format("  %-24s %s/%s (reset %s)", "core budget", core.remaining, core.limit_value, core.reset_at&.iso8601)
      puts format("  %-24s %s/%s (reset %s)", "search budget", srch.remaining, srch.limit_value, srch.reset_at&.iso8601)
      puts format("  %-24s %s", "totals", "push_events=#{PushEvent.count} actors=#{Actor.count} repos=#{Repository.count}")
      puts "=" * 62 + "\n\n"
    end
  end

  desc "Show current backlog and budget"
  task status: :environment do
    pp Enrichment::Sweep.new.backlog
  end
end
