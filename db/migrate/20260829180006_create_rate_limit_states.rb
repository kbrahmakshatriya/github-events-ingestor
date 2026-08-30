class CreateRateLimitStates < ActiveRecord::Migration[8.1]
  def change
    # One row per GitHub rate-limit RESOURCE. There are two that matter and they
    # are entirely independent buckets:
    #   core   -- 60/hour/IP   : polling + actor detail enrichment
    #   search -- 10/minute/IP : batched repository enrichment (~6000 entities/hr)
    create_table :rate_limit_states do |t|
      t.string   :resource, null: false          # core | search
      t.integer  :limit_value
      t.integer  :remaining
      t.integer  :used
      t.datetime :reset_at
      t.datetime :observed_at
      t.integer  :reserve, null: false, default: 5  # floor the poller keeps
      t.integer  :in_flight, null: false, default: 0
      t.datetime :blocked_until                     # set from Retry-After on 403/429
      t.integer  :consecutive_throttles, null: false, default: 0

      t.timestamps
    end

    add_index :rate_limit_states, :resource, unique: true
  end
end
