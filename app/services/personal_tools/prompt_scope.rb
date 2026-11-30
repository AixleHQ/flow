# frozen_string_literal: true

module PersonalTools
  # What the personal MCP server's prompts may look up before they hand over to
  # the tools: the project a run or a workflow belongs to, the person's
  # companies, and the ids offered while an argument is typed. It reaches
  # exactly what the tools reach (Base#accessible_projects), so an id outside
  # it reads as not found. Not a tool: it declares no `tool do`, so the
  # registry never serves it.
  class PromptScope < Base
    def initialize(user:, credential:)
      super(params: {}, user: user, credential: credential)
    end

    def run(run_id)
      WorkflowRun.where(project_id: accessible_projects.select(:id)).includes(:workflow, :project).find_by(id: run_id)
    end

    def workflow(workflow_id)
      project_workflows.find_by(id: workflow_id)
    end

    def project?(project_id)
      accessible_projects.exists?(id: project_id)
    end

    def companies
      Company.where(id: membership_company_ids).order(:name).pluck(:id, :name)
    end

    def recent_runs(limit:)
      WorkflowRun.where(project_id: accessible_projects.select(:id)).includes(:workflow)
                 .order(id: :desc).limit(limit).map { |run| [ run.id, run.workflow&.name ] }
    end

    def workflows(limit:)
      project_workflows.order(updated_at: :desc).limit(limit).pluck(:id, :name)
    end

    def projects(limit:)
      accessible_projects.order(:name).limit(limit).pluck(:id, :name)
    end

    private

    def project_workflows
      Workflow.active.where(scope_type: "Project", scope_id: accessible_projects.select(:id))
    end
  end
end
