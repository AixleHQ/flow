# frozen_string_literal: true

module PersonalTools
  # One page as the page tools return it, with its password and the link that carries
  # it while it takes one, as Flow's page settings show them to a member who can change the page.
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
        password_access: page.password_access?,
        password: page.password_access? ? page.password : nil,
        link_with_password: page.password_access? ? page.link_with_password : nil
      }
    end

    def flow_url(page) = FlowLinks.page(page)
  end
end
