module RateLimit
  # Reserve-then-reconcile budget arbiter; one locked row per resource.
  # Exhaustion returns a Decision, never raises -- raising would produce the
  # retry storm we are trying to avoid.
  class Governor
    Decision = Struct.new(:granted, :reason, :retry_at, :available, keyword_init: true) do
      def granted? = granted
    end

    def initialize(resource = RateLimitState::CORE)
      @resource = resource
    end

    def acquire(purpose: :poll, cost: 1)
      RateLimitState.transaction do
        state = locked_state
        state.roll_window! if state.window_expired?

        if state.blocked?
          return deny(:backing_off, state.blocked_until, 0)
        end

        available = BudgetPolicy.available_for(purpose, state)
        return deny(:budget_floor, state.reset_at, available) if available < cost

        state.update!(in_flight: state.in_flight + cost)
        Decision.new(granted: true, available: available - cost)
      end
    end

    # Called after every response, errors included. GitHub's headers are
    # authoritative, so the governor self-heals after a restart or when another
    # tenant on a shared IP has spent budget behind our back.
    def observe!(snapshot, cost: 1)
      RateLimitState.transaction do
        state = locked_state
        attrs = { in_flight: [ state.in_flight - cost, 0 ].max, observed_at: Time.current }

        if snapshot.present?
          attrs[:limit_value] = snapshot.limit     if snapshot.limit
          attrs[:remaining]   = snapshot.remaining if snapshot.remaining
          attrs[:used]        = snapshot.used      if snapshot.used
          attrs[:reset_at]    = snapshot.reset_at  if snapshot.reset_at
        end

        if snapshot&.throttled?
          attrs[:blocked_until] = snapshot.retry_at || snapshot.reset_at || 1.minute.from_now
          attrs[:consecutive_throttles] = state.consecutive_throttles + 1
        elsif snapshot.present?
          attrs[:consecutive_throttles] = 0
        end

        state.update!(attrs)
        state
      end
    end

    # Release a reservation without having observed headers (e.g. a connection
    # error). Without this, in_flight would leak on every network failure.
    def release!(cost: 1)
      RateLimitState.transaction do
        state = locked_state
        state.update!(in_flight: [ state.in_flight - cost, 0 ].max)
      end
    end

    def state = RateLimitState.for!(@resource)

    private

    # Ensure the singleton exists, then take the row lock.
    def locked_state
      RateLimitState.for!(@resource)
      RateLimitState.lock.find_by!(resource: @resource)
    end

    def deny(reason, retry_at, available)
      Decision.new(granted: false, reason: reason, retry_at: retry_at, available: available)
    end
  end
end
