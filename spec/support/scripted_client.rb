# Minimal scripted transport: returns the next queued Github::Response per call.
# Lives here rather than inside an example group, where `class Foo` would quietly
# define a top-level constant shared by the whole suite.
class ScriptedClient
  attr_reader :calls

  def initialize(responses) = (@responses = responses; @calls = 0)

  def public_events(**) = (@calls += 1; @responses.shift || raise("no scripted response"))
  def user(_) = Github::Response.new(status: 404, body: {}, rate_limit: snap)
  def search(_, _ids) = Github::Response.new(status: 200, rate_limit: snap("search"),
                                             body: { "items" => [] })

  def snap(res = "core") = Github::RateLimitSnapshot.new(
    headers: { "x-ratelimit-limit" => "60", "x-ratelimit-remaining" => "50",
               "x-ratelimit-reset" => 1.hour.from_now.to_i.to_s,
               "x-ratelimit-resource" => res }, status: 200)
end
