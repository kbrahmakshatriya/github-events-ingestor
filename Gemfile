source "https://rubygems.org"

gem "rails", "~> 8.1.3", ">= 8.1.3.1"
gem "pg", "~> 1.5"
gem "puma", ">= 6.0"

# Postgres-backed jobs + recurring schedule. No Redis container: see DESIGN.md.
gem "solid_queue", "~> 1.2"

# HTTP client. Deliberately NOT octokit -- the rate-limit and conditional-request
# handling is the thing under evaluation, and octokit would hide it.
gem "faraday", "~> 2.9"

gem "bootsnap", require: false

group :development, :test do
  gem "debug", platforms: %i[ mri ], require: "debug/prelude"
  gem "rubocop-rails-omakase", require: false
end

# NOTE: rspec/webmock are intentionally NOT in a `group :test` that gets excluded
# at build time -- one image serves web, jobs, ingest AND test, so BUNDLE_WITHOUT
# must never drop them. See DESIGN.md.
#
# No factory_bot: natural GitHub ids as primary keys make factories more ceremony
# than value here. See spec/support/builders.rb.
group :development, :test do
  gem "rspec-rails", "~> 8.0"
  gem "webmock", "~> 3.24"
end
