# frozen_string_literal: true

module PersonalTools
  # One page as the page tools return it, with its password and the link that carries
  # it, as Flow's page settings show them to a member who can change the page.
  module PageRow
    module_function

    def call(page)
      {
        id: page.id, public_id: page.public_id, title: page.title, brief: page.brief, state: page.state.to_s,
        live: page.live?, url: page.url, flow_url: flow_url(page), latest_version: page.latest_version,
        chat_enabled: page.chat_enabled?, chat_status: page.chat_status, setup_step_id: page.setup_step_id,
        setup_step: page.setup_step && "#{page.setup_step.workflow&.name} › #{page.setup_step.name}",
        owner: page.owner&.name, review_open: page.open_review.present?, expires_at: page.expires_at&.iso8601,
        shared_with_company: page.shared_with_company?,
        password: page.password, link_with_password: page.link_with_password
      }
    end

    def flow_url(page)
      Rails.application.routes.url_helpers.company_project_page_url(
        page.project, page, company_slug: page.project.company.slug, host: Settings.domain, protocol: Settings.protocol
      )
    end
  end
end
