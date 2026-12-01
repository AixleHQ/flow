# frozen_string_literal: true

class CreateEmailTriggers < ActiveRecord::Migration[8.1]
  def change
    create_table :email_inboxes do |t|
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.string :local_part, null: false
      t.string :sender_policy, null: false, default: "anyone"
      t.jsonb :allowed_senders, null: false, default: []
      t.string :sender_name
      t.datetime :replies_paused_at
      t.string :replies_paused_reason
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
    end
    add_index :email_inboxes, :local_part, unique: true

    create_table :email_messages do |t|
      t.references :email_inbox, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :direction, null: false
      t.string :message_id, null: false
      t.string :thread_key
      t.string :in_reply_to
      t.string :from_address
      t.string :from_name
      t.jsonb :to_addresses, null: false, default: []
      t.jsonb :cc_addresses, null: false, default: []
      t.string :subject
      t.text :text
      t.boolean :authenticated, null: false, default: false
      t.jsonb :verdicts, null: false, default: {}
      t.string :status, null: false
      t.string :drop_reason
      t.jsonb :raw_location, null: false, default: {}
      t.jsonb :attachments, null: false, default: []
      t.jsonb :asset_ids, null: false, default: []
      t.string :ses_message_id
      t.references :trigger_event, foreign_key: { on_delete: :nullify }
      t.references :board_task, foreign_key: { on_delete: :nullify }
      t.references :workflow_run, foreign_key: { on_delete: :nullify }
      t.timestamps
    end
    add_index :email_messages, %i[email_inbox_id message_id], unique: true
    add_index :email_messages, %i[email_inbox_id created_at]
    add_index :email_messages, %i[email_inbox_id thread_key]
    add_index :email_messages, :ses_message_id, where: "ses_message_id IS NOT NULL"
    add_index :email_messages, :created_at

    add_reference :trigger_bindings, :email_inbox, foreign_key: { on_delete: :nullify }
  end
end
