# frozen_string_literal: true

module Versions
  module Snapshots
    # A workflow with its live steps and their live sub-steps, each keyed by id.
    # Steps and sub-steps are only ever soft-deleted, so every id a snapshot
    # names still has a row: a revert clears `deleted_at` on the ones the
    # snapshot holds and sets it on the live ones it does not, and
    # `depends_on_step_ids` needs no remapping.
    class Workflow < Base
      FIELDS = %w[name description config runner_id].freeze
      EXCLUDED = %w[id scope_type scope_id project_id company_id published_at published_by_id deleted_at
                    current_version_number created_at updated_at draft_of_id draft_base_version].freeze
      STEP_FIELDS = %w[id name instructions position agent_id preferred_model reasoning_effort required_agent_runtime
                       skip_policy on_failure max_retries bmad_enabled allow_non_interactive input_asset_specs
                       output_asset_specs depends_on_step_ids runner_id interface].freeze
      STEP_EXCLUDED = %w[workflow_id deleted_at created_at updated_at origin_step_id].freeze
      SUB_STEP_FIELDS = %w[id name instructions position required].freeze
      SUB_STEP_EXCLUDED = %w[step_id deleted_at created_at updated_at origin_sub_step_id].freeze

      # Step id lists and the resource model each one names. Ids of rows that no
      # longer exist at all are dropped on restore; archived ones are kept (the
      # revert dialog lists them, runtime skips them). A list a snapshot lacks
      # restores empty.
      STEP_REFERENCES = {
        "tool_ids" => "Tool", "skill_ids" => "Skill", "mcp_server_ids" => "MCPServer",
        "asset_ids" => "Asset", "repository_ids" => "Repository", "config_item_ids" => "ConfigItem",
        "aws_oidc_role_ids" => "AwsOidcRole", "google_role_ids" => "GoogleRole", "azure_role_ids" => "AzureRole",
        "integration_ids" => "Integration",
        "tracker_ids" => "ProjectTracker",
        "page_ids" => "Page", "edit_page_ids" => "Page"
      }.freeze
      # The tool limits on a step's MCP server links, by server id; in a snapshot only
      # when the step has some, and a snapshot without them restores none.
      STEP_TOOL_LIMITS = "mcp_tool_limits"
      CONFIG_TOOL_LIMITS = "base_mcp_tool_limits"
      CONFIG_REFERENCES = {
        "base_tool_ids" => "Tool", "base_skill_ids" => "Skill", "base_mcp_server_ids" => "MCPServer",
        "base_asset_ids" => "Asset", "base_repository_ids" => "Repository", "base_config_item_ids" => "ConfigItem",
        "base_aws_oidc_role_ids" => "AwsOidcRole", "base_google_role_ids" => "GoogleRole",
        "base_azure_role_ids" => "AzureRole",
        "base_integration_ids" => "Integration",
        "base_tracker_ids" => "ProjectTracker",
        "base_page_ids" => "Page", "base_edit_page_ids" => "Page"
      }.freeze

      class << self
        def dump(record)
          steps = record.steps.not_deleted.reorder(:position).includes(:sub_steps, :resource_links).map do |step|
            sub_steps = step.sub_steps.reject(&:deleted?).sort_by { |s| [ s.position, s.id ] }
            attributes = step.attributes.slice(*STEP_FIELDS).merge(
              STEP_REFERENCES.keys.index_with { |list| step.public_send(list) },
              "sub_steps" => sub_steps.map { |sub| sub.attributes.slice(*SUB_STEP_FIELDS) }
            )
            # A step on the run's runner has no key, as a hosted workflow has none (below); so
            # has one whose sessions run as their person's profile says.
            attributes.delete("runner_id") if attributes["runner_id"].nil?
            attributes.delete("interface") if attributes["interface"].nil?
            limits = step.mcp_tool_limits
            attributes[STEP_TOOL_LIMITS] = limits.transform_keys(&:to_s) if limits.present?
            attributes
          end
          super.merge("steps" => steps).tap do |snapshot|
            snapshot["config"] = record.linked_config unless snapshot["config"].nil?
            # Hosted is the absence of a runner, as in every snapshot written
            # before runner_id existed, so saving an unchanged hosted workflow
            # still records nothing.
            snapshot.delete("runner_id") if snapshot["runner_id"].nil?
          end
        end

        def restore!(record, snapshot)
          attrs = with_column_defaults(::Workflow, FIELDS, snapshot.slice(*FIELDS))
          record.assign_attributes(
            "name" => attrs["name"], "description" => attrs["description"],
            "config" => existing_config(attrs["config"] || {}, record.runner_project),
            "runner_id" => restorable_runner_id(record.runner_project, attrs["runner_id"])
          )
          record.save!
          WorkflowStepSync.new(record, Array(snapshot["steps"]).map { |step| restorable_step(step, record.runner_project) }).sync!
          record.steps.reset
        end

        private

        def restorable_step(step, project)
          sub_steps = Array(step["sub_steps"]).map { |sub| with_column_defaults(::SubStep, SUB_STEP_FIELDS, sub) }
          lists = STEP_REFERENCES.keys.index_with { [] }.merge(STEP_TOOL_LIMITS => {})
          attrs = without_retired_runtime(with_column_defaults(::Step, STEP_FIELDS, lists.merge(step))).merge("sub_steps" => sub_steps)
          attrs.merge("reasoning_effort" => restorable_effort(attrs),
                      "runner_id" => restorable_runner_id(project, attrs["runner_id"]))
        end

        # A retired runtime restores as none, together with the model and the level chosen
        # for it, as the migration that retired it left the step itself.
        def without_retired_runtime(attrs)
          return attrs unless AgentRuntime.retired?(attrs["required_agent_runtime"])

          attrs.merge("required_agent_runtime" => nil, "preferred_model" => nil, "reasoning_effort" => nil)
        end

        # A level the step's runtime no longer takes (task #324: Cursor CLI and Antigravity
        # CLI stopped taking any) restores as none, as the migration that dropped it from
        # the step itself did; otherwise the step, and the whole revert with it, would fail
        # validation.
        def restorable_effort(attrs)
          level = attrs["reasoning_effort"]
          runtime = AgentRuntime.all.find { |candidate| candidate.id == attrs["required_agent_runtime"].to_s }
          level if level.blank? || runtime.nil? || runtime.reasoning_effort?(level)
        end

        # A snapshot holds the columns its version had. A column added since then
        # did not exist for that version, so it restores as the column's default:
        # nil for a nullable column with none, the default of a NOT NULL one.
        # Leaving the key out instead would keep the row's current value.
        def with_column_defaults(model, fields, attrs)
          model.column_defaults.slice(*fields).deep_dup.merge(attrs)
        end

        # A runner the project still owns (TenantScope's Runner rule) is restored
        # as it was, a deleted, disabled or revoked one included, and the builder
        # warns about it (DESIGN.md §3.4). A runner whose row is gone, or one the
        # project can no longer use, restores Hosted (on a step, the run's runner):
        # refusing would leave that version with no way to revert.
        def restorable_runner_id(project, id)
          return if id.blank? || project.nil?

          id if TenantScope.owned(::Runner, project: project).exists?(id)
        end

        def existing_config(config, project)
          restored = CONFIG_REFERENCES.each_with_object(config.dup) do |(key, model), memo|
            memo[key] = WorkflowStepSync.existing_ids(model, config[key], project: project)
          end
          restored.merge(CONFIG_TOOL_LIMITS => MCP::ToolLimit.listed(config[CONFIG_TOOL_LIMITS], restored["base_mcp_server_ids"]))
        end
      end
    end
  end
end
