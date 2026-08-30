class ApplicationJob < ActiveJob::Base
  # Must be set here: ActiveJob resets CurrentAttributes between executions.
  around_perform do |job, block|
    Ingestion::Current.with(run_id: job.job_id, source_mode: Github.config.source_mode) { block.call }
  end

  retry_on Github::TransientError,    wait: :polynomially_longer, attempts: 5
  retry_on ActiveRecord::Deadlocked,  wait: :polynomially_longer, attempts: 3
  discard_on ActiveJob::DeserializationError
end
