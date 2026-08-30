class PushEventsController < ApplicationController
  MAX_LIMIT = 200

  def index
    scope = PushEvent.recent.limit(limit)
    scope = scope.joins(:repository).where(repositories: { full_name: params[:repo] }) if params[:repo]
    scope = scope.joins(:actor).where(actors: { login: params[:actor] }) if params[:actor]
    scope = scope.where(event_created_at: Time.zone.parse(params[:since])..) if params[:since].present?
    render json: { count: scope.length, push_events: scope.map { |e| row(e) } }
  end

  # Structured columns AND the raw payload side by side -- the cleanest
  # demonstration that both are retained.
  def show
    event = PushEvent.find_by!(github_event_id: params[:id])
    render json: { push_event: row(event), raw_payload: event.raw_event&.payload }
  rescue ActiveRecord::RecordNotFound
    render json: { error: "not_found" }, status: :not_found
  end

  private

  def limit = [ params.fetch(:limit, 25).to_i, MAX_LIMIT ].min.clamp(1, MAX_LIMIT)

  def row(e)
    e.slice(:github_event_id, :push_id, :ref, :head_sha, :before_sha,
            :repository_id, :actor_id, :event_created_at, :ingested_at)
     .merge(repo_full_name: e.repository.full_name, actor_login: e.actor.login,
            repository_enrichment: e.repository.enrichment_status,
            actor_enrichment: e.actor.enrichment_status)
  end
end
