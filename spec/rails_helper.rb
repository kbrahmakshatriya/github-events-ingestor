require "spec_helper"
ENV["RAILS_ENV"] ||= "test"
ENV["GITHUB_SOURCE_MODE"] ||= "fixture"
require_relative "../config/environment"
abort("Rails is running in production mode!") if Rails.env.production?
require "rspec/rails"
require "webmock/rspec"

# No network in the suite, ever: `docker compose run --rm test` must pass on a
# locked-down or already-rate-limited machine.
WebMock.disable_net_connect!(allow_localhost: true)

Rails.root.glob("spec/support/**/*.rb").sort.each { |f| require f }

begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

RSpec.configure do |config|
  # No Rails YAML fixtures: entities are built by spec/support/builders.rb, and
  # recorded GitHub payloads live in db/fixtures/github for the app itself.
  config.use_transactional_fixtures = true   # database_cleaner is not needed
  config.infer_spec_type_from_file_location!
  config.filter_rails_from_backtrace!
  config.include ActiveJob::TestHelper
  config.include Builders
  config.include ActiveSupport::Testing::TimeHelpers

  config.before { Github.reset_config! }
end
