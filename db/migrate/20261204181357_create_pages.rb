# frozen_string_literal: true

class CreatePages < ActiveRecord::Migration[8.1]
  def change
    create_table :pages do |t|
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.string :public_id, null: false
      t.string :title, null: false
      t.string :state, null: false, default: "enabled"
      t.text :encrypted_password, null: false
      t.integer :password_version, null: false, default: 1
      t.boolean :chat_enabled, null: false, default: false
      t.string :chat_enabled_via
      t.references :setup_step, foreign_key: { to_table: :steps, on_delete: :nullify }
      t.text :brief
      t.string :task_access, null: false, default: "none"
      t.integer :app_port
      t.integer :suspend_after_minutes
      t.references :owner, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :author_session, foreign_key: { to_table: :terminal_sessions, on_delete: :nullify }
      t.references :author_step_run, foreign_key: { to_table: :step_runs, on_delete: :nullify }
      t.references :workflow_run, foreign_key: { on_delete: :nullify }
      t.references :board_task, foreign_key: { on_delete: :nullify }
      t.references :current_session, foreign_key: { to_table: :terminal_sessions, on_delete: :nullify }
      t.integer :latest_version, null: false, default: 0
      t.integer :message_seq, null: false, default: 0
      t.integer :conversation_number, null: false, default: 1
      t.integer :session_failures, null: false, default: 0
      t.datetime :expires_at, null: false
      t.datetime :taken_down_at
      t.string :taken_down_reason
      t.timestamps
    end
    add_index :pages, :public_id, unique: true
    add_index :pages, :expires_at

    create_table :page_versions do |t|
      t.references :page, null: false, foreign_key: { on_delete: :cascade }
      t.integer :number, null: false
      t.jsonb :manifest, null: false, default: []
      t.bigint :byte_size, null: false, default: 0
      t.integer :file_count, null: false, default: 0
      t.string :source, null: false
      t.references :created_by_session, foreign_key: { to_table: :terminal_sessions, on_delete: :nullify }
      t.timestamps
    end
    add_index :page_versions, %i[page_id number], unique: true

    create_table :page_messages do |t|
      t.references :page, null: false, foreign_key: { on_delete: :cascade }
      t.integer :n, null: false
      t.string :role, null: false
      t.string :author_name
      t.references :user, foreign_key: { on_delete: :nullify }
      t.text :body, null: false
      t.string :via, null: false, default: "page"
      t.string :state, null: false, default: "queued"
      t.integer :canvas_version
      t.datetime :delivered_at
      t.integer :conversation, null: false, default: 1
      t.timestamps
    end
    add_index :page_messages, %i[page_id n], unique: true
    add_index :page_messages, %i[page_id state]

    create_table :page_reviews do |t|
      t.references :page, null: false, foreign_key: { on_delete: :cascade }
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.references :session, foreign_key: { to_table: :terminal_sessions, on_delete: :nullify }
      t.references :step_run, foreign_key: { on_delete: :nullify }
      t.references :workflow_run, foreign_key: { on_delete: :nullify }
      t.references :board_task, foreign_key: { on_delete: :nullify }
      t.references :gate, foreign_key: { on_delete: :nullify }
      t.references :requested_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.text :note
      t.string :mode, null: false
      t.string :state, null: false, default: "open"
      t.string :verdict
      t.integer :page_version, null: false
      t.references :closed_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :closed_at
      t.timestamps
    end
    add_index :page_reviews, :page_id, unique: true, where: "state = 'open'", name: "index_page_reviews_one_open_per_page"
    add_index :page_reviews, %i[project_id state]

    create_table :page_review_submissions do |t|
      t.references :page_review, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string :reviewer_name, null: false
      t.boolean :verified, null: false, default: false
      t.string :verdict, null: false, default: "none"
      t.text :note
      t.jsonb :notes, null: false, default: []
      t.string :via, null: false
      t.datetime :delivered_at
      t.timestamps
    end

    create_table :session_pages do |t|
      t.references :terminal_session, null: false, foreign_key: { on_delete: :cascade }
      t.references :page, null: false, foreign_key: { on_delete: :cascade }
      t.string :access, null: false, default: "read"
      t.timestamps
    end
    add_index :session_pages, %i[terminal_session_id page_id], unique: true
  end
end
