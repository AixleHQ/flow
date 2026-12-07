# frozen_string_literal: true

require "test_helper"

module Pages
  class WorkspaceTest < ActiveSupport::TestCase
    setup do
      company = create(:company, interactive_pages_enabled: true)
      @owner = create(:user, company: company)
      @project = create(:project, company: company, owner: @owner, interactive_pages_enabled: true)
      @page = create(:page, :published, project: @project, owner: @owner, chat_enabled: true)
      @session = create(:terminal_session, :agent_session, user: @owner, project: @project, mode: "interactive",
                                                           agent_type: "claude_code", metadata: { "page_id" => @page.id })
      Pages::Inputs.attach!(@session, @page.id => "edit")
      @runtime = ContainerRuntime::FakeRuntime.new
    end

    def inject! = Workspace.new(SessionContextService.new("ctr1", @session, runtime: @runtime)).inject!

    test "makes the page's folder as the container's user before writing into it, so content/ can be created" do
      dir = Workspace.dir(@page)
      made_before_write = nil
      @runtime.on_next_write("#{dir}/page.md") { made_before_write = @runtime.execs.include?([ "mkdir", "-p", dir ]) }

      inject!

      assert made_before_write, "a file write would otherwise create the page's folder as root"
      extract = @runtime.execs.find { |cmd| cmd.is_a?(Array) && cmd.last.to_s.include?("tar -xz -C #{dir}/content") }
      assert extract, "the page agent gets its page's latest content to redraw"
      assert_includes extract.last, "chown -R"
    end
  end
end
