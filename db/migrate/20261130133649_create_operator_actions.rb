# frozen_string_literal: true

# One row per request an operator makes to /admin, and per sign-in at
# /admin/login, refused ones included.
class CreateOperatorActions < ActiveRecord::Migration[8.1]
  def change
    create_table :operator_actions do |t|
      # No foreign key: the trail outlives the account, and the address is kept
      # beside the id for when the account is gone.
      t.bigint :operator_id
      t.string :operator_email, null: false
      t.string :endpoint, null: false
      t.string :http_method, null: false
      t.text :path, null: false
      t.integer :status, null: false
      t.string :subject_type
      t.string :subject_id
      t.string :subject_label
      t.jsonb :request_params, null: false, default: {}
      t.jsonb :record_changes, null: false, default: {}
      t.string :remote_address
      t.string :request_uuid
      t.string :user_agent
      t.datetime :created_at, null: false
    end
    add_index :operator_actions, [ :operator_id, :created_at ]
    add_index :operator_actions, [ :subject_type, :subject_id ]
    add_index :operator_actions, :created_at
  end
end
