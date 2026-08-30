class Actor < ApplicationRecord
  include Enrichable

  has_many :push_events, dependent: :restrict_with_exception

  # Search enriches actors only THINLY -- a /search/users item carries just
  # id, login, node_id, type, site_admin (verified). Everything worth having
  # (name, company, bio, followers, public_repos) needs the detail endpoint,
  # which spends scarce CORE budget. Hence actors are the rationed lane.
  #
  # Enrich by durable id, not the payload's /users/{login} URL: GitHub documents
  # /user/{id} as stable across renames, and it sidesteps URL-encoding logins
  # like "dependabot[bot]".
  def detail_url = "https://api.github.com/user/#{id}"

  TTL = 24.hours
end
