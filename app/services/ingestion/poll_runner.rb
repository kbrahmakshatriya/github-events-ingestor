module Ingestion
  # One poll cycle. Never raises for expected conditions (not due, no budget,
  # throttled, bad data) -- those are recorded and returned, so the tick that
  # calls this can't crash-loop.
  class PollRunner
    LOCK_KEY = Zlib.crc32("gh-events-ingestor:poll").to_i

    def initialize(client: nil, trigger: "scheduled", force: false)
      @client   = client || Github.client
      @trigger  = trigger
      @force    = force
      @governor = RateLimit::Governor.new(RateLimitState::CORE)
    end

    # Session-level advisory lock, NOT transaction-scoped: the cycle makes HTTP
    # calls, and holding a transaction across them would block VACUUM and mean a
    # DB error aborts the very transaction that records the failure. Postgres
    # releases session locks when the connection drops, so crash safety holds.
    #
    # Wait rather than try_: a reviewer running `ingest` while the poller is up
    # should get output, not a confusing abort.
    def call
      conn = ActiveRecord::Base.connection
      conn.execute("SET lock_timeout = '30s'")
      begin
        conn.execute("SELECT pg_advisory_lock(#{LOCK_KEY})")
      rescue ActiveRecord::LockWaitTimeout, ActiveRecord::StatementInvalid
        Log.warn("poll.skipped", reason: "another_poll_in_progress")
        return IngestionRun.create!(started_at: Time.current, finished_at: Time.current,
                                    status: "skipped_locked", source: Github.config.source_mode,
                                    trigger: @trigger)
      end

      begin
        run_cycle
      ensure
        conn.execute("SELECT pg_advisory_unlock(#{LOCK_KEY})") rescue nil
        conn.execute("RESET lock_timeout") rescue nil
      end
    end

    private

    def run_cycle
      cursor = FeedCursor.for_public_events

      unless cursor.due? || @force
        Log.info("poll.skipped", reason: "interval_not_elapsed",
                 seconds_remaining: cursor.seconds_until_due, next_poll_at: cursor.next_poll_at)
        return nil
      end

      decision = @governor.acquire(purpose: :poll)
      unless decision.granted?
        Log.warn("budget.denied", purpose: "poll", reason: decision.reason, retry_at: decision.retry_at)
        defer(cursor, decision.retry_at)
        return record_skip("rate_limited")
      end

      run = IngestionRun.create!(started_at: Time.current, status: "running",
                                 source: Github.config.source_mode, trigger: @trigger,
                                 request_etag: cursor.etag)
      started = Time.current
      begin
        fetch_and_process(run, cursor)
      rescue Github::TransientError => e
        fail_run(run, cursor, e)
      rescue StandardError => e
        fail_run(run, cursor, e)
        raise
      ensure
        run.update!(finished_at: Time.current, duration_ms: ((Time.current - started) * 1000).round)
      end
      run
    end

    def fetch_and_process(run, cursor)
      Log.info("poll.request", url: "/events", etag_present: cursor.etag.present?)
      response = @client.public_events(etag: cursor.etag)
      @governor.observe!(response.rate_limit)
      run.update!(http_requests_made: run.http_requests_made + 1,
                  http_status: response.status,
                  rate_limit_remaining: response.rate_limit&.remaining,
                  rate_limit_reset_at: response.rate_limit&.reset_at)

      if response.throttled?
        Log.warn("github.rate_limited", status: response.status,
                 retry_at: response.rate_limit&.retry_at || response.rate_limit&.reset_at)
        defer(cursor, response.rate_limit&.retry_at || response.rate_limit&.reset_at)
        return run.update!(status: "rate_limited")
      end

      if response.not_modified?
        # Still charged a request -- unauthenticated 304s are not free.
        Log.info("poll.not_modified", rate_limit_remaining: response.rate_limit&.remaining)
        schedule_next(cursor, response, status: 304)
        return run.update!(status: "not_modified")
      end

      unless response.ok? && response.body.is_a?(Array)
        Log.warn("poll.unexpected_response", status: response.status,
                 body_class: response.body.class.name)
        cursor.increment!(:consecutive_failures)
        schedule_next(cursor, response, status: response.status)
        return run.update!(status: "failed", error_class: "UnexpectedResponse",
                           error_message: "status=#{response.status} body=#{response.body.class}")
      end

      process_events(run, response.body)
      schedule_next(cursor, response, status: 200)
      cursor.update!(consecutive_failures: 0, last_success_at: Time.current)
      run.update!(status: "succeeded", pages_fetched: 1, response_etag: response.etag)
    end

    def process_events(run, events)
      results = events.map { |e| EventNormalizer.call(e) }
      ok, bad = results.partition(&:ok?)
      not_push, malformed = bad.partition { |r| r.reason == "not_a_push_event" }

      malformed.each do |r|
        Log.warn("ingest.rejected", github_event_id: r.github_event_id, reason: r.reason)
      end

      # Zip so each raw event travels with its own result: events rejected
      # before an id was parsed have no key to be matched back on.
      store_raw(run, events.zip(results))
      persisted = Persister.new(run).call(ok)

      run.update!(
        events_seen: events.size, push_events_seen: ok.size,
        push_events_persisted: persisted.inserted, duplicates_skipped: persisted.duplicates,
        malformed_skipped: malformed.size, other_types_skipped: not_push.size,
        actors_upserted: persisted.actors_upserted,
        repositories_upserted: persisted.repositories_upserted,
        metadata: run.metadata.merge("types" => events.group_by { |e| e["type"] }.transform_values(&:size))
      )

      Log.info("ingest.batch", events_seen: events.size, push_events: ok.size,
               inserted: persisted.inserted, duplicates: persisted.duplicates,
               malformed: malformed.size, other_types: not_push.size)
    end

    # Raw is retained for PushEvents only -- retaining the whole firehose is
    # unbounded growth for no audit value. Malformed events ARE retained,
    # including those whose id never parsed: audit matters most exactly when
    # parsing failed. Those rows carry a NULL id, which the partial unique
    # index tolerates.
    def store_raw(run, pairs)
      now = Time.current
      rows = pairs.filter_map do |event, result|
        next if result.reason == "not_a_push_event"
        rejected = !result.ok?
        { github_event_id: result.github_event_id,
          event_type: event.is_a?(Hash) ? event["type"].to_s : "",
          payload: event, payload_bytes: event.to_json.bytesize,
          status: rejected ? "rejected" : "accepted",
          rejection_reason: rejected ? result.reason : nil,
          received_at: now, ingestion_run_id: run.id, created_at: now, updated_at: now }
      end

      # Only rows WITH an id can collide; id-less ones are always kept.
      identified, anonymous = rows.partition { |r| r[:github_event_id] }
      rows = identified.uniq { |r| r[:github_event_id] } + anonymous
      return if rows.empty?
      RawEvent.insert_all(rows, unique_by: :index_raw_events_on_github_event_id)
    end

    # next_poll_at = last_polled + max(x-poll-interval, our floor). If GitHub
    # raises its advertised interval we slow down; we never speed past our floor.
    def schedule_next(cursor, response, status:)
      interval = [ response.poll_interval.to_i, Github.config.min_poll_interval_seconds ].max
      cursor.update!(
        etag: response.etag.presence || cursor.etag,
        last_modified: response.last_modified.presence || cursor.last_modified,
        poll_interval_seconds: response.poll_interval,
        last_polled_at: Time.current, last_status: status,
        next_poll_at: Time.current + interval.seconds
      )
    end

    # Deferral is a timestamp on a row, never a sleep: it survives restarts and
    # never holds a worker thread.
    def defer(cursor, until_time)
      cursor.update!(next_poll_at: [ until_time, Time.current + 60 ].compact.max,
                     last_polled_at: Time.current)
    end

    def fail_run(run, cursor, error)
      Log.error("poll.failed", error_class: error.class.name, error: error.message)
      cursor.increment!(:consecutive_failures)
      # Progressive slow-down: a sustained outage produces a quiet decaying log,
      # not a wall of errors.
      backoff = [ 2**cursor.consecutive_failures, 30 ].min.minutes
      cursor.update!(next_poll_at: Time.current + backoff)
      run.update!(status: "failed", error_class: error.class.name, error_message: error.message.to_s.first(500))
      @governor.release!
    end

    def record_skip(status)
      IngestionRun.create!(started_at: Time.current, finished_at: Time.current,
                           status: status, source: Github.config.source_mode, trigger: @trigger)
    end
  end
end
