# frozen_string_literal: true

FactoryBot.define do
  factory :session_page do
    page
    terminal_session { association(:terminal_session, :agent_session, project: page.project, user: page.project.owner) }
  end
end
