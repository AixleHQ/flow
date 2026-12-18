# frozen_string_literal: true

require "test_helper"

class WorkflowAggregateSaveTest < ActiveSupport::TestCase
  test "a base list an older release left in the config is not saved back over the links" do
    project = create(:project, :standalone)
    linked, stale = create_list(:repository, 2, scope: project)
    workflow = create(:workflow, scope: project, config: { "base_repository_ids" => [ linked.id ] })
    workflow.update_column(:config, { "base_repository_ids" => [ stale.id ] })

    WorkflowAggregateSave.new(workflow.reload, { "config" => { "inherit_all_project_resources" => true }, "steps" => [] }).apply!

    assert_equal [ linked.id ], workflow.reload.base_repository_ids
    assert_equal({ "inherit_all_project_resources" => true }, workflow.config)
  end

  test "the builder's save moves a step's page from read to edit" do
    project = create(:project, :standalone)
    roadmap, notes = %w[Roadmap Notes].map { |title| create(:page, project: project, title: title) }
    workflow = create(:workflow, scope: project)
    step = create(:step, workflow: workflow, page_ids: [ roadmap.id, notes.id ])
    spec = { "id" => step.id, "name" => step.name, "instructions" => step.instructions,
             "page_ids" => [ notes.id ], "edit_page_ids" => [ roadmap.id ] }

    WorkflowAggregateSave.new(workflow, { "steps" => [ spec ] }).apply!

    assert_equal [ notes.id ], step.reload.page_ids
    assert_equal [ roadmap.id ], step.edit_page_ids
  end
end
