# frozen_string_literal: true

require "test_helper"

module Slack
  class RunFailureNotifierTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
      @integration = Integration.create!(
        provider: :slack, company: @company, project: @project, connected_by: @user,
        name: "Acme", status: :active
      )
      @integration.update!(credentials_data: { "bot_token" => "xoxb-1" })
      stub_slack_client!

      @workflow = create(:workflow, scope: @project, name: "Weekly Digest")
      # A trigger binding refuses to attach to a workflow with a step that needs
      # a human — an unattended launch would be silently skipped at fire time.
      @step = create(:step, workflow: @workflow, name: "Render Output", position: 1, allow_non_interactive: true)
    end

    def failed_run(shared_context: slack_context)
      run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user,
        shared_context: shared_context)
      create(:step_run, :failed, workflow_run: run, step: @step, error_message: "container exited with code 1")
      run.update_column(:state, "failed")
      run
    end

    def slack_context
      { "chat" => { "provider" => "slack", "conversation" => { "id" => "C1", "type" => "channel" },
                    "thread_id" => "111.222", "integration_id" => @integration.id } }
    end

    test "replies in the triggering thread with the workflow, the step and its error" do
      assert Slack::RunFailureNotifier.call(failed_run)

      msg = fake_slack.last_posted_message
      assert_equal "xoxb-1", msg[:token]
      assert_equal "C1", msg[:channel]
      assert_equal "111.222", msg[:thread_ts]
      assert_match(/Weekly Digest/, msg[:text])
      assert_match(/Render Output: container exited with code 1/, msg[:text])
      assert_match(%r{/workflow_runs/}, msg[:text])
    end

    test "names the step the run failed on, not a later one the failure cancelled or failed with it" do
      run = failed_run
      later = create(:step, workflow: @workflow, name: "Publish", position: 2, allow_non_interactive: true)
      create(:step_run, :failed, workflow_run: run, step: later, error_message: StepRun::FAILED_IN_FLIGHT)

      assert Slack::RunFailureNotifier.call(run)
      text = fake_slack.last_posted_message[:text]
      assert_match(/Render Output: container exited with code 1/, text)
      assert_no_match(/Publish/, text)
    end

    test "links the run on the deployment's own protocol and domain" do
      run = failed_run

      assert Slack::RunFailureNotifier.call(run)
      assert_includes fake_slack.last_posted_message[:text],
                      "#{Settings.protocol}://#{Settings.domain}/company/#{@project.company.slug}/projects/#{@project.id}/workflow_runs/#{run.id}"
    end

    test "says the account ran out of credits when that is why the run failed" do
      run = failed_run
      run.update_columns(failure_reason: "quota_exceeded")

      assert Slack::RunFailureNotifier.call(run)
      assert_match(/ran out of credits/, fake_slack.last_posted_message[:text])
    end

    test "stays quiet for a run that did not come from Slack" do
      assert_not Slack::RunFailureNotifier.call(failed_run(shared_context: {}))
      assert_empty fake_slack.posted_messages
    end

    test "stays quiet for a run that has not failed" do
      run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user,
        shared_context: slack_context)

      assert_not Slack::RunFailureNotifier.call(run)
      assert_empty fake_slack.posted_messages
    end

    test "a Slack outage is swallowed, never raised at the caller" do
      Slack::Notifier.stubs(:post).raises(StandardError, "slack is down")

      assert_not Slack::RunFailureNotifier.call(failed_run)
    end
  end
end
