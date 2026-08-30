require_relative "boot"

require "rails"
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "rails/test_unit/railtie"

Bundler.require(*Rails.groups)

module App
  class Application < Rails::Application
    config.load_defaults 8.1
    config.autoload_lib(ignore: %w[assets tasks])

    # API-only: a smaller middleware stack, no views or helpers.
    config.api_only = true

    # Structured events go to their own untagged sink (see Ingestion::Log);
    # this only keeps Rails' own logs on stdout for `docker compose logs`.
    config.logger = ActiveSupport::Logger.new($stdout) if ENV["RAILS_LOG_TO_STDOUT"].present?
    config.active_job.verbose_enqueue_logs = false
  end
end
