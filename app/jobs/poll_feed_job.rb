# The tick. Cheap by design: if the interval hasn't elapsed it returns having
# made zero HTTP requests. :discard on conflict because a stale queued poll has
# no value.
class PollFeedJob < ApplicationJob
  queue_as :github_api
  limits_concurrency to: 1, key: "github_poll", on_conflict: :discard

  def perform
    Ingestion::Log.info("poll.tick")
    Ingestion::PollRunner.new.call
  end
end
