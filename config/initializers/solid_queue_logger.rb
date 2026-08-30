# Route Solid Queue's own logger through the JSON formatter too.
Rails.application.config.after_initialize do
  SolidQueue.logger = Rails.logger if defined?(SolidQueue)
end
