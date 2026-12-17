# frozen_string_literal: true

require "test_helper"

class ContextBuilders::PagesTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @session = create(:terminal_session, :agent_session, user: @project.owner, project: @project)
  end

  test "lists the session's pages with where each is, the access and a warning for a page with chat" do
    read = create(:page, :published, project: @project, title: "Spec")
    edit = create(:page, :published, project: @project, title: "Pricing", chat_enabled: true)
    Pages::Inputs.attach!(@session, { read.id => "read", edit.id => "edit" })

    builder = ContextBuilders::Pages.new(@session.reload)
    content = builder.build.first.content

    assert builder.applicable?
    assert_includes content, %(- "Spec" — `/workspace/pages/#{read.public_id}/`, read, version 1; in Flow: #{FlowLinks.page(read)})
    assert_includes content, %(- "Pricing" — `/workspace/pages/#{edit.public_id}/`, edit (change `content/`, then `page_publish`))
    assert_includes content, "shaped by visitors"
    assert_includes content, "Never write a page's password anywhere."
  end

  test "does not apply to a session without pages" do
    assert_not ContextBuilders::Pages.new(@session).applicable?
  end
end
