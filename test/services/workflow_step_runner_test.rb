# frozen_string_literal: true

require "test_helper"

# A runner on a workflow step (DESIGN.md §3.3): the precedence between the step's
# runner, the pick at launch and the workflow's runner, what each step run freezes,
# and how a launch, a retry and a dispatch use it.
class WorkflowStepRunnerTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    @workflow = create(:workflow, scope: @project, name: "Deploy")
    @build = create(:step, workflow: @workflow, position: 1, name: "Build")
    @ship = create(:step, workflow: @workflow, position: 2, name: "Ship")
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    @runner = create(:runner, company: @company, created_by: @user, name: "Prod VPC")
    @other = create(:runner, company: @company, created_by: @user, name: "GPU box")
  end

  # == precedence and freezing ==

  test "a step without a runner takes the run's, which is the workflow's, or hosted without one" do
    hosted = enqueue
    @workflow.update!(runner: @runner)
    on_runner = enqueue

    assert_equal [ nil, nil ], hosted.step_runs.map(&:runner_id)
    assert_equal [ @runner.id ] * 2, on_runner.step_runs.map(&:runner_id)
  end

  test "a step's own runner beats the workflow's, and only that step takes it" do
    @workflow.update!(runner: @runner)
    @ship.update!(runner: @other)

    run = enqueue

    assert_equal @runner.id, run.runner_id
    assert_equal [ @runner.id, @other.id ], run.step_runs.ordered.map(&:runner_id)
  end

  test "a step's own runner beats a pick at launch, hosted included, and the pick moves the other steps" do
    @workflow.update!(runner: @runner)
    @ship.update!(runner: @other)

    picked, hosted = with_feature(:external_runners, true, company: @company) do
      [ enqueue(runner_id: @runner.id), enqueue(runner_id: nil) ]
    end

    assert_equal [ @runner.id, @other.id ], picked.step_runs.ordered.map(&:runner_id)
    assert_equal [ nil, @other.id ], hosted.step_runs.ordered.map(&:runner_id)
  end

  test "a step run freezes its runner: editing the step moves no run, and a retry of the step runs where it did" do
    @ship.update!(runner: @other)
    run = enqueue
    @ship.update!(runner: @runner)
    @workflow.update!(runner: @runner)

    assert_equal @other.id, run.step_runs.find_by(step: @ship).runner_id

    retry_run = StepRun.next_attempt!(workflow_run: run, step: @ship)
    assert_equal @other.id, retry_run.runner_id
    assert_equal 1, retry_run.retry_count
  end

  test "a retried run keeps the runners its steps had, unless the retry picks a runner" do
    @ship.update!(runner: @other)
    run = enqueue
    @ship.update!(runner: @runner)
    run.update_columns(state: "failed")

    kept = enqueue(retried_from: run)
    assert_equal [ nil, @other.id ], kept.step_runs.ordered.map(&:runner_id)

    picked = with_feature(:external_runners, true, company: @company) { enqueue(retried_from: run, runner_id: @runner.id) }
    assert_equal [ @runner.id, @runner.id ], picked.step_runs.ordered.map(&:runner_id)
  end

  # == launch ==

  test "a step's session is built on the step run's runner, and a step on another runner is refused on its own" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, runner: @runner)
    own = create(:step_run, workflow_run: run, step: @ship, runner_id: @other.id)
    @other.disable!

    refusal = with_feature(:external_runners, true, company: @company) do
      assert_raises(Runners::Errors::Refused) { SessionService.create_for_workflow_step(step_run: own) }
    end

    assert_equal "Runner \"GPU box\" is disabled. Re-enable it or pick another runner on the step.", refusal.message
    assert_equal 0, TerminalSession.count
  end

  test "a step on a usable runner gets a session on it while the run's runner is another" do
    mock_temporal_start
    create(:runner_environment, runner: @other)
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, runner: @runner)
    step_run = create(:step_run, workflow_run: run, step: @ship, runner_id: @other.id)

    session = with_feature(:external_runners, true, company: @company) do
      SessionService.create_for_workflow_step(step_run: step_run)
    end

    assert_equal @other.id, session.runner_id
  end

  # == dispatch ==

  test "a run whose workflow runner is unusable still dispatches when every step names its own" do
    @workflow.update!(runner: @runner)
    @build.update!(runner: @other)
    @ship.update!(runner: @other)
    @runner.disable!
    create(:runner_environment, runner: @other)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = with_feature(:external_runners, true, company: @company) { start }

    assert_equal "dispatched", run.reload.relay_state
  end

  test "a run fails before it starts when a step's runner is unusable, naming the step's place to change it" do
    @ship.update!(runner: @other)
    @other.disable!
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    run = with_feature(:external_runners, true, company: @company) { start }

    assert_equal "failed", run.reload.state
    assert_equal "runner_unavailable", run.failure_reason
    assert_equal "Runner \"GPU box\" is disabled. Re-enable it or pick another runner on the step.",
                 run.step_runs.first.error_message
  end

  # == choosing a step's runner ==

  test "the choice is refused without the flag, for a runner the project cannot see, and is free to clear" do
    foreign = create(:runner)

    flagged_off = with_feature(:external_runners, false, company: @company) do
      Runners::Interface.step_selection_error(@workflow, @build.runner_id, @runner.id)
    end
    unseen = with_feature(:external_runners, true, company: @company) do
      Runners::Interface.step_selection_error(@workflow, @build.runner_id, foreign.id)
    end
    seen, cleared = with_feature(:external_runners, true, company: @company) do
      [ Runners::Interface.step_selection_error(@workflow, @build.runner_id, @runner.id), Runners::Interface.step_selection_error(@workflow, @build.runner_id, nil) ]
    end

    assert_equal Runners::Core::Selection::NOT_ENABLED, flagged_off
    assert_match(/is not available to project/, unseen)
    assert_nil seen
    assert_nil cleared
  end

  test "a step keeps a runner that went away, and the choice is only checked when it changes" do
    @build.update!(runner: @runner)

    error = with_feature(:external_runners, false, company: @company) do
      Runners::Interface.step_selection_error(@workflow, @build.runner_id, @runner.id)
    end

    assert_nil error
  end

  test "a step can only name a runner of its project's tenant" do
    step = build(:step, workflow: @workflow, runner: create(:runner))

    assert_not step.valid?
    assert step.errors.key?(:runner)
  end

  private

  def enqueue(**args)
    WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web, **args)
  end

  def start(**args)
    WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, **args)
  end
end
