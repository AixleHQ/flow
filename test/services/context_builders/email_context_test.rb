# frozen_string_literal: true

require "test_helper"

class ContextBuilders::EmailContextTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    @user = create(:user, :admin, company: company)
    @project = create(:project, company: company, owner: @user)
    workflow = create(:workflow, scope: @project)
    @workflow_run = create(:workflow_run, :running, workflow: workflow, project: @project, user: @user)
    step_run = create(:step_run, :running, workflow_run: @workflow_run, step: create(:step, workflow: workflow))
    @session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: step_run)
  end

  def started_by_email(authenticated:)
    @workflow_run.update!(shared_context: { "email" => {
      "inbox" => "k7f3q9m2xa4tb8wd@in.flow.example.com", "subject" => "Review the deck",
      "from" => { "address" => "ada@example.com", "name" => "Ada" }, "authenticated" => authenticated
    } })
  end

  def attach(*names)
    names.each { |name| @session.tools << Tool.shadow_for(Tools::Registry.fetch(name)) }
  end

  def content
    ContextBuilders::EmailContext.new(@session).build.sole.content
  end

  test "a step with the email tools is told it can answer an authenticated sender and read the thread" do
    started_by_email(authenticated: true)
    attach("email_reply", "email_read_thread")

    assert_includes content, "`email_reply` can answer in the thread"
    assert_includes content, "`email_read_thread` reads the rest of the thread"
  end

  test "a step without the email tools is told nothing it writes reaches the sender" do
    started_by_email(authenticated: true)

    assert_includes content, "This step has no `email_reply` tool: nothing it writes reaches the sender."
    assert_not_includes content, "can answer in the thread"
    assert_not_includes content, "email_read_thread"
  end

  test "an unauthenticated sender is called possibly forged whether or not the step can reply" do
    started_by_email(authenticated: false)

    assert_includes content, "the address may be forged. This step has no `email_reply` tool"

    attach("email_reply")

    assert_includes content, "the address may be forged, and `email_reply` will refuse to answer."
  end

  test "it stays out of runs no email started" do
    @workflow_run.update!(shared_context: { "webhook" => { "payload" => {} } })

    refute_predicate ContextBuilders::EmailContext.new(@session), :applicable?
  end
end
