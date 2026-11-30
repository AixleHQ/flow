# frozen_string_literal: true

# Slack button clicks as a trigger (docs/design/chat-button-triggers.md). A
# message keeps the project and run that posted it, so a click on it reaches
# only that project, and the decisions taken on its button blocks. A button
# trigger says who may click and whether the first click closes the buttons.
class AddChatButtonTriggers < ActiveRecord::Migration[8.1]
  def change
    change_table :chat_messages, bulk: true do |t|
      t.references :project, foreign_key: { on_delete: :nullify }, index: true
      t.references :workflow_run, foreign_key: { on_delete: :nullify }, index: false
      t.jsonb :decisions, null: false, default: {}
    end

    change_table :trigger_bindings, bulk: true do |t|
      t.string :clickable_by, null: false, default: "project_members"
      t.boolean :lock_buttons, null: false, default: true
    end
  end
end
