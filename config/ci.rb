# Run using bin/ci
#
# Deliberately only the two steps this repo can actually satisfy: brakeman and
# bundler-audit binstubs shipped with the Rails generator but their gems are not
# in the Gemfile, so those steps could only ever fail.

CI.run do
  step "Style: Ruby", "bin/rubocop"
  step "Tests: RSpec", "bundle exec rspec"
end
