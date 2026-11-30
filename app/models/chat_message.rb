# frozen_string_literal: true

# A message Aixle's bot posted for one company. Every company sharing a
# channel speaks as the same bot, and Slack lets a bot edit any of its own
# messages, so this is what keeps one company's agent off another's
# (docs/design/shared-chat-workspaces.md §11.2).
#
# A message an agent posted also keeps its project and run: a click on one of
# its buttons reaches that project's triggers only, and `decisions` holds the
# click that closed each of its button blocks (docs/design/chat-button-triggers.md).
class ChatMessage < ApplicationRecord
  belongs_to :chat_conversation
  belongs_to :company
  belongs_to :project, optional: true
  belongs_to :workflow_run, optional: true

  # A message already known keeps its company and gains a project and run only
  # where it had none, so buttons edited into an older message still reach a project.
  def self.record!(conversation:, message_id:, company_id:, project_id: nil, workflow_run_id: nil)
    return if conversation.nil? || message_id.blank? || company_id.blank?

    upsert_all([ { chat_conversation_id: conversation.id, message_id: message_id.to_s, company_id: company_id,
                   project_id: project_id, workflow_run_id: workflow_run_id } ],
               unique_by: %i[chat_conversation_id message_id],
               on_duplicate: Arel.sql("project_id = COALESCE(chat_messages.project_id, EXCLUDED.project_id), " \
                                      "workflow_run_id = COALESCE(chat_messages.workflow_run_id, EXCLUDED.workflow_run_id)"))
  end

  # In a channel only one company has connected, every bot message there is
  # that company's. Where several have, it must have been posted for this one.
  def self.foreign?(conversation:, message_id:, company_id:)
    return false if conversation.nil? || conversation.chat_channel_connections.count < 2

    !exists?(chat_conversation: conversation, message_id: message_id.to_s, company_id: company_id)
  end

  # Takes the decision on one button block for this click, unless another click
  # already holds it. One statement, so two people clicking at once cannot both win.
  def claim_decision!(block_id, decision)
    claimed = self.class.where(id: id).where.not("jsonb_exists(decisions, :block)", block: block_id.to_s)
                  .update_all([ "decisions = decisions || jsonb_build_object(:block, :decision::jsonb)",
                                { block: block_id.to_s, decision: decision.to_json } ])
    reload
    claimed == 1
  end

  # Gives the block back when the click it went to started nothing.
  def release_decision!(block_id)
    self.class.where(id: id).update_all([ "decisions = decisions - :block", { block: block_id.to_s } ])
    reload
  end

  def decision(block_id) = decisions.to_h[block_id.to_s]
end
