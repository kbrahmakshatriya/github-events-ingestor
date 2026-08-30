class CreateRepositories < ActiveRecord::Migration[8.1]
  def change
    create_table :repositories, id: false do |t|
      t.bigint :id, null: false, primary_key: true

      # --- identity, from the event payload ---
      # NOTE: event repo.name is the FULL "owner/name", not the short name.
      t.string :full_name, null: false
      t.string :api_url

      # --- enriched (Search batch, or /repos detail fallback) ---
      t.string   :name              # short name -- enrichment only
      t.string   :owner_login
      t.bigint   :owner_id
      t.string   :node_id
      t.text     :description
      t.string   :html_url
      t.boolean  :private
      t.boolean  :fork
      t.boolean  :archived
      t.boolean  :disabled
      t.string   :language
      t.string   :default_branch
      t.string   :visibility
      t.string   :license_key
      t.integer  :stargazers_count
      # GitHub's /repos `watchers_count` is actually the STAR count; the real
      # watcher count is `subscribers_count`. Long-standing naming bug -- we
      # store both under honest names.
      t.integer  :watchers_count
      t.integer  :subscribers_count
      t.integer  :forks_count
      t.integer  :open_issues_count
      t.integer  :size_kb           # GitHub `size` is in KB
      t.string   :topics, array: true, default: []
      t.datetime :github_created_at
      t.datetime :github_updated_at
      t.datetime :github_pushed_at

      # --- enrichment state machine (identical to actors) ---
      t.string   :enrichment_status, null: false, default: "pending"
      t.datetime :enriched_at
      t.datetime :enrichment_due_at
      t.string   :etag
      t.integer  :fetch_attempts, null: false, default: 0
      t.datetime :last_fetch_at
      t.text     :last_error

      t.bigint   :seen_count,    null: false, default: 0
      t.datetime :first_seen_at, null: false
      t.datetime :last_seen_at,  null: false

      t.timestamps
    end

    add_index :repositories, :enrichment_due_at,
              where: "enrichment_due_at IS NOT NULL", name: "index_repositories_on_due"
    add_index :repositories, [ :enrichment_status, :seen_count ],
              order: { seen_count: :desc }, name: "index_repositories_on_status_and_seen"
    add_index :repositories, "lower(full_name)", name: "index_repositories_on_lower_full_name"
  end
end
