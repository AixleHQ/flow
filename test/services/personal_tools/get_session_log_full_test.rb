# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class GetSessionLogFullTest < ActiveSupport::TestCase
    setup do
      @runtime = stub_container_runtime
      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
    end

    teardown { cleanup_runtime_overrides }

    def execute(session)
      GetSessionLogFull.new(params: { session_id: session.id }, user: @user).execute
    end

    def payload(result) = JSON.parse(result[:stdout])

    def finished_with_log(content, user: @user)
      session = create(:terminal_session, :agent_session, :collected, user: user, project: @project)
      create(:session_log, terminal_session: session, name: "terminal_output.log",
             file: SessionLogUploader.upload(StringIO.new(content), :store),
             file_size: content.bytesize, content_type: "text/plain")
      session
    end

    test "returns a download link to the whole log without ANSI sequences" do
      content = "#{Array.new(3_000) { |i| "\e[1mline #{i}\e[0m" }.join("\n")}\nlast line\n"
      session = finished_with_log(content)

      result = execute(session)
      body = payload(result)

      assert_equal 0, result[:exit_code]
      assert_equal 3_001, body["lines"]
      assert_equal GetSessionLogFull::DOWNLOAD_EXPIRES_IN.to_i, body["download_expires_in_seconds"]
      key = body["download_url"][%r{session-log-exports/#{session.id}/\h+\.log}]
      assert key, "the link names the exported file"
      stored = Shrine.storages[:cache].open(key).read
      assert_equal body["bytes"], stored.bytesize
      assert_not_includes stored, "\e["
      assert_match(/last line\n\z/, stored)
    end

    test "a session still running has no full log" do
      running = create(:terminal_session, :agent_session, :running, user: @user, project: @project)

      result = execute(running)

      assert_equal 1, result[:exit_code]
      assert_match(/has not ended/, result[:stderr])
    end

    test "a session without a stored log says so" do
      session = create(:terminal_session, :agent_session, :collected, user: @user, project: @project)

      assert_match(/No terminal log was captured/, execute(session)[:stderr])
    end

    test "a session of another company or a private one is not found" do
      outsider = create(:user, :with_company)
      foreign_project = create(:project, owner: outsider, company: outsider.companies.first)
      foreign = create(:terminal_session, :agent_session, :collected, user: outsider, project: foreign_project)
      colleague = create(:user)
      create(:company_membership, user: colleague, company: @company, role: :employee)
      colleague.update!(share_completed_sessions: false)
      private_one = finished_with_log("private\n", user: colleague)

      assert_raises(PersonalTools::Base::NotFoundError) { execute(foreign) }
      assert_raises(PersonalTools::Base::NotFoundError) { execute(private_one) }
    end
  end
end
