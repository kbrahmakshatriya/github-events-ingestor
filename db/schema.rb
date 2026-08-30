# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_08_30_120000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "actors", force: :cascade do |t|
    t.string "actor_type"
    t.string "api_url"
    t.string "avatar_url"
    t.text "bio"
    t.string "blog"
    t.string "company"
    t.datetime "created_at", null: false
    t.string "display_login"
    t.datetime "enriched_at"
    t.datetime "enrichment_due_at"
    t.string "enrichment_status", default: "pending", null: false
    t.string "etag"
    t.integer "fetch_attempts", default: 0, null: false
    t.datetime "first_seen_at", null: false
    t.integer "followers"
    t.integer "following"
    t.datetime "github_created_at"
    t.datetime "github_updated_at"
    t.string "html_url"
    t.text "last_error"
    t.datetime "last_fetch_at"
    t.datetime "last_seen_at", null: false
    t.string "location"
    t.string "login", null: false
    t.string "name"
    t.string "node_id"
    t.integer "public_gists"
    t.integer "public_repos"
    t.bigint "seen_count", default: 0, null: false
    t.boolean "site_admin"
    t.string "twitter_username"
    t.datetime "updated_at", null: false
    t.index "lower((login)::text)", name: "index_actors_on_lower_login"
    t.index ["enrichment_due_at"], name: "index_actors_on_due", where: "(enrichment_due_at IS NOT NULL)"
    t.index ["enrichment_status", "seen_count"], name: "index_actors_on_status_and_seen", order: { seen_count: :desc }
  end

  create_table "feed_cursors", force: :cascade do |t|
    t.integer "consecutive_failures", default: 0, null: false
    t.datetime "created_at", null: false
    t.string "etag"
    t.string "last_modified"
    t.datetime "last_polled_at"
    t.integer "last_status"
    t.datetime "last_success_at"
    t.datetime "next_poll_at"
    t.integer "poll_interval_seconds"
    t.string "source", null: false
    t.datetime "updated_at", null: false
    t.index ["source"], name: "index_feed_cursors_on_source", unique: true
  end

  create_table "ingestion_runs", force: :cascade do |t|
    t.integer "actors_upserted", default: 0, null: false
    t.datetime "created_at", null: false
    t.integer "duplicates_skipped", default: 0, null: false
    t.integer "duration_ms"
    t.string "error_class"
    t.text "error_message"
    t.integer "events_seen", default: 0, null: false
    t.datetime "finished_at"
    t.integer "http_requests_made", default: 0, null: false
    t.integer "http_status"
    t.integer "malformed_skipped", default: 0, null: false
    t.jsonb "metadata", default: {}, null: false
    t.integer "other_types_skipped", default: 0, null: false
    t.integer "pages_fetched", default: 0, null: false
    t.integer "push_events_persisted", default: 0, null: false
    t.integer "push_events_seen", default: 0, null: false
    t.integer "rate_limit_remaining"
    t.datetime "rate_limit_reset_at"
    t.integer "repositories_upserted", default: 0, null: false
    t.string "request_etag"
    t.string "response_etag"
    t.string "source", default: "live", null: false
    t.datetime "started_at", null: false
    t.string "status", default: "running", null: false
    t.string "trigger", default: "scheduled", null: false
    t.datetime "updated_at", null: false
    t.index ["started_at"], name: "index_ingestion_runs_on_started_at", order: :desc
    t.index ["status", "started_at"], name: "index_ingestion_runs_on_status_and_started_at"
  end

  create_table "push_events", force: :cascade do |t|
    t.bigint "actor_id", null: false
    t.string "before_sha"
    t.integer "commit_count"
    t.datetime "created_at", null: false
    t.integer "distinct_commit_count"
    t.datetime "event_created_at", null: false
    t.bigint "github_event_id", null: false
    t.string "head_sha", null: false
    t.datetime "ingested_at", null: false
    t.bigint "ingestion_run_id"
    t.bigint "org_id"
    t.boolean "public", default: true, null: false
    t.bigint "push_id"
    t.string "ref", null: false
    t.bigint "repository_id", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id", "event_created_at"], name: "index_push_events_on_actor_id_and_event_created_at", order: { event_created_at: :desc }
    t.index ["event_created_at"], name: "index_push_events_on_event_created_at", order: :desc
    t.index ["github_event_id"], name: "index_push_events_on_github_event_id", unique: true
    t.index ["ingestion_run_id"], name: "index_push_events_on_ingestion_run_id"
    t.index ["push_id"], name: "index_push_events_on_push_id"
    t.index ["repository_id", "event_created_at"], name: "index_push_events_on_repository_id_and_event_created_at", order: { event_created_at: :desc }
  end

  create_table "rate_limit_states", force: :cascade do |t|
    t.datetime "blocked_until"
    t.integer "consecutive_throttles", default: 0, null: false
    t.datetime "created_at", null: false
    t.integer "in_flight", default: 0, null: false
    t.integer "limit_value"
    t.datetime "observed_at"
    t.integer "remaining"
    t.integer "reserve", default: 5, null: false
    t.datetime "reset_at"
    t.string "resource", null: false
    t.datetime "updated_at", null: false
    t.integer "used"
    t.index ["resource"], name: "index_rate_limit_states_on_resource", unique: true
  end

  create_table "raw_events", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "event_type", null: false
    t.bigint "github_event_id"
    t.integer "ingest_schema_version", default: 1, null: false
    t.bigint "ingestion_run_id"
    t.jsonb "payload", null: false
    t.integer "payload_bytes", null: false
    t.datetime "received_at", null: false
    t.string "rejection_reason"
    t.string "status", default: "accepted", null: false
    t.datetime "updated_at", null: false
    t.index ["github_event_id"], name: "index_raw_events_on_github_event_id", unique: true, where: "(github_event_id IS NOT NULL)"
    t.index ["received_at"], name: "index_raw_events_on_received_at", order: :desc
    t.index ["status"], name: "index_raw_events_on_status"
  end

  create_table "repositories", force: :cascade do |t|
    t.string "api_url"
    t.boolean "archived"
    t.datetime "created_at", null: false
    t.string "default_branch"
    t.text "description"
    t.boolean "disabled"
    t.datetime "enriched_at"
    t.datetime "enrichment_due_at"
    t.string "enrichment_status", default: "pending", null: false
    t.string "etag"
    t.integer "fetch_attempts", default: 0, null: false
    t.datetime "first_seen_at", null: false
    t.boolean "fork"
    t.integer "forks_count"
    t.string "full_name", null: false
    t.datetime "github_created_at"
    t.datetime "github_pushed_at"
    t.datetime "github_updated_at"
    t.string "html_url"
    t.string "language"
    t.text "last_error"
    t.datetime "last_fetch_at"
    t.datetime "last_seen_at", null: false
    t.string "license_key"
    t.string "name"
    t.string "node_id"
    t.integer "open_issues_count"
    t.bigint "owner_id"
    t.string "owner_login"
    t.boolean "private"
    t.bigint "seen_count", default: 0, null: false
    t.integer "size_kb"
    t.integer "stargazers_count"
    t.integer "subscribers_count"
    t.string "topics", default: [], array: true
    t.datetime "updated_at", null: false
    t.string "visibility"
    t.integer "watchers_count"
    t.index "lower((full_name)::text)", name: "index_repositories_on_lower_full_name"
    t.index ["enrichment_due_at"], name: "index_repositories_on_due", where: "(enrichment_due_at IS NOT NULL)"
    t.index ["enrichment_status", "seen_count"], name: "index_repositories_on_status_and_seen", order: { seen_count: :desc }
  end

  add_foreign_key "push_events", "actors"
  add_foreign_key "push_events", "ingestion_runs", on_delete: :nullify
  add_foreign_key "push_events", "repositories"
end
