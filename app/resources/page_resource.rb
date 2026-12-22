# frozen_string_literal: true

# A page as the Pages section and the page screen show it. Never the password: the
# settings ask for it on demand (Projects::PagesController#password).
class PageResource < ApplicationResource
  attributes :id, :public_id, :title, :state, :chat_enabled, :brief, :suspend_after_minutes, :latest_version,
             :conversation_number, :setup_step_id, :shared_with_company, :password_access

  typelize :string
  attribute :url, &:url

  typelize "string | null"
  attribute :expires_at do |page|
    page.expires_at&.iso8601
  end

  typelize "string | null"
  attribute :taken_down_at do |page|
    page.taken_down_at&.iso8601
  end

  typelize %w[none starting ready working suspended waking paused]
  attribute :chat_status, &:chat_status

  typelize :number
  attribute :waiting, &:waiting_count

  typelize "string | null"
  attribute :paused_reason do |page|
    page.paused? ? page.paused_reason : nil
  end

  typelize "string | null"
  attribute :owner_name do |page|
    page.owner&.name
  end

  typelize "string | null"
  attribute :setup_step_name do |page|
    page.setup_step && "#{page.setup_step.workflow&.name} › #{page.setup_step.name}"
  end

  typelize "number | null"
  attribute :setup_workflow_id do |page|
    page.setup_step&.workflow_id
  end

  typelize "number | null"
  attribute :current_session_id do |page|
    session = page.current_session
    session && !session.ended? ? session.id : (session&.suspended? ? session.id : nil)
  end

  typelize "number | null"
  attribute :board_task_number do |page|
    page.board_task&.number
  end

  typelize "number | null"
  attribute :open_review_id do |page|
    page.open_review&.id
  end

  typelize :boolean
  attribute :live, &:live?

  typelize :boolean
  attribute :app do |page|
    page.app_open? && page.chat_enabled?
  end

  typelize :number
  attribute :app_generation, &:app_generation

  typelize :boolean
  attribute :app_available do |page|
    Pages::AppTarget.available?(page)
  end

  typelize :string
  attribute :updated_at do |page|
    page.updated_at.iso8601
  end
end
