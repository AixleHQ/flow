# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class GetWorkflowTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @project = create(:project, company: @user.companies.first, owner: @user)
      @workflow = create(:workflow, scope: @project)
    end

    def get_workflow
      JSON.parse(GetWorkflow.new(params: { project_id: @project.id, workflow_id: @workflow.id }, user: @user).execute[:stdout])
    end

    def queries_during(&)
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
      count
    end

    def step_with_sub_steps(position)
      step = create(:step, workflow: @workflow, position: position)
      create(:sub_step, step: step, position: 1, name: "Kept #{position}")
      create(:sub_step, step: step, position: 2, deleted_at: Time.current)
    end

    test "steps and their live sub-steps come back in a number of queries that does not grow with the steps" do
      step_with_sub_steps(1)
      one = queries_during { get_workflow }
      (2..4).each { |position| step_with_sub_steps(position) }

      result = nil
      four = queries_during { result = get_workflow }

      assert_equal one, four
      assert_equal [ [ "Kept 1" ], [ "Kept 2" ], [ "Kept 3" ], [ "Kept 4" ] ],
                   result["steps"].map { |step| step["sub_steps"].pluck("name") }
    end
  end
end
