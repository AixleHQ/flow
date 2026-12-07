# frozen_string_literal: true

# In-app notifications (docs/design/notifications.md §4): one row per recipient, the
# per-kind switches a person turned away from their default, and the projects they muted.
class CreateNotifications < ActiveRecord::Migration[8.1]
  def change
    create_table :notifications do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :company, null: false, foreign_key: { on_delete: :cascade }
      t.references :project, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :subject_type
      t.bigint :subject_id
      t.references :actor, foreign_key: { to_table: :users, on_delete: :nullify }, index: false
      t.jsonb :params, null: false, default: {}
      t.string :group_key
      t.integer :count, null: false, default: 1
      t.datetime :last_occurred_at, null: false
      t.datetime :read_at
      t.datetime :archived_at
      t.datetime :resolved_at
      t.timestamps

      t.index %i[user_id last_occurred_at], order: { last_occurred_at: :desc },
                                             where: "archived_at IS NULL", name: "index_notifications_inbox"
      t.index :user_id, where: "read_at IS NULL AND archived_at IS NULL", name: "index_notifications_unread"
      t.index %i[user_id group_key], unique: true, name: "index_notifications_open_group",
                                     where: "group_key IS NOT NULL AND read_at IS NULL AND archived_at IS NULL"
      t.index %i[subject_type subject_id], name: "index_notifications_on_subject"
      t.check_constraint "count > 0", name: "notifications_count_positive"
    end

    create_table :notification_preferences do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :kind, null: false
      t.boolean :enabled, null: false
      t.timestamps

      t.index %i[user_id kind], unique: true
    end

    create_table :notification_project_mutes do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps

      t.index %i[user_id project_id], unique: true
    end
  end
end
