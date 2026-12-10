# frozen_string_literal: true

module ToolOutputs
  # One page as the page tools return it, with its password and the link that carries it, as
  # Flow's page settings show them to a member who can change the page.
  class PageResource < BaseResource
    typelize_from Page

    attributes :id, :public_id, :title, :brief

    attribute(:state) { |page| page.state.to_s }

    typelize :boolean
    attribute(:live, &:live?)

    typelize :string
    attribute(:url, &:url)

    typelize :string
    attribute(:flow_url) do |page|
      Rails.application.routes.url_helpers.company_project_page_url(
        page.project, page, company_slug: page.project.company.slug, host: Settings.domain, protocol: Settings.protocol
      )
    end

    attributes :latest_version

    attribute(:chat_enabled, &:chat_enabled?)

    typelize :string
    attribute(:chat_status, &:chat_status)

    attributes :setup_step_id

    typelize "string | null"
    attribute(:setup_step) { |page| page.setup_step && "#{page.setup_step.workflow&.name} › #{page.setup_step.name}" }

    typelize "string | null"
    attribute(:owner) { |page| page.owner&.name }

    typelize :boolean
    attribute(:review_open) { |page| page.open_review.present? }

    typelize :string
    attribute(:expires_at) { |page| page.expires_at&.iso8601 }

    typelize :string
    attribute(:password, &:password)

    typelize :string
    attribute(:link_with_password, &:link_with_password)
  end
end
