# frozen_string_literal: true

require "test_helper"

class Notifications::FanOutTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @company = create(:company)
    @owner = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @owner, name: "Web")
    @workflow = create(:workflow, scope: @project, name: "Deploy")
    @run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @owner)
  end

  def publish(kind, **options)
    perform_enqueued_jobs(only: Notifications::FanOutJob) { Notifications.publish(kind, **options) }
  end

  def inbox(user) = Notification.where(user: user).order(:id)

  test "a failed run reaches its owner, rendered from its kind" do
    publish("run.failed.mine", subject: @run, project: @project)

    item = inbox(@owner).sole
    assert_equal "run.failed.mine", item.kind
    assert_equal @project, item.project
    assert_equal [ { text: "Deploy", strong: true }, { text: " failed", strong: false } ], item.kind_definition.title(item)
    assert_equal [ "Web", "Run ##{@run.id}" ], item.kind_definition.meta(item)
    assert_equal "/company/#{@company.slug}/projects/#{@project.id}/workflow_runs/#{@run.id}",
                 item.kind_definition.target_path(item)
    assert item.unread?
  end

  test "the person who caused an event is not told about it" do
    publish("run.cancelled", subject: @run, project: @project, actor: @owner)

    assert_empty inbox(@owner)
  end

  test "nobody outside the company or the project hears about it" do
    outsider = create(:user, company: create(:company))
    member_without_access = create(:user, company: @company)
    revoked = create(:user, company: @company, membership_state: "revoked")
    [ outsider, member_without_access, revoked ].each do |user|
      @run.update_columns(user_id: user.id)
      publish("run.failed.mine", subject: @run, project: @project)
    end

    assert_equal 0, Notification.count
  end

  test "a kind turned off is not delivered, and a kind off by default is delivered once turned on" do
    trigger_run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @owner, source: :trigger)
    NotificationPreference.create!(user: @owner, kind: "run.failed.mine", enabled: false)

    publish("run.failed.mine", subject: @run, project: @project)
    publish("run.finished.trigger", subject: trigger_run, project: @project)
    assert_empty inbox(@owner)

    NotificationPreference.create!(user: @owner, kind: "run.finished.trigger", enabled: true)
    publish("run.finished.trigger", subject: trigger_run, project: @project)
    assert_equal [ "run.finished.trigger" ], inbox(@owner).pluck(:kind)
  end

  test "a muted project sends nothing but a step waiting for a decision" do
    step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow, name: "Review"))
    NotificationProjectMute.create!(user: @owner, project: @project)

    publish("run.failed.mine", subject: @run, project: @project)
    publish("step.awaiting_decision", subject: step_run, project: @project)

    assert_equal [ "step.awaiting_decision" ], inbox(@owner).pluck(:kind)
  end

  test "a muted workspace sends nothing but a step waiting for a decision, in any of its projects" do
    step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow, name: "Review"))
    NotificationCompanyMute.create!(user: @owner, company: @company)

    publish("run.failed.mine", subject: @run, project: @project)
    publish("step.awaiting_decision", subject: step_run, project: @project)

    assert_equal [ "step.awaiting_decision" ], inbox(@owner).pluck(:kind)
  end

  test "repeats collapse into the open item until it is read" do
    trigger_run = ->(state) { create(:workflow_run, state, workflow: @workflow, project: @project, user: @owner, source: :trigger) }

    publish("run.failed.trigger", subject: trigger_run.call(:running), project: @project)
    latest = trigger_run.call(:running)
    publish("run.failed.trigger", subject: latest, project: @project)

    item = inbox(@owner).sole
    assert_equal 2, item.count
    assert_equal latest, item.subject
    assert_equal "Deploy failed 2 times", item.kind_definition.title(item).pluck(:text).join

    item.update!(read_at: Time.current)
    publish("run.failed.trigger", subject: trigger_run.call(:running), project: @project)
    assert_equal [ 2, 1 ], inbox(@owner).pluck(:count)
  end

  test "an event handled before its job ran sends nothing" do
    step_run = create(:step_run, :completed, workflow_run: @run, step: create(:step, workflow: @workflow))

    publish("step.awaiting_decision", subject: step_run, project: @project)

    assert_empty inbox(@owner)
  end

  test "a rolled-back change notifies nobody" do
    ActiveRecord::Base.transaction do
      Notifications.publish("run.failed.mine", subject: @run, project: @project)
      raise ActiveRecord::Rollback
    end

    assert_no_enqueued_jobs(only: Notifications::FanOutJob)
  end

  test "an unknown kind is a code error the publisher hears about" do
    error = assert_raises(Notifications::Registry::UnknownKind) do
      Notifications.publish("run.exploded", subject: @run, project: @project)
    end
    assert_match(/run\.exploded/, error.message)
  end

  test "resolve marks the open items handled and names who did it" do
    step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow, name: "Review"))
    publish("step.awaiting_decision", subject: step_run, project: @project)
    approver = create(:user, company: @company, name: "Dana")

    Notifications.resolve("step.awaiting_decision", subject: step_run, by: approver, resolution: "approved")

    item = inbox(@owner).sole
    assert item.resolved?
    assert_not item.needs_action?
    assert_equal "Step Review in Deploy was approved by Dana", item.kind_definition.title(item).pluck(:text).join
  end

  test "a waiting step's meta leaves out a project name it does not have" do
    item = Notification.new(kind: "step.awaiting_decision", params: { "run_id" => 7 }, created_at: 30.hours.ago)

    assert_equal [ "Run #7" ], item.kind_definition.meta(item)
  end
end
