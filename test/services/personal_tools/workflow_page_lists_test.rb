# frozen_string_literal: true

require "test_helper"

module PersonalTools
  # The page lists of a workflow and its steps (docs/design/interactive-pages.md §6.5) through
  # the workflow tools.
  class WorkflowPageListsTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @project = create(:project, owner: @user, company: @user.companies.first)
      @workflow = create(:workflow, scope: @project)
      @step = create(:step, workflow: @workflow, name: "Draft", instructions: "Write it", agent: create(:agent, scope: @project))
      @read = create(:page, project: @project)
      @edit = create(:page, project: @project)
    end

    def execute(tool, **params)
      tool.new(params: { project_id: @project.id, workflow_id: @workflow.id, **params }, user: @user).execute
    end

    def payload(tool, **params)
      result = execute(tool, **params)
      assert_equal 0, result[:exit_code], result[:stderr]
      JSON.parse(result[:stdout])
    end

    test "a step's page lists are written and read back, and a page in both is given to edit" do
      payload(UpdateWorkflowStep, step_id: @step.id, page_ids: [ @read.id, @edit.id ], edit_page_ids: [ @edit.id ])

      step = payload(GetWorkflowStep, step_id: @step.id)
      assert_equal [ [ @read.id ], [ @edit.id ] ], step.values_at("page_ids", "edit_page_ids")

      payload(UpdateWorkflowStep, step_id: @step.id, edit_page_ids: [ @read.id, @edit.id ])
      step = payload(GetWorkflowStep, step_id: @step.id)
      assert_equal [ [], [ @read.id, @edit.id ].sort ], [ step["page_ids"], step["edit_page_ids"].sort ]
    end

    test "a new step takes its page lists" do
      created = payload(CreateWorkflowStep, name: "Review", instructions: "Read it", page_ids: [ @read.id ])

      assert_equal [ [ @read.id ], [] ], created.values_at("page_ids", "edit_page_ids")
    end

    test "a workflow's base page lists are written and read back" do
      updated = payload(UpdateWorkflow, base_page_ids: [ @read.id ], base_edit_page_ids: [ @edit.id ])

      assert_equal [ [ @read.id ], [ @edit.id ] ], updated.values_at("base_page_ids", "base_edit_page_ids")
      assert_equal [ [ @read.id ], [ @edit.id ] ], payload(GetWorkflow).values_at("base_page_ids", "base_edit_page_ids")
    end

    test "a page of another project is refused" do
      foreign = create(:page)

      result = execute(UpdateWorkflowStep, step_id: @step.id, edit_page_ids: [ foreign.id ])

      assert_equal 1, result[:exit_code]
      assert_match(/contains ids outside this project: #{foreign.id}/, result[:stderr])
    end

    test "validate_workflow reports a linked page that stopped being live" do
      @step.update!(page_ids: [ @read.id ], edit_page_ids: [ @edit.id ])
      @edit.update!(state: "paused")

      report = payload(ValidateWorkflow)

      assert_equal [ "Step 'Draft' links edit page #{@edit.id}, which is missing, disabled or not in this project" ],
                   report["errors"]
    end
  end
end
