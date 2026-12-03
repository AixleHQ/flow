# frozen_string_literal: true

require "test_helper"

# What Recent emails says became of an accepted email, read from the
# dispatches of the event it published.
class EmailTriggers::OutcomesTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    @user = create(:user, company: company)
    @project = create(:project, company: company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @inbox = create(:email_inbox, project: @project, created_by: @user)
    @binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                        event_type: "email.received", email_inbox: @inbox)
  end

  def email(dropped: false, **dispatch)
    event = create(:trigger_event, event_type: "email.received", source: "email", project: @project)
    message = create(:email_message, email_inbox: @inbox, trigger_event: event,
                                     status: dropped ? "dropped" : "accepted", drop_reason: dropped ? "spam" : nil)
    [ message, (dispatch_for(event, **dispatch) if dispatch.any?) ]
  end

  def dispatch_for(event, status:, reason: nil, run: nil, into: nil)
    TriggerDispatch.create!(trigger_event: event, trigger_binding: @binding, dedup_key: SecureRandom.hex(8),
                            status: status, workflow_run: run, detail: { "reason" => reason, "into" => into&.id }.compact)
  end

  def new_run
    create(:workflow_run, workflow: @workflow, project: @project, user: @user)
  end

  test "names the run an email started, the run that followed up on it, and what started nothing" do
    started_run = new_run
    follow_up_run = new_run
    started, = email(status: "started", run: started_run)
    _, follow_up = email(status: "started", run: follow_up_run)
    followed_up, = email(status: "skipped", reason: EmailTriggers::TriggerSupport::COALESCED, into: follow_up)
    joined, = email(status: "skipped", reason: EmailTriggers::TriggerSupport::SKIP_IN_PROGRESS)
    cooling, = email(status: "skipped", reason: "cooldown")
    filtered, = email
    dropped, = email(dropped: true)
    sent = create(:email_message, email_inbox: @inbox, direction: "out", status: "sent")

    outcomes = EmailTriggers::Outcomes.call([ started, followed_up, joined, cooling, filtered, dropped, sent ])

    assert_equal(
      { started.id => [ "started", started_run.id ], followed_up.id => [ "started", follow_up_run.id ],
        joined.id => [ "joined", nil ], cooling.id => [ "not_started", nil ], filtered.id => [ "filtered", nil ] },
      outcomes.transform_values(&:to_a)
    )
  end
end
