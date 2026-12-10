# frozen_string_literal: true

module ToolOutputs
  class PageRowResource < BaseResource
    typelize_from Page

    attributes :id, :public_id, :title

    attribute(:state) { |page| page.state.to_s }

    typelize :boolean
    attribute(:live, &:live?)

    attributes :latest_version

    attribute(:chat_enabled, &:chat_enabled?)

    typelize :boolean
    attribute(:review_open) { |page| params[:open_review_page_ids].include?(page.id) }

    typelize :string
    attribute(:expires_at) { |page| page.expires_at&.iso8601 }
  end
end
