# frozen_string_literal: true

require "test_helper"

module ModelSuggestions
  class StepTextTest < ActiveSupport::TestCase
    setup do
      @project = create(:project, :standalone)
      @workflow = create(:workflow, scope: @project, name: "Release")
      @agent = create(:agent, scope: @project, title: "Reviewer", persona: "You review pull requests.")
      @tool = create(:tool, scope: @project, name: "post_comment", description: "Posts a comment on the card.")
      @base_tool = create(:tool, scope: @project, name: "search_docs", description: "Searches the docs.")
      @secret = create(:config_item, scope: @project, name: "DEPLOY_TOKEN", value: "s3cr3t-value")
    end

    test "the step reads as its agent is told, with the names of what it gets and never a secret's value" do
      payload = {
        name: "Release", description: "Ships a release.", config: { base_tool_ids: [ @base_tool.id ] },
        steps: [ { key: "new-1", name: "Review", agent_id: @agent.id, tool_ids: [ @tool.id ], config_item_ids: [ @secret.id ],
                   instructions: "Use {{tool:#{@tool.id}}} and {{config_item:#{@secret.id}}}.",
                   sub_steps: [ { name: "Read the diff", instructions: "Every file" } ],
                   output_asset_specs: [ { name: "review.md" } ] } ]
      }
      text = StepText.new(workflow: @workflow, project: @project, payload: payload)

      rendered = text.for(text.steps.first)

      assert_includes rendered, "# Workflow: Release\n\nShips a release.\n\n## Step: Review\n\nAgent: Reviewer\n\nYou review pull requests."
      assert_includes rendered, "Use the `post_comment` tool and the `DEPLOY_TOKEN` config item"
      assert_includes rendered, "## Steps\n\n- Read the diff: Every file"
      assert_includes rendered, "## Tools\n\n- post_comment: Posts a comment on the card.\n- search_docs: Searches the docs."
      assert_includes rendered, "## Expected outputs\n\nreview.md"
      assert_not_includes rendered, "s3cr3t-value"
    end

    test "a tool from another project is not named" do
      other = create(:tool, scope: create(:project, :standalone), name: "foreign_tool")
      text = StepText.new(workflow: @workflow, project: @project,
                          payload: { name: "Release", steps: [ { name: "Step", tool_ids: [ other.id ] } ] })

      assert_not_includes text.for(text.steps.first), "foreign_tool"
    end
  end
end
