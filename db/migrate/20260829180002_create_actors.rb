class CreateActors < ActiveRecord::Migration[8.1]
  def change
    # Natural primary key: every event carries actor.id, so there is never a
    # moment where we hold an entity without its GitHub id. A surrogate key
    # would add a lookup per event and buy nothing.
    create_table :actors, id: false do |t|
      t.bigint :id, null: false, primary_key: true

      # --- identity, from the event payload (free, every poll) ---
      t.string :login,         null: false
      t.string :display_login
      t.string :avatar_url
      t.string :api_url

      # --- enriched, from GET /user/{id} (costs scarce CORE budget) ---
      t.string   :node_id
      t.string   :actor_type          # `type` is Rails' STI column -- never use it
      t.boolean  :site_admin
      t.string   :name
      t.string   :company
      t.string   :blog
      t.string   :location
      t.text     :bio
      t.string   :twitter_username
      t.integer  :public_repos
      t.integer  :public_gists
      t.integer  :followers
      t.integer  :following
      t.string   :html_url
      t.datetime :github_created_at
      t.datetime :github_updated_at

      # --- enrichment state machine ---
      t.string   :enrichment_status, null: false, default: "pending"
      # pending | fetched | failed | not_found | abandoned
      t.datetime :enriched_at
      t.datetime :enrichment_due_at   # NULL => never enqueue again
      t.string   :etag
      t.integer  :fetch_attempts, null: false, default: 0
      t.datetime :last_fetch_at
      t.text     :last_error

      # --- prioritization ---
      t.bigint   :seen_count,    null: false, default: 0
      t.datetime :first_seen_at, null: false
      t.datetime :last_seen_at,  null: false

      t.timestamps
    end

    # Partial index: abandoned entities (due_at IS NULL) fall out of it for
    # free, so the index shrinks as the abandoned set grows.
    add_index :actors, :enrichment_due_at,
              where: "enrichment_due_at IS NOT NULL", name: "index_actors_on_due"
    add_index :actors, [ :enrichment_status, :seen_count ],
              order: { seen_count: :desc }, name: "index_actors_on_status_and_seen"
    # NON-unique on purpose: logins are renameable and recyclable, so a unique
    # index turns a recycled login into a hard insert failure.
    add_index :actors, "lower(login)", name: "index_actors_on_lower_login"
  end
end
