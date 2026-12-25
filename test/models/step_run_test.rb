# frozen_string_literal: true

require "test_helper"

class StepRunTest < ActiveSupport::TestCase
  # A cancelled step with no message reads as "someone clicked cancel" — wrong to show
  # a user whose account simply ran out of credit.
  test "mark_cancelled! records the reason it was given" do
    step_run = create(:step_run)

    step_run.mark_cancelled!("You've hit your individual spend limit")

    assert_equal "cancelled", step_run.reload.state
    assert_equal "You've hit your individual spend limit", step_run.error_message
  end

  test "mark_cancelled! without a reason leaves any earlier message alone" do
    step_run = create(:step_run, error_message: "Earlier detail")

    step_run.mark_cancelled!

    assert_equal "cancelled", step_run.reload.state
    assert_equal "Earlier detail", step_run.error_message
  end
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @step = create(:step, workflow: @workflow)
    @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    @step_run = create(:step_run, workflow_run: @run, step: @step)
  end

  # --- mark_failed! ---

  test "mark_failed! transitions to failed state" do
    @step_run.mark_failed!("something went wrong")
    assert_equal "failed", @step_run.reload.state
    assert_equal "something went wrong", @step_run.error_message
    assert_not_nil @step_run.completed_at
  end

  test "mark_failed! with no message leaves error_message nil" do
    @step_run.mark_failed!
    assert_equal "failed", @step_run.reload.state
    assert_nil @step_run.error_message
  end

  test "mark_failed! with error_category stores the category" do
    @step_run.mark_failed!("quota exceeded by account", error_category: :quota_exceeded)
    @step_run.reload
    assert_equal "failed", @step_run.state
    assert_equal "quota_exceeded", @step_run.error_category
  end

  test "mark_failed! without error_category leaves error_category nil" do
    @step_run.mark_failed!("generic error")
    @step_run.reload
    assert_nil @step_run.error_category
  end

  test "unfinished covers pending, running and suspended steps only" do
    run = create(:workflow_run)
    steps = %w[pending running suspended completed failed skipped cancelled].index_with do |state|
      create(:step_run, workflow_run: run).tap { |step_run| step_run.update_columns(state: state) }
    end

    assert_equal %w[pending running suspended].map { |s| steps[s].id }.sort, run.step_runs.unfinished.pluck(:id).sort
  end

  test "done covers completed and skipped steps only" do
    run = create(:workflow_run)
    steps = %w[pending running suspended completed failed skipped cancelled].index_with do |state|
      create(:step_run, workflow_run: run).tap { |step_run| step_run.update_columns(state: state) }
    end

    assert_equal %w[completed skipped].map { |s| steps[s].id }.sort, run.step_runs.done.pluck(:id).sort
  end

  # --- transitions ---

  test "an ended step keeps its first verdict: a later mark returns false and changes nothing" do
    %w[completed skipped cancelled].each do |ended|
      step_run = create(:step_run, workflow_run: @run, step: @step, state: ended)

      results = [ step_run.mark_completed!, step_run.mark_failed!("late"), step_run.mark_skipped!, step_run.mark_cancelled!,
                  step_run.mark_running!, step_run.mark_suspended!, step_run.mark_resumed! ]

      assert_equal [ false ] * 7, results, ended
      assert_equal ended, step_run.reload.state
      assert_nil step_run.error_message
    end
  end

  test "a failed step can still be skipped, which on_failure: skip does, and nothing else" do
    failed = create(:step_run, :failed, workflow_run: @run, step: @step)

    assert_equal false, failed.mark_completed! # rubocop:disable Minitest/RefuteFalse
    assert failed.mark_skipped!("Skipped after failure (on_failure: skip)")
    assert_equal "skipped", failed.reload.state
  end

  test "a step that has not started cannot be completed, suspended or resumed" do
    %i[mark_completed! mark_suspended! mark_resumed!].each do |mark|
      assert_raises(AASM::InvalidTransition, mark.to_s) { @step_run.public_send(mark) }
    end
    assert_equal "pending", @step_run.reload.state
  end

  test "a step runs, suspends, resumes and completes" do
    @step_run.mark_running!
    @step_run.mark_suspended!
    @step_run.mark_resumed!
    @step_run.mark_completed!

    assert_equal "completed", @step_run.reload.state
    assert_not_nil @step_run.started_at
    assert_not_nil @step_run.completed_at
  end

  test "a completion read before the step was cancelled leaves it cancelled" do
    @step_run.mark_running!
    stale = StepRun.find(@step_run.id)
    StepRun.find(@step_run.id).mark_cancelled!("Cancelled by user")

    assert_equal false, stale.mark_completed! # rubocop:disable Minitest/RefuteFalse
    assert_equal [ "cancelled", "Cancelled by user" ], [ @step_run.reload.state, @step_run.error_message ]
  end

  test "a cancel read before the step was completed leaves it completed" do
    @step_run.mark_running!
    stale = StepRun.find(@step_run.id)
    StepRun.find(@step_run.id).mark_completed!

    assert_equal false, stale.mark_cancelled! # rubocop:disable Minitest/RefuteFalse
    assert_equal [ "completed", nil ], [ @step_run.reload.state, @step_run.error_message ]
  end

  test "starting a step that is already running changes nothing" do
    @step_run.mark_running!
    started_at = @step_run.reload.started_at

    assert_equal false, @step_run.mark_running! # rubocop:disable Minitest/RefuteFalse
    assert_equal [ "running", started_at ], [ @step_run.reload.state, @step_run.started_at ]
  end

  test "the state is not written directly" do
    assert_raises(AASM::NoDirectAssignmentError) { @step_run.update!(state: "completed") }
  end
end
