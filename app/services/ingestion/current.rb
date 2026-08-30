module Ingestion
  # Correlation id for a run. Must be set in ApplicationJob#around_perform --
  # ActiveJob resets CurrentAttributes between executions.
  class Current < ActiveSupport::CurrentAttributes
    attribute :run_id, :source_mode

    def self.with(run_id:, source_mode:, &block)
      set(run_id: run_id, source_mode: source_mode, &block)
    end
  end
end
