module Enrichment
  # One UPDATE ... RETURNING does five jobs: selection, prioritisation, budget
  # (LIMIT from the governor), in-flight guard (the lease), and crash recovery
  # (the lease EXPIRES, so a killed worker's rows become claimable again -- no
  # orphan-cleanup job, no "stuck in processing" state).
  class Claim
    LEASE = 10.minutes

    def self.call(klass, limit)
      return [] if limit <= 0

      table = klass.table_name
      # clock_timestamp(), not now(): now() is TRANSACTION START time, which
      # would freeze inside a long transaction (and inside transactional tests).
      # A lease must be relative to real wall-clock time.
      sql = <<~SQL
        UPDATE #{table} SET
          enrichment_due_at = clock_timestamp() + interval '#{LEASE.to_i} seconds',
          fetch_attempts    = fetch_attempts + 1,
          last_fetch_at     = clock_timestamp(),
          updated_at        = clock_timestamp()
        WHERE id IN (
          SELECT id FROM #{table}
          WHERE enrichment_due_at IS NOT NULL AND enrichment_due_at <= clock_timestamp()
          ORDER BY seen_count DESC, last_seen_at DESC
          LIMIT #{limit.to_i}
          FOR UPDATE SKIP LOCKED
        )
        RETURNING id
      SQL
      ids = klass.connection.select_values(sql)
      klass.where(id: ids).to_a
    end
  end
end
