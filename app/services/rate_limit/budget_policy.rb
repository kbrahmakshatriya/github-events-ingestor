module RateLimit
  # Pure arithmetic: no clock, no HTTP, no DB. Keeps the budget logic testable.
  module BudgetPolicy
    module_function

    # One hour of polls. Enrichment may never eat into this: a starved poller
    # loses data permanently -- the 300-event window scrolls past in ~3 minutes.
    def poll_headroom
      (3600.0 / Github.config.min_poll_interval_seconds).ceil * Github.config.pages_per_poll
    end

    def floor_for(purpose, state)
      case purpose
      when :poll   then state.reserve
      when :enrich then state.resource == RateLimitState::SEARCH ? state.reserve
                                                                 : state.reserve + poll_headroom
      else raise ArgumentError, "unknown purpose #{purpose.inspect}"
      end
    end

    # What may be spent right now, never negative.
    def available_for(purpose, state)
      return 0 if state.blocked?

      remaining = state.window_expired? ? state.limit_value : state.remaining.to_i
      [ remaining - state.in_flight.to_i - floor_for(purpose, state), 0 ].max
    end

    # Startup feasibility check: if polling alone cannot fit inside the limit
    # minus the reserve, the configuration is impossible and we say so loudly
    # rather than discovering it as a 403 an hour later.
    def core_config_feasible?
      poll_headroom + RateLimitState::DEFAULTS[RateLimitState::CORE][:reserve] <=
        RateLimitState::DEFAULTS[RateLimitState::CORE][:limit_value]
    end
  end
end
