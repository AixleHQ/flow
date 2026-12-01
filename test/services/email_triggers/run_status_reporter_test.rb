# frozen_string_literal: true

require "test_helper"

# A failed run tells the person whose email started it, in the thread; a run
# that ends while emails were held back takes them up.
class EmailTriggers::RunStatusReporterTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper
  include EmailTestHelper

  setup do
    company = create(:company)
    @user = create(:user, company: company)
    @project = create(:project, company: company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @inbox = create(:email_inbox, project: @project)
    @binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                        event_type: "email.received", email_inbox: @inbox)
    WorkflowService.stubs(:dispatch_or_leave_to_relay)
  end

  def started(verdicts: EmailTestHelper::PASSING)
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    WorkflowService.stubs(:enqueue).returns(run)
    receive_email(raw_email(to: @inbox.address, message_id: "root@example.com"), recipients: @inbox.address, verdicts: verdicts)
    [ run, TriggerDispatch.sole ]
  end

  test "a failed run sends one short email in the thread" do
    run, dispatch = started
    run.update_columns(state: "failed")

    assert EmailTriggers::RunStatusReporter.applies?(dispatch, "failed")
    assert_emails(1) { EmailTriggers::RunStatusReporter.report(dispatch, "failed") }
    assert_equal [ "ada@example.com" ], ActionMailer::Base.deliveries.last.to
  end

  test "nothing is sent when the trigger reports nothing, or to an unauthenticated sender" do
    run, dispatch = started(verdicts: EmailTestHelper::PASSING.merge("dmarc" => "FAIL"))
    run.update_columns(state: "failed")
    assert_no_emails { EmailTriggers::RunStatusReporter.report(dispatch, "failed") }

    @binding.update!(status_reporting: "none")
    assert_not EmailTriggers::RunStatusReporter.applies?(dispatch.reload, "failed")
  end

  test "a finished run starts one more for the latest email held back" do
    run, dispatch = started
    dispatch.update!(status: "started", workflow_run: run)
    run.update_columns(state: "running")
    receive_email(raw_email(to: @inbox.address, message_id: "reply@example.com", references: "root@example.com"),
                  recipients: @inbox.address)
    held = TriggerDispatch.find_by!(status: "skipped")
    run.update_columns(state: "completed")
    follow_up = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    WorkflowService.expects(:enqueue).once.returns(follow_up)

    EmailTriggers::FollowUpRun.report(dispatch, "completed")

    assert_equal [ "started", follow_up.id ], held.reload.values_at(:status, :workflow_run_id)
  end
end
