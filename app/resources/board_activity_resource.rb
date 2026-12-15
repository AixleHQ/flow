# frozen_string_literal: true

class BoardActivityResource < ApplicationResource
  attributes :id, :event_type, :actor_id, :actor_type,
             :board_task_id, :created_at

  # `params[:without_changes]` leaves out the old and new field values a
  # task_updated keeps: a feed shows only which fields changed, and the values,
  # which can be whole descriptions, are fetched one entry at a time.
  typelize "Record<string, unknown>"
  attribute :metadata do |activity|
    metadata = activity.metadata || {}
    params[:without_changes] ? metadata.except("changes") : metadata
  end

  typelize "string[]"
  attribute :changed_fields do |activity|
    BoardActivityChanges.new(activity, field_labels: params[:field_labels]).labels
  end

  typelize :string
  attribute :actor_name do |activity|
    name = activity.actor_display_name
    case activity.actor_type
    when "agent"
      "Agent (managed by #{name})"
    else
      name
    end
  end

  typelize :string?
  attribute :task_title do |activity|
    activity.board_task&.title
  end

  typelize :string
  attribute :description do |activity|
    name = activity.actor_display_name
    actor = case activity.actor_type
    when "agent" then "Agent (managed by #{name})"
    else name
    end
    task = activity.board_task&.title
    meta = activity.metadata || {}

    case activity.event_type
    when "task_moved"
      "#{actor} moved '#{task}' from #{meta['from_column']} to #{meta['to_column']}"
    when "task_created"
      "#{actor} created '#{meta['title'] || task}'"
    when "task_updated"
      "#{actor} updated '#{task}'"
    when "task_deleted"
      "#{actor} deleted '#{meta['title']}'"
    when "comment_added"
      tag_info = meta["tag"].present? ? " with tag '#{meta['tag']}'" : ""
      "#{actor} added comment#{tag_info} on '#{task}'"
    when "comment_deleted"
      "#{actor} deleted a comment on '#{task}'"
    when "asset_attached"
      "#{actor} attached '#{meta['name']}' to '#{task}'"
    when "workflow_started"
      "Workflow '#{meta['workflow_name']}' started on '#{task}'"
    when "workflow_completed"
      "Workflow '#{meta['workflow_name']}' completed on '#{task}'"
    when "workflow_failed"
      "Workflow '#{meta['workflow_name']}' failed on '#{task}'"
    when "workflow_cancelled"
      "Workflow '#{meta['workflow_name']}' cancelled on '#{task}'"
    when "human_help_requested"
      "Agent requested help on '#{task}': #{meta['question'].to_s.truncate(80)}"
    when "gate_reconciled"
      "CI gate #{meta['gate_type']} on '#{task}' resolved as #{meta['conclusion'] || 'unknown'} by reconciliation"
    when "gate_stale"
      "CI gate #{meta['gate_type']} on '#{task}' marked stale: #{meta['reason'].to_s.truncate(120)}"
    when "review_requested"
      "#{actor} opened a review of page '#{meta['page_title']}' on '#{task}'"
    when "review_submitted"
      reviewer = meta["verified"] ? meta["reviewer_name"] : "#{meta['reviewer_name']} (unverified)"
      "#{reviewer} reviewed page '#{meta['page_title']}' on '#{task}': #{meta['verdict'].to_s.tr('_', ' ')}"
    when "review_completed"
      "#{actor} closed the review of page '#{meta['page_title']}' on '#{task}': #{meta['verdict'].to_s.tr('_', ' ').presence || 'no verdict'}"
    when "page_chat_enabled"
      "Chat turned on for page '#{meta['page_title']}' by step '#{meta['step_name']}' on '#{task}'"
    when "step_completed_by_person"
      "Step '#{meta['step_name']}' completed by #{actor} on '#{task}'"
    else
      "#{actor} performed #{activity.event_type.to_s.humanize.downcase}"
    end
  end
end
